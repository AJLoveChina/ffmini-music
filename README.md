# FFMini Music (Native iOS)

A 100% native SwiftUI iOS music player (iOS 17+) that plays music from your local phone storage, Apple Music library, and Google Drive — with **no backend server required**.

## Features

- **Local Phone Music**
  - Import audio files (**MP3, M4A, AAC, FLAC, WAV, AIFF, ALAC**) via the iOS Files app (`fileImporter`).
  - Pick or scan non-DRM synced songs from your device's **Apple Music / Media Library** (`MPMediaPickerController` & `MPMediaQuery`).
  - Automatic metadata & embedded album artwork extraction (`AVAsset`).
- **Google Drive Music (Client-Side OAuth, No Backend)**
  - Pure on-device Google Sign-In using `GoogleSignIn-iOS` (OAuth 2.0 + PKCE).
  - Official Google Drive REST SDK (`GoogleAPIClientForREST_Drive`) with `drive.readonly` scope.
  - Browse nested Google Drive folders and search audio files across your Drive.
  - **Cache-on-play** (streams directly to disk with progress indicator so large FLAC/WAV files don't exhaust RAM) + **Save for Offline** playback.
- **Native iOS Playback**
  - Background audio (`AVAudioSession` `.playback` category + `UIBackgroundModes: audio`).
  - Lock Screen & Control Center metadata, artwork, and scrubbing (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`).
  - Automatic pause on headphone disconnect and graceful phone call interruption handling.
  - Mini player bar, full-screen Now Playing sheet, Up Next queue, Shuffle & Repeat, and AirPlay route picker.

---

## Google Drive OAuth Setup (No Backend Required)

Google Sign-In for iOS uses an **iOS OAuth 2.0 Client ID** with PKCE and a custom URL scheme redirect. You do **not** need a backend server or client secret.

1. Open [Google Cloud Console](https://console.cloud.google.com/) and create or select a project.
2. Enable the **Google Drive API**:
   - Go to **APIs & Services → Library** → search **Google Drive API** → click **Enable**.
3. Configure the **OAuth consent screen**:
   - Go to **APIs & Services → OAuth consent screen** (or **Google Auth Platform → Branding / Audience**).
   - Choose **External** (or Internal for Google Workspace).
   - Add the scope `https://www.googleapis.com/auth/drive.readonly`.
   - Under **Test users**, add the Google account(s) you'll sign in with during development.
4. Create an **iOS OAuth Client ID**:
   - Go to **APIs & Services → Credentials → Create Credentials → OAuth client ID**.
   - Set **Application type** to **iOS**.
   - Set **Bundle ID** to `com.ffmini.music` (or your custom Bundle ID in Xcode).
   - Copy the generated **Client ID** (looks like `1234567890-abcdefg.apps.googleusercontent.com`) and **iOS URL scheme / Reversed Client ID** (looks like `com.googleusercontent.apps.1234567890-abcdefg`).
5. Paste both values into `FFMiniMusic/Config/Secrets.xcconfig`:
   ```xcconfig
   GOOGLE_CLIENT_ID = 1234567890-abcdefg.apps.googleusercontent.com
   GOOGLE_REVERSED_CLIENT_ID = com.googleusercontent.apps.1234567890-abcdefg
   ```
   `Info.plist` automatically reads `$(GOOGLE_CLIENT_ID)` for `GIDClientID` and `$(GOOGLE_REVERSED_CLIENT_ID)` for `CFBundleURLSchemes`.

> **Note:** Until you add your Google Client ID, Local Files and Apple Music work immediately, and the Google Drive tab displays a setup reminder instead of crashing.

---

## Building & Running in Xcode

1. Create your local config file from the template:
   ```bash
   cp FFMiniMusic/Config/Secrets.xcconfig.template FFMiniMusic/Config/Secrets.xcconfig
   ```
   *(Optional: paste your Google iOS OAuth Client ID into `Secrets.xcconfig`; local playback works immediately even with placeholders.)*
2. Open `FFMiniMusic.xcodeproj` in Xcode.
3. Wait for Swift Package Manager to resolve `GoogleSignIn-iOS` and `google-api-objectivec-client-for-rest`.
4. Select your **Development Team** under **Signing & Capabilities** (if running on a physical iPhone).
5. Press **⌘R** to build and run on an iOS 17+ simulator or device.

### Notes on Apple Music Library
- iOS allows third-party `AVPlayer` playback for local/synced non-DRM songs (`MPMediaItem.assetURL != nil && !hasProtectedAsset`). DRM-protected Apple Music streaming items are skipped automatically with a notice.

---

## Submitting to Xcode Cloud

This project is preconfigured for Xcode Cloud with:
- Shared scheme: `FFMiniMusic.xcodeproj/xcshareddata/xcschemes/FFMiniMusic.xcscheme`
- Locked SwiftPM graph: `Package.resolved`
- Post-clone script: `ci_scripts/ci_post_clone.sh` (generates `FFMiniMusic/Config/Secrets.xcconfig` from Xcode Cloud environment variables)
- Export compliance flag: `ITSAppUsesNonExemptEncryption = false` in `Info.plist`

### Steps to connect & start a build
1. **Push this project to a hosted Git repo** (GitHub, GitLab, or Bitbucket).
2. Open `FFMiniMusic.xcodeproj` in Xcode → select the **FFMiniMusic** target → **Signing & Capabilities** → choose your **Apple Developer Team** (and update the Bundle Identifier if `com.ffmini.music` is already claimed in App Store Connect — if you change it, update the Bundle ID in your Google Cloud iOS OAuth client as well).
3. In Xcode, open **Integrate → Create Workflow…** (or **Product → Xcode Cloud → Create Workflow…**), select `FFMiniMusic`, and grant App Store Connect access to your Git repository.
4. In the workflow's **Start Conditions**:
   - Remove **Branch Changes**.
   - Add **Tag Changes** → **Custom Tags** → **Tags Beginning With** → `ios-`.
   - Keep **Manual Start - Branch** (`main`) for on-demand builds.
5. In the workflow's **Environment → Environment Variables**, add:
   - `GOOGLE_CLIENT_ID` = `<YOUR_IOS_CLIENT_ID>.apps.googleusercontent.com` *(optional: mark as Secret)*
   - *(Optional)* `GOOGLE_REVERSED_CLIENT_ID` = `com.googleusercontent.apps.<YOUR_IOS_CLIENT_ID>` *(auto-derived by `ci_post_clone.sh` if omitted)*
6. Save the workflow. To trigger a release build anytime, push a tag starting with `ios-`:
   ```bash
   git tag ios-1.0.0 && git push origin ios-1.0.0
   ```

