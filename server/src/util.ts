export interface Env {
  DB: D1Database;
  MEDIA: R2Bucket;
  PUBLIC_URL: string;
  APPLE_BUNDLE_ID: string;
  APP_URL_SCHEME: string;
  IG_APP_ID: string;
  /** Unified login: the "Login URL" Meta generates for your configuration. When set, the server uses Unified login. */
  IG_LOGIN_URL?: string;
  /** Optional: the Instagram account ID from Meta's dashboard, used if Meta doesn't report which account was shared. */
  IG_ACCOUNT_ID?: string;
  IG_API_VERSION: string;
  CLAUDE_MODEL: string;
  CLAUDE_MAX_TOKENS: string;
  CLAUDE_DAILY_LIMIT: string;
  SESSION_SECRET: string;
  ANTHROPIC_API_KEY: string;
  IG_APP_SECRET: string;
  DEV_LOGIN_KEY?: string;
  /** Shown on the homepage, privacy policy and terms. */
  CONTACT_EMAIL?: string;
  /** Google Cloud OAuth client (Web application) for YouTube uploads. */
  GOOGLE_CLIENT_ID?: string;
  GOOGLE_CLIENT_SECRET?: string;
  GOOGLE_AUTH_URL?: string;
  GOOGLE_OAUTH_BASE?: string;
  YT_API_BASE?: string;
  YT_ANALYTICS_BASE?: string;
  // Test-only overrides so local tests can point at fake services.
  ANTHROPIC_BASE?: string;
  IG_GRAPH_BASE?: string;
  IG_OAUTH_BASE?: string;
  FB_GRAPH_BASE?: string;
  APPLE_KEYS_URL?: string;
}

export const nowSec = () => Math.floor(Date.now() / 1000);

export function newId(prefix = ""): string {
  const b = new Uint8Array(12);
  crypto.getRandomValues(b);
  return prefix + [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
}

export function b64url(data: ArrayBuffer | Uint8Array | string): string {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : new Uint8Array(data);
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function b64urlDecode(s: string): Uint8Array {
  s = s.replace(/-/g, "+").replace(/_/g, "/");
  while (s.length % 4) s += "=";
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function hmacKey(secret: string) {
  return crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
}

export async function hmac(secret: string, msg: string): Promise<string> {
  const sig = await crypto.subtle.sign("HMAC", await hmacKey(secret), new TextEncoder().encode(msg));
  return b64url(sig);
}

export async function hmacVerify(secret: string, msg: string, sig: string): Promise<boolean> {
  try {
    return await crypto.subtle.verify("HMAC", await hmacKey(secret), b64urlDecode(sig), new TextEncoder().encode(msg));
  } catch {
    return false;
  }
}

/** A short, signed link Instagram can use to download one file. */
export async function signedMediaUrl(env: Env, key: string, ttlSec = 6 * 3600): Promise<string> {
  const exp = nowSec() + ttlSec;
  const sig = await hmac(env.SESSION_SECRET, `media:${key}:${exp}`);
  return `${env.PUBLIC_URL}/m/${encodeURIComponent(key)}?exp=${exp}&sig=${sig}`;
}

/** Deletes a post's files once every platform that needs them is done: Instagram has posted, and
 *  YouTube is either off or has posted too. Posts that aren't auto-posting keep their files. */
export async function cleanupIfDone(env: Env, itemId: string): Promise<boolean> {
  const row = await env.DB.prepare("SELECT media, post_state, yt_state FROM items WHERE id = ?").bind(itemId)
    .first<{ media: string; post_state: string | null; yt_state: string | null }>();
  if (!row || row.post_state !== "posted" || (row.yt_state != null && row.yt_state !== "posted")) return false;
  const media: { key: string }[] = JSON.parse(row.media || "[]");
  await env.DB.prepare("UPDATE items SET media = '[]', updated_at = ? WHERE id = ?").bind(nowSec(), itemId).run();
  for (const m of media) {
    // A "posted now" copy shares its files with the original: keep them while either still needs them.
    if (await mediaInUse(env, m.key)) continue;
    await env.MEDIA.delete(m.key);
    await env.DB.prepare("DELETE FROM media WHERE key = ?").bind(m.key).run();
  }
  return true;
}

/** True when any post still lists this file. */
export async function mediaInUse(env: Env, key: string): Promise<boolean> {
  const row = await env.DB.prepare("SELECT 1 FROM items WHERE instr(media, ?) > 0 LIMIT 1").bind(`"${key}"`).first();
  return !!row;
}

export class HttpError extends Error {
  constructor(public status: number, public code: string, message: string) {
    super(message);
  }
}
