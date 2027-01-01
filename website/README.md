# FFmini Music Website & Sharing Worker (`music.ffmini.com`)

Serves the static site (`public/`) plus the lightweight Cloudflare Worker (`src/worker.js`) powering single-group Google Drive music sharing:

- `GET /.well-known/apple-app-site-association` — Universal Links config for `/s/*`
- `GET /s/:hashId` — Static SPA share page (`public/share.html` + `public/share.js` via `public/_redirects`) showing the shared track list, **Open in FFmini Music** (`ffminimusic://share/:hashId`), and App Store download link
- `GET /api/shares/:hashId` — Public share metadata lookup from D1 returning `{ share: { hashId, shareUrl, name, manifestFileId, trackCount, createdAt, updatedAt } }`
- `GET /api/shares/:hashId/tracks` — Public track preview fetched server-side from the share's Google Drive manifest returning `{ name, tracks: [{ title, format, size }], totalBytes }` without exposing track Drive file IDs
- `GET | PUT | DELETE /api/share` — Authenticated with User A's Google ID token (`Authorization: Bearer <idToken>`), enforcing **at most 1 sharing group per Google user** via Cloudflare D1 (`owner_sub PRIMARY KEY`)

## One-Time Cloudflare Setup

1. **Create the D1 database** (once in your Cloudflare account):
   ```bash
   cd website
   npx wrangler d1 create ffmini-music-shares
   ```
2. **Apply the schema**:
   ```bash
   npx wrangler d1 execute ffmini-music-shares --remote --file=./schema.sql
   ```
3. **Create a gitignored `website/wrangler.local.jsonc`** (copy `wrangler.jsonc` and add the `d1_databases` block printed by step 1 — never commit this file):
   ```jsonc
   "d1_databases": [
     {
       "binding": "SHARES_DB",
       "database_name": "ffmini-music-shares",
       "database_id": "<DATABASE_ID_FROM_STEP_1>"
     }
   ]
   ```
4. **Set the `GOOGLE_CLIENT_ID` secret** (matches your iOS `GIDClientID` so the Worker verifies Google ID token `aud` claims):
   ```bash
   npx wrangler secret put GOOGLE_CLIENT_ID -c wrangler.local.jsonc
   ```
5. **Deploy**:
   ```bash
   npx wrangler deploy -c wrangler.local.jsonc
   ```

## Local Tests

```bash
cd website
npm test
```
