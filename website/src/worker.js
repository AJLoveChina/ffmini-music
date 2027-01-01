const APP_STORE_URL = "https://apps.apple.com/us/app/ffmini-music/id6850870336";
const APP_STORE_ID = "6850870336";
const CUSTOM_URL_SCHEME = "ffminimusic";
const SHARE_ORIGIN = "https://music.ffmini.com";
const GOOGLE_JWKS_URL = "https://www.googleapis.com/oauth2/v3/certs";
const HASH_ID_PATTERN = /^[A-Za-z0-9_-]{8,128}$/;
const DRIVE_FILE_ID_PATTERN = /^[A-Za-z0-9_-]{10,200}$/;
const MAX_SHARE_NAME_LENGTH = 120;
const MAX_TRACK_COUNT = 500;
const MANIFEST_FETCH_TIMEOUT_MS = 5000;

const AASA_PAYLOAD = {
  applinks: {
    details: [
      {
        appIDs: ["X3ZY6UN6U6.com.ffmini.music"],
        components: [
          {
            "/": "/s/*",
            comment: "Matches FFmini Music shared playlist links"
          }
        ]
      }
    ]
  }
};

let jwksCache = { keys: [], expiresAt: 0 };

function base64UrlEncode(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function base64UrlDecodeToBytes(input) {
  const normalized = input.replace(/-/g, "+").replace(/_/g, "/");
  const padding = normalized.length % 4 === 0 ? "" : "=".repeat(4 - (normalized.length % 4));
  const binary = atob(normalized + padding);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function base64UrlDecodeToJSON(input) {
  const bytes = base64UrlDecodeToBytes(input);
  return JSON.parse(new TextDecoder().decode(bytes));
}

export function generateShareHashId() {
  const bytes = new Uint8Array(16); // 128 bits of cryptographic randomness
  crypto.getRandomValues(bytes);
  return base64UrlEncode(bytes);
}

function jsonResponse(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "private, no-store",
      "X-Robots-Tag": "noindex, nofollow, noarchive",
      "X-Content-Type-Options": "nosniff",
      ...extraHeaders
    }
  });
}

function htmlResponse(html, status = 200) {
  return new Response(html, {
    status,
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "private, no-store",
      "Referrer-Policy": "no-referrer",
      "X-Robots-Tag": "noindex, nofollow, noarchive",
      "X-Content-Type-Options": "nosniff",
      "X-Frame-Options": "DENY"
    }
  });
}

export function escapeHtml(value) {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function formatBytes(bytes) {
  const num = Number(bytes);
  if (!Number.isFinite(num) || num <= 0) return "";
  const units = ["B", "KB", "MB", "GB"];
  let value = num;
  let unitIndex = 0;
  while (value >= 1000 && unitIndex < units.length - 1) {
    value /= 1000;
    unitIndex += 1;
  }
  const decimals = unitIndex >= 2 ? 1 : 0;
  return `${value.toFixed(decimals)} ${units[unitIndex]}`;
}

function parseMaxAgeSeconds(cacheControlHeader) {
  if (!cacheControlHeader) return 3600;
  const match = /max-age=(\d+)/i.exec(cacheControlHeader);
  if (!match) return 3600;
  const parsed = Number(match[1]);
  return Number.isFinite(parsed) && parsed > 60 ? parsed : 3600;
}

async function fetchGoogleJWKS(fetchImpl, forceRefresh = false) {
  const now = Date.now();
  if (!forceRefresh && jwksCache.keys.length > 0 && now < jwksCache.expiresAt) {
    return jwksCache.keys;
  }
  const resp = await fetchImpl(GOOGLE_JWKS_URL);
  if (!resp.ok) {
    throw new Error(`Failed to fetch Google JWKS (${resp.status})`);
  }
  const data = await resp.json();
  const keys = Array.isArray(data?.keys) ? data.keys : [];
  const ttlMs = parseMaxAgeSeconds(resp.headers.get("cache-control")) * 1000;
  jwksCache = { keys, expiresAt: now + ttlMs };
  return keys;
}

export function clearJWKSCacheForTesting() {
  jwksCache = { keys: [], expiresAt: 0 };
}

export async function verifyGoogleIdToken(token, env, fetchImpl = fetch) {
  if (!token || typeof token !== "string") {
    throw new Error("Missing authorization token.");
  }

  const allowedAudiences = String(env?.GOOGLE_CLIENT_ID ?? "")
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean);

  if (allowedAudiences.length === 0) {
    const err = new Error("Server OAuth client ID is not configured.");
    err.status = 503;
    throw err;
  }

  const parts = token.split(".");
  if (parts.length !== 3) {
    throw new Error("Malformed Google ID token.");
  }

  let header;
  let payload;
  try {
    header = base64UrlDecodeToJSON(parts[0]);
    payload = base64UrlDecodeToJSON(parts[1]);
  } catch {
    throw new Error("Invalid Google ID token encoding.");
  }

  if (header?.alg !== "RS256" || !header?.kid) {
    throw new Error("Unsupported Google ID token algorithm.");
  }

  let keys = await fetchGoogleJWKS(fetchImpl, false);
  let jwk = keys.find((k) => k.kid === header.kid);
  if (!jwk) {
    keys = await fetchGoogleJWKS(fetchImpl, true);
    jwk = keys.find((k) => k.kid === header.kid);
  }
  if (!jwk) {
    throw new Error("Unable to match Google signing key.");
  }

  const cryptoKey = await crypto.subtle.importKey(
    "jwk",
    jwk,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"]
  );

  const signingInput = new TextEncoder().encode(`${parts[0]}.${parts[1]}`);
  const signature = base64UrlDecodeToBytes(parts[2]);
  const validSignature = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5",
    cryptoKey,
    signature,
    signingInput
  );

  if (!validSignature) {
    throw new Error("Invalid Google ID token signature.");
  }

  const nowSeconds = Math.floor(Date.now() / 1000);
  if (typeof payload?.exp !== "number" || payload.exp <= nowSeconds - 60) {
    throw new Error("Google ID token expired.");
  }

  const validIssuers = new Set(["https://accounts.google.com", "accounts.google.com"]);
  if (!validIssuers.has(payload?.iss)) {
    throw new Error("Invalid Google ID token issuer.");
  }

  if (!allowedAudiences.includes(payload?.aud)) {
    throw new Error("Google ID token audience mismatch.");
  }

  if (typeof payload?.sub !== "string" || payload.sub.trim().length === 0) {
    throw new Error("Google ID token missing subject.");
  }

  return {
    sub: payload.sub.trim(),
    email: typeof payload.email === "string" ? payload.email : null
  };
}

function extractBearerToken(request) {
  const auth = request.headers.get("Authorization") ?? "";
  const match = /^Bearer\s+(.+)$/i.exec(auth.trim());
  return match ? match[1].trim() : null;
}

function shareUrlFor(hashId) {
  return `${SHARE_ORIGIN}/s/${encodeURIComponent(hashId)}`;
}

function formatPublicShare(row) {
  return {
    hashId: row.hash_id,
    shareUrl: shareUrlFor(row.hash_id),
    name: row.name,
    manifestFileId: row.manifest_file_id,
    trackCount: Number(row.track_count) || 0,
    createdAt: row.created_at,
    updatedAt: row.updated_at
  };
}

function requireDatabase(env) {
  if (!env?.SHARES_DB) {
    const err = new Error("Sharing database is not configured.");
    err.status = 503;
    throw err;
  }
  return env.SHARES_DB;
}

function validateSharePayload(body) {
  if (!body || typeof body !== "object") {
    return { error: "Invalid JSON request body." };
  }

  const name = typeof body.name === "string" ? body.name.trim() : "";
  if (name.length === 0 || name.length > MAX_SHARE_NAME_LENGTH) {
    return { error: `Share group name must be between 1 and ${MAX_SHARE_NAME_LENGTH} characters.` };
  }

  const manifestFileId = typeof body.manifestFileId === "string" ? body.manifestFileId.trim() : "";
  if (!DRIVE_FILE_ID_PATTERN.test(manifestFileId)) {
    return { error: "Invalid Google Drive manifest file ID." };
  }

  const trackCount = Number(body.trackCount);
  if (!Number.isInteger(trackCount) || trackCount < 1 || trackCount > MAX_TRACK_COUNT) {
    return { error: `Track count must be an integer between 1 and ${MAX_TRACK_COUNT}.` };
  }

  return { name, manifestFileId, trackCount };
}

async function fetchPublicDriveManifest(manifestFileId, fetchImpl = fetch) {
  const url = `https://drive.usercontent.google.com/download?id=${encodeURIComponent(manifestFileId)}&export=download&confirm=t`;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), MANIFEST_FETCH_TIMEOUT_MS);

  try {
    const resp = await fetchImpl(url, {
      redirect: "follow",
      signal: controller.signal
    });
    if (!resp.ok) return null;

    const contentType = (resp.headers.get("content-type") ?? "").toLowerCase();
    if (contentType.includes("text/html")) return null;

    const text = await resp.text();
    if (text.trimStart().startsWith("<")) return null;

    const parsed = JSON.parse(text);
    if (!parsed || typeof parsed !== "object" || !Array.isArray(parsed.tracks)) {
      return null;
    }
    return parsed;
  } catch {
    return null;
  } finally {
    clearTimeout(timeout);
  }
}

function inferFormatLabel(track) {
  if (typeof track?.fileExtension === "string" && track.fileExtension.trim()) {
    return track.fileExtension.trim().toUpperCase().slice(0, 8);
  }
  const name = typeof track?.name === "string" ? track.name : "";
  const dot = name.lastIndexOf(".");
  if (dot > 0 && dot < name.length - 1) {
    return name.slice(dot + 1).toUpperCase().slice(0, 8);
  }
  return "AUDIO";
}

function renderSharePage({ hashId, share, manifest }) {
  const groupName = (typeof manifest?.name === "string" && manifest.name.trim())
    ? manifest.name.trim()
    : share.name;
  const tracks = Array.isArray(manifest?.tracks) ? manifest.tracks : [];
  const displayTrackCount = tracks.length > 0 ? tracks.length : share.trackCount;
  const totalBytes = tracks.reduce((sum, track) => {
    const size = Number(track?.size);
    return sum + (Number.isFinite(size) && size > 0 ? size : 0);
  }, 0);

  const safeTitle = escapeHtml(groupName);
  const encodedHash = encodeURIComponent(hashId);
  const canonicalUrl = `${SHARE_ORIGIN}/s/${encodedHash}`;
  const appDeepLink = `${CUSTOM_URL_SCHEME}://share/${encodedHash}`;
  const trackWord = displayTrackCount === 1 ? "track" : "tracks";
  const summaryParts = [`${displayTrackCount} ${trackWord}`];
  if (totalBytes > 0) {
    summaryParts.push(formatBytes(totalBytes));
  }
  const summaryText = escapeHtml(summaryParts.join(" · "));

  let trackListHtml = "";
  if (tracks.length > 0) {
    const rows = tracks
      .map((track, idx) => {
        const rawTitle = (typeof track?.title === "string" && track.title.trim())
          ? track.title.trim()
          : (typeof track?.name === "string" && track.name.trim() ? track.name.trim() : `Track ${idx + 1}`);
        const formatLabel = escapeHtml(inferFormatLabel(track));
        const sizeLabel = formatBytes(track?.size);
        const metaParts = [formatLabel];
        if (sizeLabel) metaParts.push(escapeHtml(sizeLabel));

        return `
          <li class="share-track">
            <span class="share-track__index">${idx + 1}</span>
            <div class="share-track__info">
              <div class="share-track__title">${escapeHtml(rawTitle)}</div>
              <div class="share-track__meta">${metaParts.join(" · ")}</div>
            </div>
          </li>`;
      })
      .join("");

    trackListHtml = `
      <section class="share-tracks-card" aria-label="Shared tracks">
        <div class="share-tracks-card__header">
          <h2>Tracks</h2>
          <span>${displayTrackCount} ${trackWord}</span>
        </div>
        <ol class="share-track-list">${rows}</ol>
      </section>`;
  } else {
    trackListHtml = `
      <section class="share-tracks-card share-tracks-card--empty">
        <p>Open this link in <strong>FFmini Music</strong> on iPhone to view all tracks, add them to your Google Drive, and play them.</p>
      </section>`;
  }

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${safeTitle} — FFmini Music</title>
  <meta name="robots" content="noindex, nofollow, noarchive">
  <meta name="theme-color" content="#f53f6b">
  <meta name="apple-itunes-app" content="app-id=${APP_STORE_ID}, app-argument=${escapeHtml(canonicalUrl)}">
  <link rel="icon" type="image/png" href="/assets/app-icon.png">
  <link rel="apple-touch-icon" href="/assets/app-icon.png">
  <link rel="stylesheet" href="/styles.css?v=2">
  <style>
    .share-page { padding: 40px 0 72px; }
    .share-hero {
      background: var(--bg-elevated);
      border: 1px solid var(--border);
      border-radius: var(--radius-lg);
      box-shadow: var(--shadow-md);
      padding: 32px 28px;
      text-align: center;
      margin-bottom: 24px;
    }
    .share-hero__badge {
      display: inline-flex;
      align-items: center;
      gap: 8px;
      font-size: 13px;
      font-weight: 600;
      color: var(--accent);
      background: var(--accent-soft);
      padding: 6px 14px;
      border-radius: var(--radius-pill);
      margin-bottom: 16px;
    }
    .share-hero__title {
      margin: 0 0 8px;
      font-size: clamp(26px, 4vw, 34px);
      line-height: 1.2;
      letter-spacing: -0.02em;
      word-break: break-word;
    }
    .share-hero__meta {
      margin: 0 0 24px;
      color: var(--text-secondary);
      font-size: 15px;
    }
    .share-hero__actions {
      display: flex;
      flex-wrap: wrap;
      justify-content: center;
      gap: 12px;
    }
    .share-hero__hint {
      margin: 16px 0 0;
      font-size: 13px;
      color: var(--text-tertiary);
    }
    .share-tracks-card {
      background: var(--bg-elevated);
      border: 1px solid var(--border);
      border-radius: var(--radius-lg);
      box-shadow: var(--shadow-sm);
      overflow: hidden;
    }
    .share-tracks-card--empty {
      padding: 24px;
      text-align: center;
      color: var(--text-secondary);
    }
    .share-tracks-card__header {
      display: flex;
      align-items: center;
      justify-content: space-between;
      padding: 18px 22px;
      border-bottom: 1px solid var(--border);
    }
    .share-tracks-card__header h2 {
      margin: 0;
      font-size: 17px;
      font-weight: 600;
    }
    .share-tracks-card__header span {
      font-size: 13px;
      color: var(--text-secondary);
    }
    .share-track-list {
      list-style: none;
      margin: 0;
      padding: 0;
    }
    .share-track {
      display: flex;
      align-items: center;
      gap: 14px;
      padding: 14px 22px;
      border-bottom: 1px solid var(--border);
    }
    .share-track:last-child { border-bottom: none; }
    .share-track__index {
      width: 28px;
      flex-shrink: 0;
      text-align: right;
      font-size: 13px;
      font-variant-numeric: tabular-nums;
      color: var(--text-tertiary);
    }
    .share-track__info { min-width: 0; flex: 1; }
    .share-track__title {
      font-size: 15px;
      font-weight: 500;
      color: var(--text);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    .share-track__meta {
      font-size: 12px;
      color: var(--text-secondary);
      margin-top: 2px;
    }
  </style>
</head>
<body>
  <header class="site-header">
    <div class="container site-header__inner">
      <a class="brand" href="/">
        <picture>
          <source srcset="/assets/app-icon-dark.png" media="(prefers-color-scheme: dark)">
          <img class="brand__icon" src="/assets/app-icon.png" alt="FFmini Music icon" width="32" height="32">
        </picture>
        <span>FFmini Music</span>
      </a>
      <nav class="nav" aria-label="Primary">
        <a href="${APP_STORE_URL}">App Store</a>
        <a href="/privacy">Privacy</a>
      </nav>
    </div>
  </header>

  <main class="share-page">
    <div class="container container--prose">
      <section class="share-hero">
        <div class="share-hero__badge">Shared Google Drive Music</div>
        <h1 class="share-hero__title">${safeTitle}</h1>
        <p class="share-hero__meta">${summaryText}</p>
        <div class="share-hero__actions">
          <a class="btn btn--primary" href="${escapeHtml(appDeepLink)}">Open in FFmini Music</a>
          <a class="btn btn--secondary" href="${APP_STORE_URL}">Download on the App Store</a>
        </div>
        <p class="share-hero__hint">Open in FFmini Music on iPhone to save these tracks to your Google Drive and start listening.</p>
      </section>
      ${trackListHtml}
    </div>
  </main>
</body>
</html>`;
}

function renderNotFoundSharePage() {
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Share Link Unavailable — FFmini Music</title>
  <meta name="robots" content="noindex, nofollow, noarchive">
  <meta name="theme-color" content="#f53f6b">
  <link rel="icon" type="image/png" href="/assets/app-icon.png">
  <link rel="stylesheet" href="/styles.css?v=2">
  <style>
    .share-missing { padding: 72px 0; text-align: center; }
    .share-missing__card {
      background: var(--bg-elevated);
      border: 1px solid var(--border);
      border-radius: var(--radius-lg);
      box-shadow: var(--shadow-md);
      padding: 40px 28px;
    }
    .share-missing__card h1 { margin: 0 0 10px; font-size: 26px; }
    .share-missing__card p { margin: 0 0 24px; color: var(--text-secondary); }
  </style>
</head>
<body>
  <header class="site-header">
    <div class="container site-header__inner">
      <a class="brand" href="/">
        <picture>
          <source srcset="/assets/app-icon-dark.png" media="(prefers-color-scheme: dark)">
          <img class="brand__icon" src="/assets/app-icon.png" alt="FFmini Music icon" width="32" height="32">
        </picture>
        <span>FFmini Music</span>
      </a>
    </div>
  </header>
  <main class="share-missing">
    <div class="container container--prose">
      <div class="share-missing__card">
        <h1>This share link is no longer available</h1>
        <p>The owner may have stopped sharing this music or the link may be invalid.</p>
        <a class="btn btn--primary" href="${APP_STORE_URL}">Get FFmini Music on the App Store</a>
      </div>
    </div>
  </main>
</body>
</html>`;
}

export async function handleRequest(request, env, fetchImpl = fetch) {
  const url = new URL(request.url);
  const path = url.pathname;
  const method = request.method.toUpperCase();

  // 1. Apple App Site Association for iOS Universal Links
  if (path === "/.well-known/apple-app-site-association" && (method === "GET" || method === "HEAD")) {
    return new Response(method === "HEAD" ? null : JSON.stringify(AASA_PAYLOAD), {
      status: 200,
      headers: {
        "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "public, max-age=3600"
      }
    });
  }

  // 2. Authenticated User A Share Management (strictly max 1 sharing group per Google user)
  if (path === "/api/share") {
    try {
      const db = requireDatabase(env);
      const token = extractBearerToken(request);
      const user = await verifyGoogleIdToken(token, env, fetchImpl);

      if (method === "GET") {
        const row = await db
          .prepare("SELECT owner_sub, hash_id, name, manifest_file_id, track_count, created_at, updated_at FROM shares WHERE owner_sub = ?")
          .bind(user.sub)
          .first();
        return jsonResponse({ share: row ? formatPublicShare(row) : null });
      }

      if (method === "PUT") {
        let body;
        try {
          body = await request.json();
        } catch {
          return jsonResponse({ error: "Invalid JSON body." }, 400);
        }

        const validated = validateSharePayload(body);
        if (validated.error) {
          return jsonResponse({ error: validated.error }, 400);
        }

        const now = new Date().toISOString();
        const existing = await db
          .prepare("SELECT owner_sub, hash_id, created_at FROM shares WHERE owner_sub = ?")
          .bind(user.sub)
          .first();

        if (existing) {
          await db
            .prepare("UPDATE shares SET name = ?, manifest_file_id = ?, track_count = ?, updated_at = ? WHERE owner_sub = ?")
            .bind(validated.name, validated.manifestFileId, validated.trackCount, now, user.sub)
            .run();

          return jsonResponse({
            share: formatPublicShare({
              hash_id: existing.hash_id,
              name: validated.name,
              manifest_file_id: validated.manifestFileId,
              track_count: validated.trackCount,
              created_at: existing.created_at,
              updated_at: now
            })
          });
        }

        const hashId = generateShareHashId();
        await db
          .prepare("INSERT INTO shares (owner_sub, hash_id, name, manifest_file_id, track_count, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)")
          .bind(user.sub, hashId, validated.name, validated.manifestFileId, validated.trackCount, now, now)
          .run();

        return jsonResponse(
          {
            share: formatPublicShare({
              hash_id: hashId,
              name: validated.name,
              manifest_file_id: validated.manifestFileId,
              track_count: validated.trackCount,
              created_at: now,
              updated_at: now
            })
          },
          201
        );
      }

      if (method === "DELETE") {
        await db
          .prepare("DELETE FROM shares WHERE owner_sub = ?")
          .bind(user.sub)
          .run();
        return jsonResponse({ deleted: true });
      }

      return jsonResponse({ error: "Method not allowed." }, 405, { Allow: "GET, PUT, DELETE" });
    } catch (err) {
      const status = typeof err?.status === "number" ? err.status : 401;
      return jsonResponse({ error: err?.message || "Unauthorized." }, status);
    }
  }

  // 3. Public Share Lookup API (for FFmini Music iOS app)
  const apiShareMatch = /^\/api\/shares\/([^/]+)\/?$/.exec(path);
  if (apiShareMatch) {
    if (method !== "GET") {
      return jsonResponse({ error: "Method not allowed." }, 405, { Allow: "GET" });
    }
    const hashId = decodeURIComponent(apiShareMatch[1]);
    if (!HASH_ID_PATTERN.test(hashId)) {
      return jsonResponse({ error: "Share not found." }, 404);
    }

    try {
      const db = requireDatabase(env);
      const row = await db
        .prepare("SELECT hash_id, name, manifest_file_id, track_count, created_at, updated_at FROM shares WHERE hash_id = ?")
        .bind(hashId)
        .first();
      if (!row) {
        return jsonResponse({ error: "Share not found." }, 404);
      }
      return jsonResponse({ share: formatPublicShare(row) });
    } catch (err) {
      const status = typeof err?.status === "number" ? err.status : 500;
      return jsonResponse({ error: err?.message || "Unable to load share." }, status);
    }
  }

  // 4. Public Share Landing Web Page (shows full tracklist + Open in App + App Store link)
  const webShareMatch = /^\/s\/([^/]+)\/?$/.exec(path);
  if (webShareMatch && (method === "GET" || method === "HEAD")) {
    const hashId = decodeURIComponent(webShareMatch[1]);
    if (!HASH_ID_PATTERN.test(hashId)) {
      return htmlResponse(renderNotFoundSharePage(), 404);
    }

    try {
      const db = requireDatabase(env);
      const row = await db
        .prepare("SELECT hash_id, name, manifest_file_id, track_count, created_at, updated_at FROM shares WHERE hash_id = ?")
        .bind(hashId)
        .first();
      if (!row) {
        return htmlResponse(renderNotFoundSharePage(), 404);
      }

      const share = formatPublicShare(row);
      const manifest = method === "HEAD"
        ? null
        : await fetchPublicDriveManifest(share.manifestFileId, fetchImpl);
      const html = renderSharePage({ hashId, share, manifest });
      return htmlResponse(method === "HEAD" ? "" : html, 200);
    } catch {
      return htmlResponse(renderNotFoundSharePage(), 503);
    }
  }

  // 5. Fallback to static site assets
  if (env?.ASSETS && typeof env.ASSETS.fetch === "function") {
    return env.ASSETS.fetch(request);
  }

  return new Response("Not Found", { status: 404 });
}

export default {
  async fetch(request, env) {
    return handleRequest(request, env);
  }
};
