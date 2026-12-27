import AuthenticationServices
import SwiftUI
import UIKit

struct DriveFolderPickerSheet: View {
    let initialSearchQuery: String?
    let onTracksAdded: ((_ addedTrackIDs: [String], _ skippedDuplicateCount: Int) -> Void)?

    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(\.dismiss) private var dismiss

    @State private var phase: PickerPhase = .launching
    @State private var launchID = UUID()
    @State private var sessionController = GoogleDrivePickerSessionController()
    @State private var isSaving = false
    @State private var isSigningIn = false
    @State private var isLoadingSelection = false
    @State private var hasCopiedSearchQuery = false

    init(
        initialSearchQuery: String? = nil,
        onTracksAdded: ((_ addedTrackIDs: [String], _ skippedDuplicateCount: Int) -> Void)? = nil
    ) {
        self.initialSearchQuery = Self.normalizedSearchQuery(initialSearchQuery)
        self.onTracksAdded = onTracksAdded
    }

    static func normalizedSearchQuery(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private enum PickerPhase {
        case launching
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .launching:
                    VStack(spacing: 18) {
                        ProgressView()
                            .controlSize(.large)

                        VStack(spacing: 6) {
                            Text(launchingTitleText)
                                .font(.headline)
                            Text(launchingSubtitleText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        }

                        if let query = initialSearchQuery,
                           hasCopiedSearchQuery,
                           !isSaving && !isLoadingSelection {
                            Label("Copied \"\(query)\"", systemImage: "doc.on.clipboard.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .padding(.horizontal, 24)
                        }

                        if !isSaving && !isSigningIn && !isLoadingSelection {
                            Button("Open Google Drive") {
                                launchID = UUID()
                            }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                    .task(id: launchID) {
                        await launchMobileOAuthPicker()
                    }

                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't Open Google Drive", systemImage: "exclamationmark.icloud")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") {
                            phase = .launching
                            launchID = UUID()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle(initialSearchQuery == nil ? "Add from Google Drive" : "Search Google Drive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        sessionController.cancel()
                        dismiss()
                    }
                    .disabled(isSaving)
                }
            }
        }
        .onDisappear {
            sessionController.cancel()
        }
    }

    private var launchingTitleText: String {
        if isSaving {
            return "Adding songs…"
        }
        if isSigningIn {
            return "Signing in to Google…"
        }
        if isLoadingSelection {
            return "Loading selected songs…"
        }
        return "Opening Google Drive…"
    }

    private var launchingSubtitleText: String {
        if isSigningIn {
            return "Continue with Google to access your music."
        }
        if isLoadingSelection {
            return "Getting song details from Google Drive…"
        }
        if isSaving {
            return "Adding selected songs to your Library…"
        }
        if let query = initialSearchQuery {
            return "Paste \"\(query)\" into Google Drive's search bar to find matching songs."
        }
        return "Choose the songs you want to add from Google Drive."
    }

    // MARK: - Actions

    private func launchMobileOAuthPicker() async {
        isLoadingSelection = false
        isSigningIn = false
        if let query = initialSearchQuery {
            UIPasteboard.general.string = query
            hasCopiedSearchQuery = true
        }
        do {
            guard googleAuth.isConfigured else {
                phase = .failed("Google Drive is unavailable in this build.")
                return
            }

            // Brief pause so SwiftUI finishes presenting the sheet (and shows the copied-keyword hint
            // when launched from search) before attaching auth/picker UI.
            let preLaunchDelayMs = initialSearchQuery == nil ? 250 : 600
            try? await Task.sleep(for: .milliseconds(preLaunchDelayMs))
            guard !Task.isCancelled else { return }

            if !googleAuth.isSignedIn {
                isSigningIn = true
                await googleAuth.signIn()
                isSigningIn = false
                guard !Task.isCancelled else { return }
                if !googleAuth.isSignedIn {
                    if let error = googleAuth.errorMessage {
                        phase = .failed(error)
                    } else {
                        dismiss()
                    }
                    return
                }
            }

            if !googleAuth.hasDriveScope {
                isSigningIn = true
                let granted = await googleAuth.requestDriveScopeIfNeeded()
                isSigningIn = false
                guard !Task.isCancelled else { return }
                if !granted {
                    if let error = googleAuth.errorMessage {
                        phase = .failed(error)
                    } else {
                        dismiss()
                    }
                    return
                }
            }

            let clientID = googleAuth.config.googleClientID
            let callbackScheme = googleAuth.config.expectedReversedClientID
            let redirectURI = GoogleDriveService.mobileOAuthPickerRedirectURI(forReversedClientID: callbackScheme)
            let state = UUID().uuidString
            let pkce = GoogleDriveService.generatePKCEPair()

            guard let pickerURL = GoogleDriveService.buildMobileOAuthPickerURL(
                clientID: clientID,
                reversedClientID: callbackScheme,
                state: state,
                codeChallenge: pkce.challenge,
                loginHint: googleAuth.userEmail
            ) else {
                phase = .failed("Google Drive is unavailable in this build.")
                return
            }

            let callbackURL = try await sessionController.start(
                url: pickerURL,
                callbackScheme: callbackScheme
            )

            switch GoogleDriveService.parseMobileOAuthPickerCallbackURL(callbackURL, expectedState: state) {
            case .picked(let code, let fileIDs):
                isLoadingSelection = true
                let pickerAccessToken = try await driveService.exchangePickerAuthorizationCode(
                    code: code,
                    clientID: clientID,
                    redirectURI: redirectURI,
                    codeVerifier: pkce.verifier
                )

                guard !fileIDs.isEmpty else {
                    isLoadingSelection = false
                    phase = .failed("No files were selected in Google Drive. Tap Try Again to choose audio files.")
                    return
                }

                let parsed = try await driveService.resolvePickedFileIDs(
                    fileIDs,
                    accessToken: pickerAccessToken
                )
                isLoadingSelection = false
                await savePickedTracks(parsed)

            case .cancelled:
                dismiss()

            case .error(let message):
                phase = .failed(message)
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            dismiss()
        } catch is CancellationError {
            return
        } catch {
            isLoadingSelection = false
            isSigningIn = false
            phase = .failed(error.localizedDescription)
        }
    }

    private func savePickedTracks(_ parsed: GoogleDriveService.PickedDocumentsResult) async {
        guard !parsed.audioItems.isEmpty else {
            phase = .failed("No supported audio files were selected. Tap Try Again to choose MP3, M4A, AAC, FLAC, WAV, or AIFF files.")
            return
        }

        isSaving = true
        defer { isSaving = false }

        let existing = driveService.driveAlbums.first
        let result = await driveService.addPickedFilesWithSummary(
            parsed.audioItems,
            albumName: existing?.name ?? "Google Drive Music",
            existingAlbumID: existing?.id
        )
        onTracksAdded?(result.addedTrackIDs, result.skippedDuplicateCount)
        dismiss()
    }
}

// MARK: - ASWebAuthenticationSession Presenter

@MainActor
private final class GoogleDrivePickerSessionController: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?
    private var pendingFinish: ((Result<URL, Error>) -> Void)?

    func start(url: URL, callbackScheme: String) async throws -> URL {
        cancel()

        return try await withCheckedThrowingContinuation { continuation in
            var hasResumed = false
            let finish: (Result<URL, Error>) -> Void = { [weak self] result in
                guard !hasResumed else { return }
                hasResumed = true
                self?.pendingFinish = nil
                self?.activeSession = nil
                continuation.resume(with: result)
            }
            self.pendingFinish = finish

            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { callbackURL, error in
                Task { @MainActor in
                    if let callbackURL {
                        finish(.success(callbackURL))
                    } else if let error {
                        finish(.failure(error))
                    } else {
                        finish(.failure(ASWebAuthenticationSessionError(.canceledLogin)))
                    }
                }
            }

            session.prefersEphemeralWebBrowserSession = false
            session.presentationContextProvider = self
            self.activeSession = session

            if !session.start() {
                finish(.failure(GoogleDriveService.DriveError.invalidRequestURL))
            }
        }
    }

    func cancel() {
        activeSession?.cancel()
        pendingFinish?(.failure(ASWebAuthenticationSessionError(.canceledLogin)))
        pendingFinish = nil
        activeSession = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScenes = scenes.filter { $0.activationState == .foregroundActive }
        let candidateScenes = activeScenes.isEmpty ? scenes : activeScenes

        if let keyWindow = candidateScenes
            .flatMap(\.windows)
            .first(where: { $0.isKeyWindow && !$0.isHidden }) {
            return keyWindow
        }
        if let firstWindow = candidateScenes
            .flatMap(\.windows)
            .first(where: { !$0.isHidden }) {
            return firstWindow
        }
        if let scene = candidateScenes.first {
            return ASPresentationAnchor(windowScene: scene)
        }
        return ASPresentationAnchor()
    }
}
