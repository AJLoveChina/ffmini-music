# Repository Rules for Coding Agents

This repository is **public on GitHub** (`AJLoveChina/ffmini-music`), and everything in `website/public/` is publicly served at `https://music.ffmini.com/`.

## Security & Public Repository Rules (Strict)

1. **Never put secrets, credentials, or private identifiers in `website/` (or anywhere tracked by Git).**
   - Never hardcode or commit API keys, OAuth client secrets, Google Picker API keys, Cloudflare API tokens, Cloudflare `account_id` values, passwords, private certificates, or `.env` files.
   - Never copy files from `secrets/` or `FFMiniMusic/Config/Secrets.xcconfig` into `website/` or any tracked path.
   - Keep `website/wrangler.jsonc` limited to public configuration only (worker name, public static asset directory, and public custom domain/routes). Do **not** add `account_id`, secrets, or private tokens to `wrangler.jsonc`.
   - Keep `website/node_modules/` and `website/.wrangler/` excluded via `.gitignore`.

2. **Keep personal & internal environment details out of tracked files.**
   - Do not commit personal emails (use only intentional public contact addresses), local machine paths, or internal/corporate package registry URLs.
   - When installing or updating npm packages in `website/`, always use the public npm registry (`--registry=https://registry.npmjs.org`) so `website/package-lock.json` never records private/corporate registry URLs or auth tokens.

3. **Verify before committing or deploying.**
   - Before staging or committing changes to `website/` (or the repo), review `git status` and `git diff` to confirm no secrets, tokens, `account_id` fields, or private registry URLs are included.
   - Treat every file in `website/public/` as immediately world-readable on the public internet.
