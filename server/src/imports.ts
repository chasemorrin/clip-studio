import { Env, newId, nowSec } from "./util";
import { IgAccount, hostFor, igFetch } from "./instagram";
import { YtAccount, accessToken, apiBase, gFetch } from "./youtube";

// Posts made outside Clip Studio: every few hours, look for posts on the connected Instagram and
// YouTube accounts that the app doesn't know about, and add them as already-posted items
// (source = "instagram" / "youtube"). From there their results are checked like any other post.

/** How far back the first look goes. */
export const FIRST_IMPORT_DAYS = 30;
/** Later looks go back this far (a little overlap, nothing is added twice). */
const LATER_DAYS = 7;
const EVERY = 6 * 3600;

const titleFrom = (text: string, fallback: string) => {
  const line = (text || "").split("\n").map((l) => l.trim()).find((l) => l && !l.startsWith("#")) || "";
  return (line.length > 80 ? line.slice(0, 77).trimEnd() + "…" : line) || fallback;
};
const dayOf = (sec: number) => new Date(sec * 1000).toISOString().slice(0, 10);

async function lastImport(env: Env, uid: string, platform: string): Promise<number | null> {
  const r = await env.DB.prepare("SELECT last_at FROM imports WHERE user_id = ? AND platform = ?").bind(uid, platform)
    .first<{ last_at: number }>();
  return r?.last_at ?? null;
}
async function markImport(env: Env, uid: string, platform: string) {
  await env.DB.prepare(
    "INSERT INTO imports (user_id, platform, last_at) VALUES (?, ?, ?) ON CONFLICT(user_id, platform) DO UPDATE SET last_at = excluded.last_at"
  ).bind(uid, platform, nowSec()).run();
}

/** Brings in Instagram posts made outside the app. Returns how many were added. */
export async function importInstagram(env: Env, acct: IgAccount): Promise<number> {
  const last = await lastImport(env, acct.user_id, "instagram");
  const since = nowSec() - (last == null ? FIRST_IMPORT_DAYS : LATER_DAYS) * 86400;
  const base = `${hostFor(env, acct)}/${env.IG_API_VERSION}`;
  let url: string | null = `${base}/${acct.ig_user_id}/media?${new URLSearchParams({
    fields: "id,caption,media_type,media_product_type,timestamp,permalink",
    limit: "50",
    access_token: acct.access_token,
  })}`;
  let added = 0;
  for (let page = 0; url && page < 6; page++) {
    const body: any = await igFetch(url);
    let older = false;
    for (const m of body.data || []) {
      const at = Math.floor(Date.parse(m.timestamp) / 1000);
      if (!Number.isFinite(at)) continue;
      if (at < since) { older = true; break; }
      if (m.media_product_type === "STORY") continue;
      const known = await env.DB.prepare("SELECT 1 FROM items WHERE user_id = ? AND ig_media_id = ? LIMIT 1")
        .bind(acct.user_id, String(m.id)).first();
      if (known) continue;
      const format = m.media_type === "CAROUSEL_ALBUM" ? "carousel" : m.media_type === "IMAGE" ? "photo" : "reel";
      const now = nowSec();
      await env.DB.prepare(
        `INSERT INTO items (id, user_id, title, pillar, format, date, status, caption, media, publish_at, ig_due_at,
           post_state, ig_media_id, ig_permalink, source, created_at, updated_at)
         VALUES (?, ?, ?, 'live', ?, ?, 'posted', ?, '[]', ?, ?, 'posted', ?, ?, 'instagram', ?, ?)`
      ).bind(newId("i_"), acct.user_id, titleFrom(m.caption, "Instagram post"), format, dayOf(at), m.caption || "",
        at, at, String(m.id), m.permalink || null, now, now).run();
      added++;
    }
    url = older ? null : body.paging?.next || null;
  }
  await markImport(env, acct.user_id, "instagram");
  return added;
}

/** Brings in YouTube videos made outside the app. Returns how many were added. */
export async function importYouTube(env: Env, acct: YtAccount): Promise<number> {
  const last = await lastImport(env, acct.user_id, "youtube");
  const since = nowSec() - (last == null ? FIRST_IMPORT_DAYS : LATER_DAYS) * 86400;
  const token = await accessToken(env, acct);
  const auth = { headers: { Authorization: `Bearer ${token}` } };
  const { body: ch } = await gFetch(`${apiBase(env)}/youtube/v3/channels?${new URLSearchParams({ part: "contentDetails", mine: "true" })}`, auth);
  const uploads = ch?.items?.[0]?.contentDetails?.relatedPlaylists?.uploads;
  let added = 0;
  if (uploads) {
    let pageToken: string | undefined;
    for (let page = 0; page < 4; page++) {
      const q = new URLSearchParams({ part: "snippet,contentDetails", playlistId: uploads, maxResults: "50" });
      if (pageToken) q.set("pageToken", pageToken);
      const { body } = await gFetch(`${apiBase(env)}/youtube/v3/playlistItems?${q}`, auth);
      let older = false;
      for (const v of body?.items || []) {
        const id = v.contentDetails?.videoId;
        const at = Math.floor(Date.parse(v.contentDetails?.videoPublishedAt || v.snippet?.publishedAt) / 1000);
        if (!id || !Number.isFinite(at)) continue;
        if (at < since) { older = true; break; }
        const known = await env.DB.prepare("SELECT 1 FROM items WHERE user_id = ? AND yt_video_id = ? LIMIT 1")
          .bind(acct.user_id, String(id)).first();
        if (known) continue;
        const now = nowSec();
        const title = v.snippet?.title || "YouTube video";
        await env.DB.prepare(
          `INSERT INTO items (id, user_id, title, pillar, format, date, status, caption, media, publish_at, yt_due_at,
             yt_state, yt_video_id, yt_title, yt_description, source, created_at, updated_at)
           VALUES (?, ?, ?, 'live', 'reel', ?, 'posted', ?, '[]', ?, ?, 'posted', ?, ?, ?, 'youtube', ?, ?)`
        ).bind(newId("i_"), acct.user_id, titleFrom(title, "YouTube video"), dayOf(at), v.snippet?.description || "",
          at, at, String(id), title, v.snippet?.description || "", now, now).run();
        added++;
      }
      pageToken = body?.nextPageToken;
      if (older || !pageToken) break;
    }
  }
  await markImport(env, acct.user_id, "youtube");
  return added;
}

/** One user's accounts, now (pull to refresh on the Results tab). */
export async function importUser(env: Env, uid: string): Promise<void> {
  const ig = await env.DB.prepare("SELECT * FROM ig_accounts WHERE user_id = ?").bind(uid).first<IgAccount>();
  if (ig) { try { await importInstagram(env, ig); } catch (e) { console.log("import ig", String(e)); } }
  const yt = await env.DB.prepare("SELECT * FROM yt_accounts WHERE user_id = ?").bind(uid).first<YtAccount>();
  if (yt) { try { await importYouTube(env, yt); } catch (e) { console.log("import yt", String(e)); } }
}

/** Called every 5 minutes: one account that hasn't been looked at for a few hours. */
export async function runImports(env: Env): Promise<void> {
  const due = nowSec() - EVERY;
  const ig = await env.DB.prepare(
    `SELECT a.* FROM ig_accounts a LEFT JOIN imports i ON i.user_id = a.user_id AND i.platform = 'instagram'
     WHERE i.last_at IS NULL OR i.last_at < ? LIMIT 1`
  ).bind(due).first<IgAccount>();
  if (ig) { try { await importInstagram(env, ig); } catch (e) { console.log("import ig", String(e)); await markImport(env, ig.user_id, "instagram"); } }
  const yt = await env.DB.prepare(
    `SELECT a.* FROM yt_accounts a LEFT JOIN imports i ON i.user_id = a.user_id AND i.platform = 'youtube'
     WHERE i.last_at IS NULL OR i.last_at < ? LIMIT 1`
  ).bind(due).first<YtAccount>();
  if (yt) { try { await importYouTube(env, yt); } catch (e) { console.log("import yt", String(e)); await markImport(env, yt.user_id, "youtube"); } }
}
