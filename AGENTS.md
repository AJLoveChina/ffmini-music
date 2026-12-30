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

## Xcode Cloud / App Store Build Workflow

When the user asks to **submit to Xcode build**, **run an Xcode build**, **trigger a cloud build / Xcode Cloud build**, **App Store build**, **TestFlight build**, or **release build**:

1. **Verify security rules first.**
   - Check `git status` and `git diff` to ensure no secrets, credentials, `Secrets.xcconfig`, or private identifiers are staged.

2. **Commit and push `main` (if there are uncommitted or unpushed changes).**
   - Stage and commit the relevant changes to `main`, then run `git push origin main`.
   - Do **not** manually bump `CURRENT_PROJECT_VERSION` in `FFMiniMusic.xcodeproj/project.pbxproj` unless the user explicitly asks (Xcode Cloud manages build numbers).

3. **Create and push the next `ios-v*` Git tag to trigger Xcode Cloud.**
   - Pushing to `main` alone does **not** start Xcode Cloud; **pushing a new `ios-v*` tag is required** to trigger the Xcode Cloud workflow (`Build - iOS` and `Archive - iOS`).
   - Run `git fetch --tags` and inspect the highest existing tag with `git tag -l 'ios-v*' --sort=-v:refname | head -n 1` (format: `ios-v1.0.<N>`, e.g., `ios-v1.0.23`).
   - Increment the patch number by 1 (e.g., `ios-v1.0.23` -> `ios-v1.0.24`), unless the user specifies a different tag name.
   - Create a lightweight tag on the target commit (`git tag ios-v<major>.<minor>.<patch>`) and push it (`git push origin ios-v<major>.<minor>.<patch>`).

4. **Confirm submission.**
   - Report the pushed commit SHA and tag name, and check GitHub commit check-runs (`gh api repos/AJLoveChina/ffmini-music/commits/<sha>/check-runs`) to verify Xcode Cloud status when available.
   - Do **not** create a new `ios-v*` tag for unrelated/docs-only commits unless the user explicitly asks for an Xcode/Cloud/App Store build.

