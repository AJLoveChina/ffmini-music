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
                } else if !googleAuth.config.isGooglePickerConfigured {
                    pickerAPIKeySetupView
                        .navigationTitle("Google Drive Picker")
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
                        Text(isSaving ? "Saving songs…" : "Opening Google Drive Picker…")
                            .font(.headline)
                        Text("Google Picker opens in a secure system browser sheet so it can reuse your Google sign-in session.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }

                    if !isSaving {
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
                    await launchHostedPicker()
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

    private var pickerAPIKeySetupView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("Google Picker API Key Required", systemImage: "key.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)

                Text("FFMini Music uses Google Drive's minimal per-file permission (drive.file), so it never requests access to all of your Drive files. Selecting music files uses Google's official Picker.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Open Google Cloud Console → APIs & Services → Library and enable Google Picker API.")
                    Text("2. Go to Credentials → Create Credentials → API key (restrict it to Google Picker API).")
                    Text("3. Add GOOGLE_PICKER_API_KEY = <your-key> in FFMiniMusic/Config/Secrets.xcconfig and rebuild.")
                }
                .font(.caption)
                .foregroundStyle(.primary)

                Text("See README.md for the full setup guide.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(.orange.opacity(0.4), lineWidth: 1)
            )
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Actions

    private func launchHostedPicker() async {
        do {
            let accessToken = try await driveService.validAccessTokenForPicker()
            let callbackScheme = googleAuth.config.expectedReversedClientID
            let state = UUID().uuidString

            guard let pickerURL = GoogleDriveService.buildHostedPickerURL(
                apiKey: googleAuth.config.googlePickerAPIKey,
                appId: googleAuth.config.googleAppID,
                oauthToken: accessToken,
                callbackScheme: callbackScheme,
                state: state
            ) else {
                phase = .failed("Google Picker configuration is incomplete. Check your Google Client ID and Picker API key.")
                return
            }

            // Brief pause so SwiftUI finishes presenting the sheet before ASWebAuthenticationSession attaches.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }

            let callbackURL = try await sessionController.start(
                url: pickerURL,
                callbackScheme: callbackScheme
            )

            switch GoogleDriveService.parseHostedPickerCallbackURL(callbackURL, expectedState: state) {
            case .picked(let parsed):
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
