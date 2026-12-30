import { Env, nowSec } from "./util";
import { IgAccount, IgError, hostFor, igFetch } from "./instagram";
import { YtAccount, YtError, accessToken, analyticsBase, apiBase, gFetch } from "./youtube";

// How posted videos are doing. Each posted item is checked 1 hour, 1 day, 3 days and 7 days after
// posting, then at 2, 3 and 4 weeks. Every check saves a snapshot (so the app can show growth) and
// picks up new comments.

/** Hours after posting when an item is checked. */
export const CHECK_AT_HOURS = [1, 24, 72, 168, 336, 504, 720];
/** Items checked per 5-minute run (each uses a handful of requests; Workers allow 50 per run). */
const PER_RUN = 4;

export interface Snapshot {
  views?: number | null; reach?: number | null; likes?: number | null; comments?: number | null;
  saves?: number | null; shares?: number | null; avg_watch_sec?: number | null; watch_pct?: number | null; skip_rate?: number | null;
  follows?: number | null; profile_visits?: number | null; subs_gained?: number | null; subs_lost?: number | null;
}

interface Row {
  id: string; user_id: string; publish_at: number | null; ig_due_at: number | null; yt_due_at: number | null;
  post_state: string | null; ig_media_id: string | null; yt_state: string | null; yt_video_id: string | null;
  metrics_checks: number;
}

const postedAt = (r: Row) => r.ig_due_at ?? r.yt_due_at ?? r.publish_at ?? nowSec();

/** Called every 5 minutes: start the clock on newly posted items, then check the ones that are due. */
export async function runMetrics(env: Env): Promise<number> {
  const now = nowSec();
  // Newly posted: first check an hour after posting.
  await env.DB.prepare(
    `UPDATE items SET metrics_next_at = COALESCE(ig_due_at, yt_due_at, publish_at, ?) + 3600
     WHERE metrics_next_at IS NULL AND metrics_checks = 0
       AND ((post_state = 'posted' AND ig_media_id IS NOT NULL) OR (yt_state = 'posted' AND yt_video_id IS NOT NULL))`
  ).bind(now).run();
  const { results } = await env.DB.prepare(
    `SELECT id, user_id, publish_at, ig_due_at, yt_due_at, post_state, ig_media_id, yt_state, yt_video_id, metrics_checks
     FROM items WHERE metrics_next_at IS NOT NULL AND metrics_next_at <= ? ORDER BY metrics_next_at LIMIT ?`
  ).bind(now, PER_RUN).all<Row>();
  for (const row of results) {
    try {
      await checkItem(env, row);
    } catch (e) {
      console.log("metrics", row.id, String(e));
    }
    const checks = row.metrics_checks + 1;
    const nextHours = CHECK_AT_HOURS.find((h) => postedAt(row) + h * 3600 > now);
    await env.DB.prepare("UPDATE items SET metrics_checks = ?, metrics_next_at = ? WHERE id = ?")
      .bind(checks, nextHours == null ? null : postedAt(row) + nextHours * 3600, row.id).run();
  }
  await runAudience(env, 1);
  return results.length;
}

/* ---------- the account as a whole: followers and subscribers ---------- */

const AUDIENCE_EVERY = 6 * 3600;
const dayKey = (d: Date) => d.toISOString().slice(0, 10);

/** Every 6 hours per account: total followers / subscribers and new ones per day (last 30 days). */
export async function runAudience(env: Env, limit = 2): Promise<number> {
  const due = nowSec() - AUDIENCE_EVERY;
  const { results: ig } = await env.DB.prepare(
    `SELECT a.* FROM ig_accounts a LEFT JOIN audience d ON d.user_id = a.user_id AND d.platform = 'instagram'
     WHERE d.fetched_at IS NULL OR d.fetched_at < ? LIMIT ?`
  ).bind(due, limit).all<IgAccount>();
  for (const acct of ig) {
    try { await instagramAudience(env, acct); } catch (e) { console.log("audience ig", String(e)); }
    await markAudience(env, acct.user_id, "instagram");
  }
  const { results: yt } = await env.DB.prepare(
    `SELECT a.* FROM yt_accounts a LEFT JOIN audience d ON d.user_id = a.user_id AND d.platform = 'youtube'
     WHERE d.fetched_at IS NULL OR d.fetched_at < ? LIMIT ?`
  ).bind(due, limit).all<YtAccount & { scopes: string | null }>();
  for (const acct of yt) {
    try { await youtubeAudience(env, acct); } catch (e) { console.log("audience yt", String(e)); }
    await markAudience(env, acct.user_id, "youtube");
  }
  return ig.length + yt.length;
}

/** Pull to refresh on the Results tab: followers now, plus the newest posts now (the rest on the next run). */
export async function refreshUser(env: Env, uid: string, maxPosts = 8): Promise<void> {
  const ig = await env.DB.prepare("SELECT * FROM ig_accounts WHERE user_id = ?").bind(uid).first<IgAccount>();
  if (ig) {
    try { await instagramAudience(env, ig); } catch (e) { console.log("refresh audience ig", String(e)); }
    await markAudience(env, uid, "instagram");
  }
  const yt = await env.DB.prepare("SELECT * FROM yt_accounts WHERE user_id = ?").bind(uid).first<YtAccount & { scopes: string | null }>();
  if (yt) {
    try { await youtubeAudience(env, yt); } catch (e) { console.log("refresh audience yt", String(e)); }
    await markAudience(env, uid, "youtube");
  }
  const since = nowSec() - 30 * 86400;
  const { results } = await env.DB.prepare(
    `SELECT id, user_id, publish_at, ig_due_at, yt_due_at, post_state, ig_media_id, yt_state, yt_video_id, metrics_checks
     FROM items WHERE user_id = ?
       AND ((post_state = 'posted' AND ig_media_id IS NOT NULL) OR (yt_state = 'posted' AND yt_video_id IS NOT NULL))
       AND COALESCE(ig_due_at, yt_due_at, publish_at, 0) > ?
     ORDER BY COALESCE(ig_due_at, yt_due_at, publish_at, 0) DESC`
  ).bind(uid, since).all<Row>();
  for (const row of results.slice(0, maxPosts)) {
    try { await checkItem(env, row); } catch (e) { console.log("refresh item", row.id, String(e)); }
  }
  // Older ones: on the next run (within 5 minutes).
  const rest = results.slice(maxPosts).map((r) => r.id);
  if (rest.length) {
    await env.DB.prepare(`UPDATE items SET metrics_next_at = ? WHERE user_id = ? AND id IN (${rest.map(() => "?").join(",")})`)
      .bind(nowSec(), uid, ...rest).run();
  }
}

async function markAudience(env: Env, uid: string, platform: string, total?: number | null) {
  if (total !== undefined) {
    await env.DB.prepare(
      `INSERT INTO audience (user_id, platform, total, fetched_at) VALUES (?, ?, ?, ?)
       ON CONFLICT(user_id, platform) DO UPDATE SET total = excluded.total, fetched_at = excluded.fetched_at`
    ).bind(uid, platform, total, nowSec()).run();
  } else {
    await env.DB.prepare(
      `INSERT INTO audience (user_id, platform, total, fetched_at) VALUES (?, ?, NULL, ?)
       ON CONFLICT(user_id, platform) DO UPDATE SET fetched_at = excluded.fetched_at`
    ).bind(uid, platform, nowSec()).run();
  }
}

async function saveDay(env: Env, uid: string, platform: string, day: string, gained: number | null) {
  await env.DB.prepare(
    `INSERT INTO audience_days (user_id, platform, day, gained) VALUES (?, ?, ?, ?)
     ON CONFLICT(user_id, platform, day) DO UPDATE SET gained = excluded.gained`
  ).bind(uid, platform, day, gained).run();
}

async function instagramAudience(env: Env, acct: IgAccount) {
  const base = `${hostFor(env, acct)}/${env.IG_API_VERSION}`;
  const q = (p: Record<string, string>) => new URLSearchParams({ ...p, access_token: acct.access_token });
  const me = await igFetch(`${base}/${acct.ig_user_id}?${q({ fields: "followers_count" })}`);
  const total = num(me.followers_count);
  // New followers per day (Instagram only reports this for accounts with 100+ followers).
  try {
    const since = Math.floor(Date.now() / 1000) - 29 * 86400;
    const r = await igFetch(`${base}/${acct.ig_user_id}/insights?${q({ metric: "follower_count", period: "day", since: String(since) })}`);
    for (const v of r.data?.[0]?.values || []) {
      if (v.end_time && typeof v.value === "number") {
        // end_time is the end of the day; the count belongs to the day before it.
        await saveDay(env, acct.user_id, "instagram", dayKey(new Date(Date.parse(v.end_time) - 3600_000)), v.value);
      }
    }
  } catch (e) {
    if (!(e instanceof IgError)) throw e;
    await dayFromTotals(env, acct.user_id, "instagram", total);
  }
  await markAudience(env, acct.user_id, "instagram", total);
}

/** Without a daily count from the platform, estimate today's new followers from the change in the total. */
async function dayFromTotals(env: Env, uid: string, platform: string, total: number | null) {
  if (total == null) return;
  const prev = await env.DB.prepare("SELECT total, fetched_at FROM audience WHERE user_id = ? AND platform = ?")
    .bind(uid, platform).first<{ total: number | null; fetched_at: number }>();
  if (prev?.total == null) return;
  const today = dayKey(new Date());
  const row = await env.DB.prepare("SELECT gained FROM audience_days WHERE user_id = ? AND platform = ? AND day = ?")
    .bind(uid, platform, today).first<{ gained: number | null }>();
  await saveDay(env, uid, platform, today, (row?.gained || 0) + (total - prev.total));
}

async function youtubeAudience(env: Env, acct: YtAccount & { scopes: string | null }) {
  const token = await accessToken(env, acct);
  const auth = { headers: { Authorization: `Bearer ${token}` } };
  const { body: c } = await gFetch(`${apiBase(env)}/youtube/v3/channels?${new URLSearchParams({ part: "statistics", mine: "true" })}`, auth);
  const st = c?.items?.[0]?.statistics;
  const total = st && !st.hiddenSubscriberCount && st.subscriberCount != null ? Number(st.subscriberCount) : null;
  if ((acct.scopes || "").includes("yt-analytics")) {
    try {
      const end = new Date(), start = new Date(Date.now() - 29 * 86400_000);
      const { body: a } = await gFetch(`${analyticsBase(env)}/v2/reports?${new URLSearchParams({
        ids: "channel==MINE", startDate: dayKey(start), endDate: dayKey(end),
        metrics: "subscribersGained,subscribersLost", dimensions: "day", sort: "day",
      })}`, auth);
      for (const r of a?.rows || []) await saveDay(env, acct.user_id, "youtube", String(r[0]), Number(r[1] || 0) - Number(r[2] || 0));
    } catch (e) {
      if (!(e instanceof YtError)) throw e;
      await dayFromTotals(env, acct.user_id, "youtube", total);
    }
  } else {
    await dayFromTotals(env, acct.user_id, "youtube", total);
  }
  await markAudience(env, acct.user_id, "youtube", total);
}

/** Checks one item now (both platforms). Used by the cron and by "refresh" in the app. */
export async function checkItem(env: Env, row: Row): Promise<void> {
  const age = Math.max(0, (nowSec() - postedAt(row)) / 3600);
  if (row.post_state === "posted" && row.ig_media_id) {
    const acct = await env.DB.prepare("SELECT * FROM ig_accounts WHERE user_id = ?").bind(row.user_id).first<IgAccount>();
    if (acct) await checkInstagram(env, acct, row, age);
  }
  if (row.yt_state === "posted" && row.yt_video_id) {
    const acct = await env.DB.prepare("SELECT * FROM yt_accounts WHERE user_id = ?").bind(row.user_id)
      .first<YtAccount & { scopes: string | null }>();
    if (acct) await checkYouTube(env, acct, row, age);
  }
}

export async function loadRow(env: Env, uid: string, id: string): Promise<Row | null> {
  return env.DB.prepare(
    `SELECT id, user_id, publish_at, ig_due_at, yt_due_at, post_state, ig_media_id, yt_state, yt_video_id, metrics_checks
     FROM items WHERE id = ? AND user_id = ?`
  ).bind(id, uid).first<Row>();
}

async function save(env: Env, row: Row, platform: string, age: number, s: Snapshot) {
  await env.DB.prepare(
    `INSERT OR REPLACE INTO metrics (item_id, user_id, platform, fetched_at, age_hours, views, reach, likes, comments, saves, shares,
       avg_watch_sec, watch_pct, skip_rate, follows, profile_visits, subs_gained, subs_lost)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
  ).bind(row.id, row.user_id, platform, nowSec(), Math.round(age * 10) / 10, s.views ?? null, s.reach ?? null, s.likes ?? null,
    s.comments ?? null, s.saves ?? null, s.shares ?? null, s.avg_watch_sec ?? null, s.watch_pct ?? null, s.skip_rate ?? null,
    s.follows ?? null, s.profile_visits ?? null, s.subs_gained ?? null, s.subs_lost ?? null).run();
}

async function saveComment(env: Env, row: Row, platform: string, c: { id: string; author?: string; text: string; likes?: number; at: number }) {
  await env.DB.prepare(
    `INSERT INTO comments (id, item_id, user_id, platform, author, text, like_count, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET like_count = excluded.like_count, text = excluded.text`
  ).bind(`${platform === "instagram" ? "ig" : "yt"}_${c.id}`, row.id, row.user_id, platform, c.author || null,
    (c.text || "").slice(0, 2000), c.likes || 0, c.at).run();
}

/* ---------- Instagram ---------- */

const num = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : null);

/** Insights come back as [{ name, values: [{ value }] }] or [{ name, total_value: { value } }]. */
function readInsights(data: any[]): Record<string, number | null> {
  const out: Record<string, number | null> = {};
  for (const m of data || []) out[m.name] = num(m.values?.[0]?.value ?? m.total_value?.value);
  return out;
}

const isPermissionError = (e: unknown) =>
  e instanceof Error && /permission|not authorized|\(#10\)|\(#200\)|insufficient|scope/i.test(e.message);

async function checkInstagram(env: Env, acct: IgAccount & { insights_error?: string | null }, row: Row, age: number) {
  const base = `${hostFor(env, acct)}/${env.IG_API_VERSION}`;
  const q = (p: Record<string, string>) => new URLSearchParams({ ...p, access_token: acct.access_token });
  // The basics work with the posting permission alone.
  const media = await igFetch(`${base}/${row.ig_media_id}?${q({ fields: "media_product_type,like_count,comments_count" })}`);
  const s: Snapshot = { likes: num(media.like_count), comments: num(media.comments_count) };
  const reels = media.media_product_type === "REELS";
  const sets = reels
    ? ["views,reach,likes,comments,saved,shares,ig_reels_avg_watch_time,reels_skip_rate", "views,reach,likes,comments,saved,shares"]
    // Photos and carousels also say how many people followed from the post (Instagram doesn't for reels).
    : ["views,reach,likes,comments,saved,shares,follows,profile_visits", "views,reach,likes,comments,saved,shares", "reach,likes,comments,saved"];
  let insightsError: string | null = null;
  for (const metric of sets) {
    try {
      const r = readInsights((await igFetch(`${base}/${row.ig_media_id}/insights?${q({ metric })}`)).data);
      s.views = r.views ?? null;
      s.reach = r.reach ?? null;
      s.likes = r.likes ?? s.likes;
      s.comments = r.comments ?? s.comments;
      s.saves = r.saved ?? null;
      s.shares = r.shares ?? null;
      if (r.ig_reels_avg_watch_time != null) s.avg_watch_sec = Math.round(r.ig_reels_avg_watch_time / 100) / 10; // ms → s
      if (r.reels_skip_rate != null) s.skip_rate = r.reels_skip_rate;
      if (r.follows != null) s.follows = r.follows;
      if (r.profile_visits != null) s.profile_visits = r.profile_visits;
      insightsError = null;
      break;
    } catch (e) {
      // Keep Instagram's own words too, so a wrong or missing permission is easy to spot.
      const said = e instanceof Error ? e.message : String(e);
      insightsError = isPermissionError(e)
        ? `Reconnect Instagram in Settings and allow Clip Studio to see your insights. (Instagram said: ${said})`
        : `Couldn't get Instagram insights: ${said}`;
      if (isPermissionError(e)) break; // a smaller set won't help
    }
  }
  if ((acct.insights_error ?? null) !== insightsError) {
    await env.DB.prepare("UPDATE ig_accounts SET insights_error = ? WHERE user_id = ?").bind(insightsError, acct.user_id).run();
  }
  await save(env, row, "instagram", age, s);

  // Boosted with an ad? (Only answers with Facebook login; quietly skipped otherwise.) Once seen it stays.
  try {
    const b = await igFetch(`${base}/${row.ig_media_id}?${q({ fields: "boost_ads_list" })}`);
    const ads = b.boost_ads_list?.data ?? b.boost_ads_list;
    if (Array.isArray(ads) && ads.length) {
      await env.DB.prepare("UPDATE items SET ad_boosted = 1 WHERE id = ? AND user_id = ?").bind(row.id, row.user_id).run();
    }
  } catch { /* not available for this login */ }

  // Comments (needs the comments permission; skipped quietly without it).
  try {
    const r = await igFetch(`${base}/${row.ig_media_id}/comments?${q({ fields: "id,text,username,timestamp,like_count", limit: "50" })}`);
    for (const c of r.data || []) {
      await saveComment(env, row, "instagram", {
        id: String(c.id), author: c.username, text: c.text || "", likes: c.like_count,
        at: c.timestamp ? Math.floor(Date.parse(c.timestamp) / 1000) : nowSec(),
      });
    }
  } catch (e) {
    if (!(e instanceof IgError)) throw e;
  }
}

/* ---------- YouTube ---------- */

async function checkYouTube(env: Env, acct: YtAccount & { scopes: string | null; analytics_error?: string | null }, row: Row, age: number) {
  const token = await accessToken(env, acct);
  const auth = { headers: { Authorization: `Bearer ${token}` } };
  const { body: v } = await gFetch(`${apiBase(env)}/youtube/v3/videos?${new URLSearchParams({ part: "statistics", id: row.yt_video_id! })}`, auth);
  const st = v?.items?.[0]?.statistics || {};
  const toNum = (x: unknown) => (x == null ? null : Number(x));
  const s: Snapshot = { views: toNum(st.viewCount), likes: toNum(st.likeCount), comments: toNum(st.commentCount) };

  // Watch time needs the analytics permission (added later, so older connections may not have it).
  let analyticsError: string | null = null;
  if ((acct.scopes || "").includes("yt-analytics")) {
    try {
      const today = new Date().toISOString().slice(0, 10);
      const { body: a } = await gFetch(`${analyticsBase(env)}/v2/reports?${new URLSearchParams({
        ids: "channel==MINE", startDate: "2020-01-01", endDate: today,
        metrics: "averageViewDuration,averageViewPercentage,shares,subscribersGained,subscribersLost", filters: `video==${row.yt_video_id}`,
      })}`, auth);
      const r = a?.rows?.[0];
      if (r) {
        s.avg_watch_sec = toNum(r[0]);
        s.watch_pct = toNum(r[1]);
        s.shares = toNum(r[2]);
        s.subs_gained = toNum(r[3]);
        s.subs_lost = toNum(r[4]);
      }
    } catch (e) {
      analyticsError = e instanceof YtError ? e.message : String(e);
    }
  } else {
    analyticsError = "Reconnect YouTube in Settings to see watch time.";
  }
  if ((acct.analytics_error ?? null) !== analyticsError) {
    await env.DB.prepare("UPDATE yt_accounts SET analytics_error = ? WHERE user_id = ?").bind(analyticsError, acct.user_id).run();
  }
  await save(env, row, "youtube", age, s);

  // Comments (read-only; comments may be switched off on the video).
  try {
    const { body: c } = await gFetch(`${apiBase(env)}/youtube/v3/commentThreads?${new URLSearchParams({
      part: "snippet", videoId: row.yt_video_id!, maxResults: "50", order: "time", textFormat: "plainText",
    })}`, auth);
    for (const t of c?.items || []) {
      const top = t.snippet?.topLevelComment;
      const sn = top?.snippet || {};
      await saveComment(env, row, "youtube", {
        id: String(top?.id || t.id), author: sn.authorDisplayName, text: sn.textDisplay || sn.textOriginal || "",
        likes: Number(sn.likeCount || 0), at: sn.publishedAt ? Math.floor(Date.parse(sn.publishedAt) / 1000) : nowSec(),
      });
    }
  } catch (e) {
    if (!(e instanceof YtError)) throw e;
  }
}
