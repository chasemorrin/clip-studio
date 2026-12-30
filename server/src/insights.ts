import { Env, HttpError, nowSec } from "./util";

// "What's working": once enough posts have a few days of results, Claude compares what each clip
// was like (length, on-screen text, caption, time posted…) with how it did, and writes findings plus
// guidance the app passes along when Claude suggests on-screen text and captions.

/** Posts with at least 3 days of results needed before the findings mean much. */
export const MIN_POSTS = 15;
const MATURE_HOURS = 72;

interface ItemRow {
  id: string; title: string; caption: string; format: string; plan: string | null; media: string;
  publish_at: number | null; ig_due_at: number | null; yt_due_at: number | null; yt_title: string | null; source: string | null;
  ad_boosted: number | null; boosted: number | null;
}
interface MetricRow {
  item_id: string; platform: string; age_hours: number; views: number | null; reach: number | null; likes: number | null;
  comments: number | null; saves: number | null; shares: number | null; avg_watch_sec: number | null; watch_pct: number | null; skip_rate: number | null;
  follows: number | null; profile_visits: number | null; subs_gained: number | null; subs_lost: number | null;
}

/** Posts whose latest results are at least 3 days old, with what each clip was like. */
async function dataset(env: Env, uid: string, timeZone: string) {
  const { results: metrics } = await env.DB.prepare(
    `SELECT m.* FROM metrics m JOIN (SELECT item_id, platform, MAX(fetched_at) f FROM metrics WHERE user_id = ? GROUP BY item_id, platform) l
       ON m.item_id = l.item_id AND m.platform = l.platform AND m.fetched_at = l.f`
  ).bind(uid).all<MetricRow>();
  const mature = new Map<string, MetricRow[]>();
  for (const m of metrics) {
    if (m.age_hours < MATURE_HOURS) continue;
    mature.set(m.item_id, [...(mature.get(m.item_id) || []), m]);
  }
  if (!mature.size) return [];
  const ids = [...mature.keys()];
  const { results: items } = await env.DB.prepare(
    `SELECT id, title, caption, format, plan, media, publish_at, ig_due_at, yt_due_at, yt_title, source, ad_boosted, boosted FROM items
     WHERE user_id = ? AND id IN (${ids.map(() => "?").join(",")})
     ORDER BY COALESCE(ig_due_at, yt_due_at, publish_at, 0)`
  ).bind(uid, ...ids).all<ItemRow>();

  const fmt = new Intl.DateTimeFormat("en-US", { timeZone, weekday: "short", hour: "numeric", hour12: true });
  return items.map((it) => {
    let plan: any = null;
    try { plan = it.plan ? JSON.parse(it.plan) : null; } catch { /* ignore */ }
    const posted = (it.ig_due_at ?? it.yt_due_at ?? it.publish_at ?? 0) * 1000;
    const media = JSON.parse(it.media || "[]");
    const seconds = plan && plan.end != null && plan.start != null ? Math.round(plan.end - plan.start) : null;
    const results: Record<string, unknown> = {};
    for (const m of mature.get(it.id) || []) {
      const r: Record<string, unknown> = {};
      for (const k of ["views", "reach", "likes", "comments", "saves", "shares", "avg_watch_sec", "watch_pct", "skip_rate",
        "follows", "profile_visits", "subs_gained", "subs_lost"] as const) {
        if (m[k] != null) r[k] = m[k];
      }
      // Rates, so posts of any size compare fairly (and an ad's extra views don't flatter them).
      if (m.views) {
        const per1k = (n: number | null) => (n == null ? undefined : Math.round((n / m.views!) * 10000) / 10);
        r.likes_per_1k_views = per1k(m.likes);
        r.comments_per_1k_views = per1k(m.comments);
        r.shares_per_1k_views = per1k(m.shares);
        r.saves_per_1k_views = per1k(m.saves);
      }
      if (m.watch_pct == null && m.avg_watch_sec != null && seconds) {
        r.avg_pct_watched = Math.min(100, Math.round((m.avg_watch_sec / seconds) * 100));
      }
      r.days_after_posting = Math.round(m.age_hours / 24);
      results[m.platform] = r;
    }
    return {
      title: it.title,
      posted: posted ? fmt.format(new Date(posted)) : null,
      format: it.format,
      seconds,
      on_screen_text: plan?.onScreenText || null,
      text_seconds: plan?.textSeconds ?? null,
      text_color: plan?.textColor ?? null,
      text_position: plan?.textTop != null ? (plan.textTop < 700 ? "top" : plan.textTop < 1300 ? "middle" : "bottom") : null,
      carousel_items: Array.isArray(media) && media.filter((m: any) => m.type !== "youtube").length > 1
        ? media.filter((m: any) => m.type !== "youtube").length : null,
      caption: (it.caption || "").slice(0, 400),
      youtube_title: it.yt_title,
      // Posted straight in Instagram or YouTube: no on-screen text or clip length is known for it.
      posted_outside_app: it.source ? true : undefined,
      // Paid views: its reach, views and follows came partly from an ad.
      boosted_with_ad: (it.boosted ?? it.ad_boosted) === 1 ? true : undefined,
      results,
    };
  });
}

export async function readiness(env: Env, uid: string): Promise<{ have: number; need: number }> {
  const r = await env.DB.prepare(
    `SELECT COUNT(DISTINCT item_id) n FROM metrics WHERE user_id = ? AND age_hours >= ?`
  ).bind(uid, MATURE_HOURS).first<{ n: number }>();
  return { have: r?.n || 0, need: MIN_POSTS };
}

export async function cachedInsights(env: Env, uid: string) {
  const row = await env.DB.prepare("SELECT created_at, post_count, body FROM insights WHERE user_id = ?").bind(uid)
    .first<{ created_at: number; post_count: number; body: string }>();
  return row ? { createdAt: row.created_at, postCount: row.post_count, ...JSON.parse(row.body) } : null;
}

const SYSTEM = `You analyze a musician's short-form video results (Instagram Reels and YouTube Shorts) to find what works for their audience.
You get one JSON object per post: what the clip was like (length, on-screen text and how long/where it showed, caption, when it was posted, carousel or not) and its results some days after posting.
Compare posts against this creator's own typical results, not against the internet. The creator wants to gain followers and subscribers, but Instagram can't say which reel brought a follower, so judge posts on concrete measures of how the content itself landed:
- Retention first: % watched ("watch_pct" on YouTube, "avg_pct_watched" on Instagram), average watch time and skip rate (lower is better). People who watch to the end are the ones who follow.
- Then sharing and saving (shares_per_1k_views, saves_per_1k_views): the strongest signs someone wants more of you.
- Then comments and likes per 1,000 views, then views and reach.
- "follows" (photos/carousels) and "subs_gained" (YouTube) are exact counts from the platform; use them, but don't guess follows for reels.
Posts with "boosted_with_ad": true had paid views. Never call them a top post or credit their content for their views, reach or follows; only their rates (% watched, shares/saves/likes per 1,000 views) say anything about the content, and say so when you mention them.
Write every field except notesForSuggestions to the creator directly, in the second person ("you", "your posts"), never "he" or "the creator". Be honest about sample size: with few posts, say patterns are early. Never invent numbers; cite real ones from the data.
Always answer by calling the save_insights tool once, with no other text. Its fields:
{
  "summary": "2-3 plain sentences on the clearest patterns",
  "findings": [ { "title": "short headline", "detail": "1-2 sentences with the numbers behind it", "strength": "strong" | "some" | "early" } ],
  "onScreenText": "what on-screen text has worked best (wording, length, how long it shows, color/position if it matters), with examples from their best posts",
  "captions": "what captions and YouTube titles have worked best, with examples",
  "length": "what clip lengths have done best",
  "timing": "which days and times have done best",
  "bestPosts": [ "title of a standout post (never one boosted with an ad)", ... up to 3 ],
  "retention": "what keeps people watching: % watched, watch time and skip rate, with numbers and examples",
  "engagement": "what gets shares, saves, comments and likes (per 1,000 views), with numbers and examples",
  "notesForSuggestions": "A compact paragraph (max 120 words) of concrete guidance for an AI that will write this creator's future on-screen text, captions and pick clip lengths. Only include what the data supports."
}
Give 3 to 6 findings.`;

const str = { type: "string" };
/** Claude answers through this tool, so the reply always arrives as clean JSON (no stray quotes or cut-off text to parse). */
const SAVE_TOOL = {
  name: "save_insights",
  description: "Save what's working for this creator.",
  input_schema: {
    type: "object",
    properties: {
      summary: str,
      findings: { type: "array", items: { type: "object", properties: { title: str, detail: str, strength: { type: "string", enum: ["strong", "some", "early"] } }, required: ["title", "detail", "strength"] } },
      onScreenText: str, captions: str, length: str, timing: str,
      bestPosts: { type: "array", items: str },
      retention: str, engagement: str, notesForSuggestions: str,
    },
    required: ["summary", "findings", "onScreenText", "captions", "length", "timing", "bestPosts", "retention", "engagement", "notesForSuggestions"],
  },
};

/** Pulls the answer out of Claude's reply: the tool call, or (as a fallback) a JSON object in plain text. */
function readAnswer(out: any): any | null {
  const tool = (out.content || []).find((b: any) => b.type === "tool_use" && b.name === "save_insights");
  if (tool?.input && typeof tool.input === "object" && tool.input.summary) return tool.input;
  const text: string = (out.content || []).filter((b: any) => b.type === "text").map((b: any) => b.text).join("");
  const start = text.indexOf("{"), end = text.lastIndexOf("}");
  try { return JSON.parse(text.slice(start, end + 1)); } catch { return null; }
}

/** Asks Claude for fresh findings and saves them. */
export async function computeInsights(env: Env, uid: string, timeZone: string) {
  const { have, need } = await readiness(env, uid);
  if (have < need) throw new HttpError(409, "not_enough", `What's working starts after ${need} posts have a few days of results (you have ${have}).`);
  // The newest 60 posts: plenty to see patterns, and keeps Claude's reply quick (well under a minute or two).
  const data = (await dataset(env, uid, timeZone)).slice(-60);
  let body: any = null;
  // One retry: a reply that comes back cut off or unreadable usually works the second time.
  for (let attempt = 0; attempt < 2 && !body; attempt++) {
    const res = await fetch(`${env.ANTHROPIC_BASE || "https://api.anthropic.com"}/v1/messages`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-api-key": env.ANTHROPIC_API_KEY, "anthropic-version": "2023-06-01" },
      body: JSON.stringify({
        model: env.CLAUDE_MODEL,
        max_tokens: 8000,
        system: SYSTEM,
        tools: [SAVE_TOOL],
        // This model doesn't allow forcing a tool, so it's asked to (in SYSTEM) and left free to choose.
        tool_choice: { type: "auto" },
        messages: [{ role: "user", content: `Here are ${data.length} posts:\n${JSON.stringify(data)}` }],
      }),
    });
    const out: any = await res.json().catch(() => ({}));
    console.log("insights", uid, data.length, "posts", res.status, out.stop_reason, out.usage?.output_tokens, out.error?.message || "");
    if (!res.ok) throw new HttpError(502, "claude_error", res.status === 429 || res.status === 529 ? "Claude is busy right now. Try again in a minute." : `Claude couldn't read your results (${out.error?.message || res.status}). Try again.`);
    body = readAnswer(out);
  }
  if (!body) throw new HttpError(502, "claude_error", "Claude's answer couldn't be read. Try again.");
  await env.DB.prepare(
    `INSERT INTO insights (user_id, created_at, post_count, body) VALUES (?, ?, ?, ?)
     ON CONFLICT(user_id) DO UPDATE SET created_at = excluded.created_at, post_count = excluded.post_count, body = excluded.body`
  ).bind(uid, nowSec(), data.length, JSON.stringify(body)).run();
  return { createdAt: nowSec(), postCount: data.length, ...body };
}
