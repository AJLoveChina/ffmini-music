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

function formatPublicTrackPreview(manifest, fallbackName) {
  const name = (typeof manifest?.name === "string" && manifest.name.trim())
    ? manifest.name.trim()
    : fallbackName;
  const rawTracks = Array.isArray(manifest?.tracks) ? manifest.tracks : [];
  let totalBytes = 0;

  const tracks = rawTracks.map((track, idx) => {
    const title = (typeof track?.title === "string" && track.title.trim())
      ? track.title.trim()
      : (typeof track?.name === "string" && track.name.trim() ? track.name.trim() : `Track ${idx + 1}`);
    const parsedSize = Number(track?.size);
    const size = Number.isFinite(parsedSize) && parsedSize > 0 ? parsedSize : 0;
    totalBytes += size;
    return {
      title,
      format: inferFormatLabel(track),
      size
    };
  });

  return { name, tracks, totalBytes };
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

  // 3. Public Share Track Preview API (fetches Drive manifest server-side without exposing track file IDs)
  const apiShareTracksMatch = /^\/api\/shares\/([^/]+)\/tracks\/?$/.exec(path);
  if (apiShareTracksMatch) {
    if (method !== "GET") {
      return jsonResponse({ error: "Method not allowed." }, 405, { Allow: "GET" });
    }
    const hashId = decodeURIComponent(apiShareTracksMatch[1]);
    if (!HASH_ID_PATTERN.test(hashId)) {
      return jsonResponse({ error: "Share not found." }, 404);
    }

    try {
      const db = requireDatabase(env);
      const row = await db
        .prepare("SELECT name, manifest_file_id FROM shares WHERE hash_id = ?")
        .bind(hashId)
        .first();
      if (!row) {
        return jsonResponse({ error: "Share not found." }, 404);
      }

      const manifest = await fetchPublicDriveManifest(row.manifest_file_id, fetchImpl);
      if (!manifest) {
        return jsonResponse({ error: "Unable to load shared track list." }, 502);
      }

      return jsonResponse(formatPublicTrackPreview(manifest, row.name));
    } catch (err) {
      const status = typeof err?.status === "number" ? err.status : 500;
      return jsonResponse({ error: err?.message || "Unable to load shared track list." }, status);
    }
  }

  // 4. Public Share Metadata Lookup API (D1 only — used by iOS app and web share page)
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
