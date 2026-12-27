import SwiftUI

struct GoogleSignInPromptView: View {
    @Environment(GoogleAuthService.self) private var googleAuth

    var body: some View {
        VStack(spacing: 22) {
            Spacer()

            Image(systemName: "externaldrive.fill.badge.icloud")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            VStack(spacing: 8) {
                Text("Google Drive")
                    .font(.title2.bold())

                Text("Stream your music from Google Drive and save favorite songs for offline listening.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            if !googleAuth.isConfigured {
                Text("Google Drive is unavailable in this build.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            } else if googleAuth.isSignedIn && !googleAuth.hasDriveScope {
                Button {
                    Task { _ = await googleAuth.requestDriveScopeIfNeeded() }
                } label: {
                    HStack(spacing: 10) {
                        if googleAuth.isBusy {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: "externaldrive.fill.badge.icloud")
                        }
                        Text("Connect Google Drive")
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: 280, minHeight: 28)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
                .disabled(googleAuth.isBusy)
            } else {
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
                    .frame(maxWidth: 280, minHeight: 28)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
                .disabled(googleAuth.isBusy)
            }

            if let errorMessage = googleAuth.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}
