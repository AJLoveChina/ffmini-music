import AuthenticationServices
import SwiftUI
import UIKit

struct DriveFolderPickerSheet: View {
    /// When set, picked audio files are added directly to this existing Drive album.
    var targetAlbumID: String? = nil

    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(\.dismiss) private var dismiss

    @State private var phase: PickerPhase = .launching
    @State private var launchID = UUID()
    @State private var sessionController = GoogleDrivePickerSessionController()
    @State private var pickedAudioItems: [DriveItem] = []
    @State private var skippedNonAudioCount = 0
    @State private var destinationMode: DestinationMode = .newAlbum
    @State private var newAlbumName = ""
    @State private var selectedExistingAlbumID: String?
    @State private var isSaving = false
    @State private var isLoadingSelection = false
    @State private var alertMessage: String?

    private enum PickerPhase {
        case launching
        case confirmAlbum
        case failed(String)
    }

    private enum DestinationMode: String, CaseIterable, Identifiable {
        case newAlbum = "New Album"
        case existingAlbum = "Existing Album"

        var id: String { rawValue }
    }

    private var targetAlbum: DriveAlbum? {
        guard let targetAlbumID else { return nil }
        return driveService.driveAlbums.first { $0.id == targetAlbumID }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !googleAuth.isSignedIn || !googleAuth.hasDriveScope {
                    GoogleSignInPromptView()
                        .navigationTitle("Google Drive")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { dismiss() }
                            }
                        }
                } else {
                    pickerFlowContent
                }
            }
        }
        .onDisappear {
            sessionController.cancel()
        }
        .alert("Google Drive Picker", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    @ViewBuilder
    private var pickerFlowContent: some View {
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

                    if !isSaving && !isLoadingSelection {
                        Button("Open Google Picker") {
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

            case .confirmAlbum:
                albumConfirmationView

            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Open Google Picker", systemImage: "exclamationmark.icloud")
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
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    sessionController.cancel()
                    dismiss()
                }
                .disabled(isSaving)
            }
            if case .confirmAlbum = phase {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await saveConfirmedAlbum() }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || !canSaveConfirmedAlbum)
                }
            }
        }
    }

    private var launchingTitleText: String {
        if isSaving {
            return "Saving songs…"
        }
        if isLoadingSelection {
            return "Loading selected songs…"
        }
        return "Opening Google Drive Picker…"
    }

    private var launchingSubtitleText: String {
        if isLoadingSelection {
            return "Fetching audio details from Google Drive for the files you selected."
        }
        return "Google Drive opens directly in a secure system browser sheet so you can pick specific audio files with minimal per-file access."
    }

    private var navigationTitleText: String {
        if let targetAlbum {
            return "Add to \(targetAlbum.name)"
        }
        if case .confirmAlbum = phase {
            return "Save to Album"
        }
        return "Select Drive Music"
    }

    private var canSaveConfirmedAlbum: Bool {
        guard !pickedAudioItems.isEmpty else { return false }
        switch destinationMode {
        case .newAlbum:
            return !newAlbumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .existingAlbum:
            return selectedExistingAlbumID != nil
        }
    }

    private var albumConfirmationView: some View {
        Form {
            Section {
                if !driveService.driveAlbums.isEmpty {
                    Picker("Destination", selection: $destinationMode) {
                        ForEach(DestinationMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if destinationMode == .newAlbum || driveService.driveAlbums.isEmpty {
                    TextField("Album Name", text: $newAlbumName)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                } else {
                    ForEach(driveService.driveAlbums) { album in
                        Button {
                            selectedExistingAlbumID = album.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.name)
                                        .foregroundStyle(.primary)
                                    Text("\(album.trackCount) \(album.trackCount == 1 ? "song" : "songs")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedExistingAlbumID == album.id {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Album")
            }

            Section {
                ForEach(pickedAudioItems) { item in
                    HStack(spacing: 10) {
                        Image(systemName: "icloud")
                            .font(.subheadline)
                            .foregroundStyle(.blue)
                        Text(item.displayTitle)
                            .lineLimit(1)
                        Spacer()
                        if let sizeText = item.formattedSize {
                            Text(sizeText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Selected Songs (\(pickedAudioItems.count))")
            } footer: {
                if skippedNonAudioCount > 0 {
                    Text("Skipped \(skippedNonAudioCount) unsupported non-audio \(skippedNonAudioCount == 1 ? "file" : "files").")
                }
            }

            Section {
                Button {
                    phase = .launching
                    launchID = UUID()
                } label: {
                    Label("Pick Different Files", systemImage: "arrow.uturn.backward")
                }
                .disabled(isSaving)
            }
        }
        .overlay {
            if isSaving {
                ProgressView("Saving songs…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
            }
        }
    }

    // MARK: - Actions

    private func launchMobileOAuthPicker() async {
        isLoadingSelection = false
        do {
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
                phase = .failed("Google OAuth configuration is incomplete. Check your Google Client ID.")
                return
            }

            // Brief pause so SwiftUI finishes presenting the sheet before ASWebAuthenticationSession attaches.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }

            let callbackURL = try await sessionController.start(
                url: pickerURL,
                callbackScheme: callbackScheme
            )

            switch GoogleDriveService.parseMobileOAuthPickerCallbackURL(callbackURL, expectedState: state) {
            case .picked(let code, let fileIDs):
                isLoadingSelection = true
                defer { isLoadingSelection = false }

                let pickerAccessToken = try await driveService.exchangePickerAuthorizationCode(
                    code: code,
                    clientID: clientID,
                    redirectURI: redirectURI,
                    codeVerifier: pkce.verifier
                )

                guard !fileIDs.isEmpty else {
                    phase = .failed("No files were selected in Google Drive. Tap Try Again to choose audio files.")
                    return
                }

                let parsed = try await driveService.resolvePickedFileIDs(
                    fileIDs,
                    accessToken: pickerAccessToken
                )
                await handlePickedResult(parsed)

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
            phase = .failed(error.localizedDescription)
        }
    }

    private func handlePickedResult(_ parsed: GoogleDriveService.PickedDocumentsResult) async {
        guard !parsed.audioItems.isEmpty else {
            alertMessage = "No supported audio files were selected. Please choose MP3, M4A, AAC, FLAC, WAV, or AIFF files."
            phase = .failed("No supported audio files were selected. Tap Try Again to pick MP3, M4A, AAC, FLAC, WAV, or AIFF files.")
            return
        }

        // Adding directly into an existing Drive album skips the album-naming step.
        if let targetAlbum {
            isSaving = true
            defer { isSaving = false }
            _ = await driveService.addPickedFiles(
                parsed.audioItems,
                albumName: targetAlbum.name,
                existingAlbumID: targetAlbum.id
            )
            dismiss()
            return
        }

        pickedAudioItems = parsed.audioItems
        skippedNonAudioCount = parsed.skippedNonAudioCount
        destinationMode = .newAlbum
        selectedExistingAlbumID = driveService.driveAlbums.first?.id

        // Best-effort folder name suggestion if accessible under drive.file.
        if let parentID = parsed.firstParentID,
           let folderName = await driveService.tryFetchFolderName(folderID: parentID),
           !folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            newAlbumName = CJKTextDecoder.repairMojibakeIfNeeded(folderName)
        } else if newAlbumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            newAlbumName = "Google Drive Music"
        }

        phase = .confirmAlbum
    }

    private func saveConfirmedAlbum() async {
        guard !isSaving, !pickedAudioItems.isEmpty else { return }
        isSaving = true
        defer { isSaving = false }

        switch destinationMode {
        case .newAlbum:
            _ = await driveService.addPickedFiles(
                pickedAudioItems,
                albumName: newAlbumName,
                existingAlbumID: nil
            )
        case .existingAlbum:
            let existingName = driveService.driveAlbums
                .first(where: { $0.id == selectedExistingAlbumID })?.name ?? "Google Drive Music"
            _ = await driveService.addPickedFiles(
                pickedAudioItems,
                albumName: existingName,
                existingAlbumID: selectedExistingAlbumID
            )
        }

        dismiss()
    }
}

// MARK: - ASWebAuthenticationSession Presenter for Hosted Google Picker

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

            // Share Safari's cookie store so Google Picker reuses the Google account session from GIDSignIn.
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
