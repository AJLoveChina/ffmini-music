import SwiftUI

struct GoogleSignInPromptView: View {
    @Environment(GoogleAuthService.self) private var googleAuth

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 16)

                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [.blue.opacity(0.2), .teal.opacity(0.2)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 88, height: 88)

                    Image(systemName: "externaldrive.fill.badge.icloud")
                        .font(.system(size: 38))
                        .foregroundStyle(.blue)
                }

                VStack(spacing: 8) {
                    Text("Connect Google Drive")
                        .font(.title2.bold())

                    Text("Pick specific audio files from Google Drive using Google Picker, play with automatic caching, and save tracks offline.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                privacyAssuranceCard

                if !googleAuth.isConfigured {
                    configurationWarningCard
                } else if googleAuth.isSignedIn && !googleAuth.hasDriveScope {
                    VStack(spacing: 12) {
                        Text("Signed in as \(googleAuth.userEmail ?? "Google User"), but per-file Google Drive access has not been granted yet.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)

                        Button {
                            Task { _ = await googleAuth.requestDriveScopeIfNeeded() }
                        } label: {
                            HStack(spacing: 10) {
                                if googleAuth.isBusy {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Image(systemName: "lock.open.fill")
                                }
                                Text("Grant Google Drive Access")
                                    .font(.body.weight(.semibold))
                            }
                            .frame(maxWidth: 320, minHeight: 28)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                        .controlSize(.large)
                        .disabled(googleAuth.isBusy)
                    }
                    .padding(.horizontal, 20)
                } else {
                    VStack(spacing: 12) {
                        Button {
                            Task { await googleAuth.signIn() }
                        } label: {
                            HStack(spacing: 10) {
                                if googleAuth.isBusy {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Image(systemName: "person.badge.key.fill")
                                }
                                Text("Sign in with Google")
                                    .font(.body.weight(.semibold))
                            }
                            .frame(maxWidth: 320, minHeight: 28)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                        .controlSize(.large)
                        .disabled(googleAuth.isBusy)

                        Text("Prefer not to sign in? You can also import audio files directly via the iOS Files app in the Library tab.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 20)
                }

                if let errorMessage = googleAuth.errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 20)
                }

                Spacer(minLength: 28)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private var privacyAssuranceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Privacy & Data Access", systemImage: "checkmark.shield.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 8) {
                privacyRow(
                    icon: "iphone.gen3",
                    text: "100% on-device OAuth 2.0 (PKCE) — no backend server ever sees your token or files."
                )
                privacyRow(
                    icon: "music.note",
                    text: "Minimal per-file access (drive.file): FFMini Music can only access audio files you explicitly select in Google Picker — it never asks for access to all of your Drive files."
                )
                privacyRow(
                    icon: "hand.raised.fill",
                    text: "You can remove albums or revoke Google access anytime in Settings."
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 20)
    }

    private func privacyRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .padding(.top, 2)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var configurationWarningCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Google OAuth Setup Required", systemImage: "wrench.and.screwdriver.fill")
                .font(.headline)
                .foregroundStyle(.orange)

            Text("This app uses pure client-side Google Sign-In on iOS (no backend server). Before signing in:")
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Create an iOS OAuth Client ID and API Key in Google Cloud Console, and enable Google Drive API + Google Picker API.")
                Text("2. Paste GOOGLE_CLIENT_ID, GOOGLE_REVERSED_CLIENT_ID, and GOOGLE_PICKER_API_KEY into FFMiniMusic/Config/Secrets.xcconfig.")
                Text("3. Rebuild and run the app.")
            }
            .font(.caption)
            .foregroundStyle(.primary)

            Text("See README.md for the full step-by-step setup guide. Local Files and Apple Music work immediately in the Library tab.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(.orange.opacity(0.4), lineWidth: 1)
        )
        .padding(.horizontal, 20)
    }
}
