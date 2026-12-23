import SwiftUI

struct GoogleSignInPromptView: View {
    @Environment(GoogleAuthService.self) private var googleAuth

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 24)

                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [.blue.opacity(0.2), .teal.opacity(0.2)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 96, height: 96)

                    Image(systemName: "externaldrive.fill.badge.icloud")
                        .font(.system(size: 42))
                        .foregroundStyle(.blue)
                }

                VStack(spacing: 8) {
                    Text("Connect Google Drive")
                        .font(.title2.bold())

                    Text("Browse your Drive folders, search audio files, play with automatic caching, and download tracks for offline listening.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                if !googleAuth.isConfigured {
                    configurationWarningCard
                } else if googleAuth.isSignedIn && !googleAuth.hasDriveScope {
                    VStack(spacing: 12) {
                        Text("Signed in as \(googleAuth.userEmail ?? "Google User"), but Google Drive read permission has not been granted yet.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)

                        Button {
                            Task { await googleAuth.requestDriveScopeIfNeeded() }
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
                    .padding(.horizontal, 24)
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

                        Label("Direct on-device OAuth 2.0 (PKCE) — no backend server required", systemImage: "checkmark.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 24)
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

                Spacer(minLength: 40)
            }
        }
        .background(Color(.systemGroupedBackground))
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
                Text("1. Create an iOS OAuth Client ID in Google Cloud Console and enable the Google Drive API.")
                Text("2. Paste GOOGLE_CLIENT_ID and GOOGLE_REVERSED_CLIENT_ID into FFMiniMusic/Config/Secrets.xcconfig.")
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
