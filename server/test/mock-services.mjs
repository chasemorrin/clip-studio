// Fake Apple, Claude, Instagram, Google and YouTube servers for local testing.
import http from "node:http";
import crypto from "node:crypto";

export const log = [];
const { publicKey, privateKey } = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
const jwk = { ...publicKey.export({ format: "jwk" }), kid: "test-kid", alg: "RS256", use: "sig" };

export function appleToken({ sub = "apple-user-1", aud = "com.chasemorrin.clipstudio", exp = Math.floor(Date.now() / 1000) + 600 } = {}) {
  const b = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
  const head = b({ alg: "RS256", kid: "test-kid" });
  const body = b({ iss: "https://appleid.apple.com", aud, sub, exp, iat: exp - 600 });
  const sig = crypto.sign("RSA-SHA256", Buffer.from(`${head}.${body}`), privateKey).toString("base64url");
  return `${head}.${body}.${sig}`;
}

let containerN = 0;
const containers = new Map(); // id -> { checks, fail, fetched }
export const state = { failNextContainer: false, claudeBodies: [], ytUploads: [], ytFailNext: 0, ytRevoked: [] };
let ytSession = 0;
const ytSessions = new Map();

function send(res, code, obj) { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify(obj)); }

export function start(port) {
  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, `http://127.0.0.1:${port}`);
    const chunks = [];
    for await (const ch of req) chunks.push(ch);
    const raw = Buffer.concat(chunks);
    const body = raw.toString();
    log.push(`${req.method} ${url.pathname}${url.search}`);
    const p = url.pathname;

    if (p === "/apple/keys") return send(res, 200, { keys: [jwk] });

    // Google sign-in
    if (p === "/token" && req.method === "POST") {
      const f = new URLSearchParams(body);
      if (f.get("client_id") !== "test-g-client" || f.get("client_secret") !== "test-g-secret") return send(res, 401, { error: "invalid_client" });
      if (f.get("grant_type") === "authorization_code") {
        if (f.get("code") !== "good-g-code") return send(res, 400, { error: "invalid_grant", error_description: "Bad code" });
        const scope = f.get("code") === "good-g-code" ? "https://www.googleapis.com/auth/youtube.upload https://www.googleapis.com/auth/youtube.readonly https://www.googleapis.com/auth/yt-analytics.readonly" : "";
        return send(res, 200, { access_token: "ya29-1", expires_in: 3599, refresh_token: "1//refresh-1", scope, token_type: "Bearer" });
      }
      if (f.get("grant_type") === "refresh_token") {
        if (f.get("refresh_token") !== "1//refresh-1") return send(res, 400, { error: "invalid_grant", error_description: "Token has been expired or revoked." });
        return send(res, 200, { access_token: "ya29-2", expires_in: 3599, token_type: "Bearer" });
      }
    }
    if (p === "/revoke") { state.ytRevoked.push(new URLSearchParams(body).get("token")); return send(res, 200, {}); }
    const bearer = (req.headers.authorization || "").replace(/^Bearer /, "");
    if (p === "/youtube/v3/channels") {
      if (!bearer.startsWith("ya29-")) return send(res, 401, { error: { message: "Invalid Credentials" } });
      return send(res, 200, { items: [{ id: "UC123", snippet: { title: "Chase Morrin", customUrl: "@chasemorrin" }, statistics: { subscriberCount: "340" },
        contentDetails: { relatedPlaylists: { uploads: "UU123" } } }] });
    }
    // The channel's uploads: one made in YouTube itself (recent) and one too old for the first import.
    if (p === "/youtube/v3/playlistItems") {
      if (url.searchParams.get("playlistId") !== "UU123") return send(res, 404, { error: { message: "not found" } });
      const day = 86400_000;
      return send(res, 200, { items: [
        { snippet: { title: "Solo piano, live in YouTube", description: "From the app", publishedAt: new Date(Date.now() - 2 * day).toISOString() },
          contentDetails: { videoId: "ytext1", videoPublishedAt: new Date(Date.now() - 2 * day).toISOString() } },
        { snippet: { title: "Old one", description: "", publishedAt: new Date(Date.now() - 45 * day).toISOString() },
          contentDetails: { videoId: "ytold1", videoPublishedAt: new Date(Date.now() - 45 * day).toISOString() } },
      ] });
    }
    if (p === "/upload/youtube/v3/videos" && req.method === "POST") {
      if (!bearer.startsWith("ya29-")) return send(res, 401, { error: { message: "Invalid Credentials" } });
      if (state.ytFailNext > 0) { state.ytFailNext--; return send(res, 503, { error: { message: "Backend Error", errors: [{ reason: "backendError" }] } }); }
      if (url.searchParams.get("uploadType") !== "resumable") return send(res, 400, { error: { message: "expected resumable" } });
      const id = ++ytSession;
      ytSessions.set(id, { meta: JSON.parse(body), length: Number(req.headers["x-upload-content-length"]), type: req.headers["x-upload-content-type"], bearer });
      res.writeHead(200, { location: `http://127.0.0.1:${port}/upload-session/${id}` });
      return res.end();
    }
    if (p === "/youtube/v3/videos" && req.method === "GET") {
      if (!bearer.startsWith("ya29-")) return send(res, 401, { error: { message: "Invalid Credentials" } });
      return send(res, 200, { items: [{ id: url.searchParams.get("id"), statistics: { viewCount: "530", likeCount: "22", commentCount: "1" } }] });
    }
    if (p === "/v2/reports") {
      if (url.searchParams.get("dimensions") === "day") return send(res, 200, { rows: [[new Date(Date.now() - 2 * 86400_000).toISOString().slice(0, 10), 3, 1], [new Date(Date.now() - 86400_000).toISOString().slice(0, 10), 5, 0]] });
      if (!url.searchParams.get("filters")?.startsWith("video==")) return send(res, 400, { error: { message: "bad filter" } });
      return send(res, 200, { rows: [[11.5, 76.2, 4, 6, 1]] });
    }
    if (p === "/youtube/v3/commentThreads") {
      return send(res, 200, { items: [{ id: "t1", snippet: { topLevelComment: { id: `Ugx1-${url.searchParams.get("videoId")}`, snippet: {
        authorDisplayName: "@bassplayer", textDisplay: "Great feel", likeCount: 2, publishedAt: "2026-11-30T14:00:00Z" } } } }] });
    }
    if (p.startsWith("/upload-session/") && req.method === "PUT") {
      const sess = ytSessions.get(Number(p.split("/").pop()));
      if (!sess) return send(res, 404, { error: { message: "no session" } });
      if (raw.length !== sess.length) return send(res, 400, { error: { message: `got ${raw.length} bytes, expected ${sess.length}` } });
      const vid = `vid${state.ytUploads.length + 1}`;
      state.ytUploads.push({ ...sess, bytes: raw.length, first: raw[1000], id: vid });
      // Unaudited API projects: YouTube locks uploads to private.
      return send(res, 200, { id: vid, status: { uploadStatus: "uploaded", privacyStatus: "private" } });
    }

    if (p === "/v1/messages") {
      const b = JSON.parse(body);
      state.claudeBodies.push(b);
      if (req.headers["x-api-key"] !== "test-anthropic-key") return send(res, 401, { error: { message: "bad key" } });
      if (state.claudeReply && b.tools?.length) return send(res, 200, { content: [{ type: "tool_use", id: "tu1", name: b.tools[0].name, input: JSON.parse(state.claudeReply) }], stop_reason: "tool_use" });
      if (state.claudeReply) return send(res, 200, { content: [{ type: "text", text: state.claudeReply }], stop_reason: "end_turn" });
      return send(res, 200, { content: [{ type: "text", text: `echo:${b.messages[0].content}` }], stop_reason: "end_turn", usage: { input_tokens: 5, output_tokens: 3 } });
    }

    if (p === "/oauth/access_token") {
      const f = new URLSearchParams(body);
      if (f.get("code") !== "good-code" || f.get("client_secret") !== "test-ig-secret") return send(res, 400, { error_message: "bad code" });
      return send(res, 200, { data: [{ access_token: "short-tok", user_id: "1789", permissions: "instagram_business_basic" }] });
    }
    if (p === "/access_token") return send(res, 200, { access_token: "long-tok-1", token_type: "bearer", expires_in: 5184000 });
    if (p === "/refresh_access_token") return send(res, 200, { access_token: "long-tok-refreshed", token_type: "bearer", expires_in: 5184000 });
    if (p === "/v25.0/me" && !url.searchParams.get("fields")?.includes("client_business_id")) return send(res, 200, { user_id: "1789", username: "chasemorrin_test" });

    // Unified login (Facebook Login for Business with a configuration)
    if (p === "/v25.0/oauth/access_token") {
      const q = url.searchParams;
      if (q.get("code") !== "good-code" || q.get("client_secret") !== "test-ig-secret" || q.get("client_id") !== "test-app") {
        return send(res, 400, { error: { message: "bad code" } });
      }
      return send(res, 200, { access_token: "suat-tok", token_type: "bearer" });
    }
    // Like Meta's real behaviour when the app and account share a business portfolio:
    // nothing in assigned accounts or token scopes; the account shows up on the business.
    if (p === "/v25.0/me/assigned_instagram_accounts") return send(res, 200, { data: [] });
    if (p === "/v25.0/debug_token") return send(res, 200, { data: { granular_scopes: [{ scope: "instagram_basic" }, { scope: "instagram_content_publish" }] } });
    if (p === "/v25.0/me" && url.searchParams.get("fields")?.includes("client_business_id")) return send(res, 200, { id: "sysuser1", client_business_id: "biz1" });
    if (p === "/v25.0/biz1/instagram_business_accounts") return send(res, 400, { error: { message: "Unsupported get request", code: 100 } });
    if (p === "/v25.0/biz1/owned_instagram_accounts") return send(res, 200, { data: [{ id: "1789", username: "chasemorrin_test" }] });
    // Followers: the total, and new followers per day.
    if (p === "/v25.0/1789" && (url.searchParams.get("fields") || "").includes("followers_count")) return send(res, 200, { followers_count: 812 });
    if (p === "/v25.0/1789/insights" && url.searchParams.get("metric") === "follower_count") {
      return send(res, 200, { data: [{ name: "follower_count", period: "day", values: [
        // Two recent days (relative to now, so they stay inside the 30-day window).
        { value: 4, end_time: new Date(Date.now() - 2 * 86400_000).toISOString().slice(0, 10) + "T08:00:00+0000" },
        { value: 9, end_time: new Date(Date.now() - 86400_000).toISOString().slice(0, 10) + "T08:00:00+0000" }] }] });
    }
    if (p === "/v25.0/1789" && req.method === "GET") return send(res, 200, { id: "1789", username: "chasemorrin_test" });

    let m;
    // The account's posts: one made straight in Instagram (recent), one too old for the first import.
    if (p === "/v25.0/1789/media" && req.method === "GET") {
      const day = 86400_000;
      return send(res, 200, { data: [
        { id: "media_c900", caption: "Late night trio\n#jazz", media_type: "VIDEO", media_product_type: "REELS",
          timestamp: new Date(Date.now() - 3 * day).toISOString(), permalink: "https://instagram.com/reel/ext900" },
        { id: "media_c901", caption: "Story", media_type: "IMAGE", media_product_type: "STORY", timestamp: new Date(Date.now() - day).toISOString() },
        { id: "media_c902", caption: "Ancient", media_type: "IMAGE", media_product_type: "FEED", timestamp: new Date(Date.now() - 40 * day).toISOString() },
      ] });
    }
    if ((m = p.match(/^\/v25\.0\/1789\/media$/)) && req.method === "POST") {
      const q = url.searchParams;
      const mediaUrl = q.get("video_url") || q.get("image_url");
      let fetched = null;
      if (mediaUrl) {
        // Instagram downloads the file: make sure the signed link really works.
        const r = await fetch(mediaUrl);
        fetched = { status: r.status, bytes: (await r.arrayBuffer()).byteLength };
        if (r.status !== 200) return send(res, 400, { error: { message: `could not download media (${r.status})`, code: 9004 } });
      }
      const id = `c${++containerN}`;
      containers.set(id, { checks: 0, fail: state.failNextContainer, fetched, params: Object.fromEntries(q) });
      state.failNextContainer = false;
      return send(res, 200, { id });
    }
    if ((m = p.match(/^\/v25\.0\/1789\/media_publish$/))) {
      const cid = url.searchParams.get("creation_id");
      if (!containers.has(cid)) return send(res, 400, { error: { message: "unknown container" } });
      return send(res, 200, { id: `media_${cid}` });
    }
    if ((m = p.match(/^\/v25\.0\/(c\d+)$/))) {
      const c = containers.get(m[1]);
      if (!c) return send(res, 400, { error: { message: "unknown container" } });
      c.checks++;
      if (c.fail) return send(res, 200, { status_code: "ERROR", status: "Error: unsupported video" });
      const video = c.params.media_type === "REELS" || c.params.media_type === "VIDEO" || c.params.media_type === "CAROUSEL";
      return send(res, 200, { status_code: video && c.checks < 2 ? "IN_PROGRESS" : "FINISHED" });
    }
    // Results: basics, insights and comments for a posted reel.
    if ((m = p.match(/^\/v25\.0\/(media_c\d+)$/)) && (url.searchParams.get("fields") || "").includes("media_product_type")) {
      return send(res, 200, { media_product_type: "REELS", like_count: 40, comments_count: 2 });
    }
    if ((m = p.match(/^\/v25\.0\/(media_c\d+)\/insights$/))) {
      if (state.igInsightsDenied) return send(res, 400, { error: { message: "(#10) Application does not have permission for this action", code: 10 } });
      const vals = { views: 1200, reach: 900, likes: 41, comments: 2, saved: 15, shares: 7, ig_reels_avg_watch_time: 8400, reels_skip_rate: 32.5 };
      return send(res, 200, { data: url.searchParams.get("metric").split(",").map((n) => ({ name: n, period: "lifetime", values: [{ value: vals[n] }] })) });
    }
    if ((m = p.match(/^\/v25\.0\/(media_c\d+)\/comments$/))) {
      return send(res, 200, { data: [
        { id: `${m[1]}_1`, text: "That voicing!", username: "jazzfan", timestamp: "2026-11-30T12:00:00+0000", like_count: 3 },
        { id: `${m[1]}_2`, text: "Lesson please", username: "pianostudent", timestamp: "2026-11-30T13:00:00+0000", like_count: 0 },
      ] });
    }
    if ((m = p.match(/^\/v25\.0\/(media_c\d+)$/))) return send(res, 200, { permalink: `https://www.instagram.com/reel/${m[1]}/` });

    send(res, 404, { error: { message: `mock: no route ${p}` } });
  });
  return new Promise((r) => server.listen(port, "127.0.0.1", () => r(server)));
}

export { containers };
