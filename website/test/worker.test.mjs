import assert from "node:assert/strict";
import { before, beforeEach, describe, it } from "node:test";
import {
  clearJWKSCacheForTesting,
  handleRequest
} from "../src/worker.js";

const TEST_CLIENT_ID = "1234567890-testclient.apps.googleusercontent.com";

class InMemoryD1 {
  constructor() {
    this.rowsByOwner = new Map();
  }

  prepare(sql) {
    const db = this;
    return {
      bind(...params) {
        return {
          async first() {
            if (sql.includes("WHERE owner_sub = ?")) {
              return db.rowsByOwner.get(params[0]) ?? null;
            }
            if (sql.includes("WHERE hash_id = ?")) {
              for (const row of db.rowsByOwner.values()) {
                if (row.hash_id === params[0]) return row;
              }
              return null;
            }
            return null;
          },
          async run() {
            if (sql.startsWith("INSERT INTO shares")) {
              const [owner_sub, hash_id, name, manifest_file_id, track_count, created_at, updated_at] = params;
              if (db.rowsByOwner.has(owner_sub)) {
                throw new Error("UNIQUE constraint failed: shares.owner_sub");
              }
              db.rowsByOwner.set(owner_sub, {
                owner_sub,
                hash_id,
                name,
                manifest_file_id,
                track_count,
                created_at,
                updated_at
              });
              return { success: true };
            }
            if (sql.startsWith("UPDATE shares")) {
              const [name, manifest_file_id, track_count, updated_at, owner_sub] = params;
              const existing = db.rowsByOwner.get(owner_sub);
              if (existing) {
                db.rowsByOwner.set(owner_sub, {
                  ...existing,
                  name,
                  manifest_file_id,
                  track_count,
                  updated_at
                });
              }
              return { success: true };
            }
            if (sql.startsWith("DELETE FROM shares")) {
              db.rowsByOwner.delete(params[0]);
              return { success: true };
            }
            return { success: true };
          }
        };
      }
    };
  }
}

function base64Url(input) {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : new Uint8Array(input);
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

describe("FFmini Music Sharing Worker", () => {
  let keyPair;
  let publicJwk;
  let db;
  let env;
  let assetsFetchCalls;

  async function signTestIdToken(overrides = {}) {
    const header = { alg: "RS256", kid: "test-key-1", typ: "JWT" };
    const now = Math.floor(Date.now() / 1000);
    const payload = {
      iss: "https://accounts.google.com",
      aud: TEST_CLIENT_ID,
      sub: "google-user-123",
      email: "user@example.com",
      exp: now + 3600,
      ...overrides
    };
    const signingInput = `${base64Url(JSON.stringify(header))}.${base64Url(JSON.stringify(payload))}`;
    const signature = await crypto.subtle.sign(
      "RSASSA-PKCS1-v1_5",
      keyPair.privateKey,
      new TextEncoder().encode(signingInput)
    );
    return `${signingInput}.${base64Url(signature)}`;
  }

  function makeMockFetch(manifestByFileId = {}, onDriveFetch = null) {
    return async (url) => {
      if (url === "https://www.googleapis.com/oauth2/v3/certs") {
        return new Response(JSON.stringify({ keys: [publicJwk] }), {
          status: 200,
          headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=3600" }
        });
      }
      if (String(url).startsWith("https://drive.usercontent.google.com/download")) {
        if (onDriveFetch) onDriveFetch(url);
        const parsed = new URL(url);
        const id = parsed.searchParams.get("id");
        if (id && Object.prototype.hasOwnProperty.call(manifestByFileId, id)) {
          return new Response(JSON.stringify(manifestByFileId[id]), {
            status: 200,
            headers: { "Content-Type": "application/json" }
          });
        }
        return new Response("<html>Not found</html>", {
          status: 404,
          headers: { "Content-Type": "text/html" }
        });
      }
      throw new Error(`Unexpected fetch URL: ${url}`);
    };
  }

  before(async () => {
    keyPair = await crypto.subtle.generateKey(
      {
        name: "RSASSA-PKCS1-v1_5",
        modulusLength: 2048,
        publicExponent: new Uint8Array([1, 0, 1]),
        hash: "SHA-256"
      },
      true,
      ["sign", "verify"]
    );
    publicJwk = {
      ...(await crypto.subtle.exportKey("jwk", keyPair.publicKey)),
      kid: "test-key-1",
      alg: "RS256",
      use: "sig"
    };
  });

  beforeEach(() => {
    clearJWKSCacheForTesting();
    db = new InMemoryD1();
    assetsFetchCalls = [];
    env = {
      SHARES_DB: db,
      GOOGLE_CLIENT_ID: TEST_CLIENT_ID,
      ASSETS: {
        async fetch(request) {
          assetsFetchCalls.push(new URL(request.url).pathname);
          return new Response("static asset", { status: 200 });
        }
      }
    };
  });

  it("serves apple-app-site-association for Universal Links", async () => {
    const req = new Request("https://music.ffmini.com/.well-known/apple-app-site-association");
    const res = await handleRequest(req, env, makeMockFetch());
    assert.equal(res.status, 200);
    assert.match(res.headers.get("content-type"), /application\/json/);
    const json = await res.json();
    assert.deepEqual(json.applinks.details[0].appIDs, ["X3ZY6UN6U6.com.ffmini.music"]);
    assert.equal(json.applinks.details[0].components[0]["/"], "/s/*");
  });

  it("rejects unauthenticated or invalid-audience requests to /api/share", async () => {
    const noAuthRes = await handleRequest(
      new Request("https://music.ffmini.com/api/share"),
      env,
      makeMockFetch()
    );
    assert.equal(noAuthRes.status, 401);

    const wrongAudToken = await signTestIdToken({ aud: "other-app.apps.googleusercontent.com" });
    const wrongAudRes = await handleRequest(
      new Request("https://music.ffmini.com/api/share", {
        headers: { Authorization: `Bearer ${wrongAudToken}` }
      }),
      env,
      makeMockFetch()
    );
    assert.equal(wrongAudRes.status, 401);
  });

  it("enforces at most 1 sharing group per user, preserves hashId on updates, and keeps /api/shares/:hashId D1-only", async () => {
    const token = await signTestIdToken({ sub: "user-alpha" });
    let driveFetchCount = 0;
    const mockFetch = makeMockFetch({}, () => {
      driveFetchCount += 1;
    });

    // Initially empty
    const emptyRes = await handleRequest(
      new Request("https://music.ffmini.com/api/share", {
        headers: { Authorization: `Bearer ${token}` }
      }),
      env,
      mockFetch
    );
    assert.equal(emptyRes.status, 200);
    assert.equal((await emptyRes.json()).share, null);

    // Create first share
    const createRes = await handleRequest(
      new Request("https://music.ffmini.com/api/share", {
        method: "PUT",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({
          name: "Road Trip",
          manifestFileId: "1AbCdEfGhIjKlMnOpQrStUvWxYz",
          trackCount: 3
        })
      }),
      env,
      mockFetch
    );
    assert.equal(createRes.status, 201);
    const created = (await createRes.json()).share;
    assert.equal(created.name, "Road Trip");
    assert.equal(created.trackCount, 3);
    assert.ok(created.hashId.length >= 20);
    assert.equal(created.shareUrl, `https://music.ffmini.com/s/${created.hashId}`);

    // Update same user's share -> keeps same hashId, still only 1 row in D1
    const updateRes = await handleRequest(
      new Request("https://music.ffmini.com/api/share", {
        method: "PUT",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({
          name: "Evening Chill",
          manifestFileId: "1AbCdEfGhIjKlMnOpQrStUvWxYz",
          trackCount: 5
        })
      }),
      env,
      mockFetch
    );
    assert.equal(updateRes.status, 200);
    const updated = (await updateRes.json()).share;
    assert.equal(updated.hashId, created.hashId);
    assert.equal(updated.name, "Evening Chill");
    assert.equal(updated.trackCount, 5);
    assert.equal(db.rowsByOwner.size, 1);

    // Public metadata lookup API works without touching Google Drive
    const publicApiRes = await handleRequest(
      new Request(`https://music.ffmini.com/api/shares/${created.hashId}`),
      env,
      mockFetch
    );
    assert.equal(publicApiRes.status, 200);
    assert.equal(driveFetchCount, 0);
    const publicShare = (await publicApiRes.json()).share;
    assert.equal(publicShare.manifestFileId, "1AbCdEfGhIjKlMnOpQrStUvWxYz");
    assert.equal(publicShare.owner_sub, undefined);

    // Delete share -> public lookup returns 404
    const deleteRes = await handleRequest(
      new Request("https://music.ffmini.com/api/share", {
        method: "DELETE",
        headers: { Authorization: `Bearer ${token}` }
      }),
      env,
      mockFetch
    );
    assert.equal(deleteRes.status, 200);
    assert.equal(db.rowsByOwner.size, 0);

    const afterDeleteRes = await handleRequest(
      new Request(`https://music.ffmini.com/api/shares/${created.hashId}`),
      env,
      mockFetch
    );
    assert.equal(afterDeleteRes.status, 404);
  });

  it("serves sanitized track previews from GET /api/shares/:hashId/tracks without exposing Drive file IDs", async () => {
    const token = await signTestIdToken({ sub: "user-beta" });
    const manifestFileId = "9ZxCvBnMaSdFgHjKlQwErTyUiOp";
    const mockFetch = makeMockFetch({
      [manifestFileId]: {
        version: 1,
        name: "My <Script> Mix",
        tracks: [
          {
            id: "SECRET_DRIVE_TRACK_ID_1",
            name: "01 Dawn.flac",
            title: "Dawn <Live>",
            mimeType: "audio/flac",
            size: 24500000,
            fileExtension: "flac"
          },
          {
            id: "SECRET_DRIVE_TRACK_ID_2",
            name: "02 Night.mp3",
            title: "Night Drive",
            mimeType: "audio/mpeg",
            size: 5100000,
            fileExtension: "mp3"
          }
        ]
      }
    });

    const createRes = await handleRequest(
      new Request("https://music.ffmini.com/api/share", {
        method: "PUT",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({
          name: "My <Script> Mix",
          manifestFileId,
          trackCount: 2
        })
      }),
      env,
      mockFetch
    );
    const { share } = await createRes.json();

    const tracksRes = await handleRequest(
      new Request(`https://music.ffmini.com/api/shares/${share.hashId}/tracks`),
      env,
      mockFetch
    );
    assert.equal(tracksRes.status, 200);
    assert.match(tracksRes.headers.get("content-type"), /application\/json/);
    assert.match(tracksRes.headers.get("x-robots-tag"), /noindex/);

    const rawText = await tracksRes.text();
    assert.ok(!rawText.includes("SECRET_DRIVE_TRACK_ID_1"), "Raw Drive track file IDs must not appear in response");
    assert.ok(!rawText.includes(manifestFileId), "Raw Drive manifest file ID must not appear in response");

    const payload = JSON.parse(rawText);
    assert.equal(payload.name, "My <Script> Mix");
    assert.equal(payload.totalBytes, 29600000);
    assert.deepEqual(payload.tracks, [
      { title: "Dawn <Live>", format: "FLAC", size: 24500000 },
      { title: "Night Drive", format: "MP3", size: 5100000 }
    ]);

    // Method not allowed on /tracks
    const postRes = await handleRequest(
      new Request(`https://music.ffmini.com/api/shares/${share.hashId}/tracks`, { method: "POST" }),
      env,
      mockFetch
    );
    assert.equal(postRes.status, 405);

    // Unknown share returns 404
    const missingRes = await handleRequest(
      new Request("https://music.ffmini.com/api/shares/nonexistent12345/tracks"),
      env,
      mockFetch
    );
    assert.equal(missingRes.status, 404);

    // Drive failure returns 502
    const brokenDriveRes = await handleRequest(
      new Request(`https://music.ffmini.com/api/shares/${share.hashId}/tracks`),
      env,
      makeMockFetch({})
    );
    assert.equal(brokenDriveRes.status, 502);
  });

  it("delegates /s/:hashId requests to static ASSETS instead of rendering HTML in the Worker", async () => {
    const res = await handleRequest(
      new Request("https://music.ffmini.com/s/abcdefgh12345678"),
      env,
      makeMockFetch()
    );
    assert.equal(res.status, 200);
    assert.equal(await res.text(), "static asset");
    assert.deepEqual(assetsFetchCalls, ["/s/abcdefgh12345678"]);
  });
});
