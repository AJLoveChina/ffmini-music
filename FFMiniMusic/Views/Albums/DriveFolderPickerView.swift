import SwiftUI
import WebKit

struct DriveFolderPickerSheet: View {
    /// When set, picked audio files are added directly to this existing Drive album.
    var targetAlbumID: String? = nil

    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(\.dismiss) private var dismiss

    @State private var phase: PickerPhase = .preparing
    @State private var pickerReloadID = UUID()
    @State private var isPickerWebLoading = true
    @State private var pickedAudioItems: [DriveItem] = []
    @State private var skippedNonAudioCount = 0
    @State private var destinationMode: DestinationMode = .newAlbum
    @State private var newAlbumName = ""
    @State private var selectedExistingAlbumID: String?
    @State private var isSaving = false
    @State private var alertMessage: String?

    private enum PickerPhase {
        case preparing
        case picking(accessToken: String)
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
            case .preparing:
                ProgressView("Connecting to Google Drive…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: pickerReloadID) {
                        await preparePicker()
                    }

            case .picking(let accessToken):
                ZStack {
                    GoogleDrivePickerWebView(
                        apiKey: googleAuth.config.googlePickerAPIKey,
                        appId: googleAuth.config.googleAppID,
                        oauthToken: accessToken,
                        onLoaded: {
                            isPickerWebLoading = false
                        },
                        onPicked: { rawDocs in
                            Task { await handlePickedDocuments(rawDocs) }
                        },
                        onCancel: {
                            dismiss()
                        },
                        onError: { message in
                            isPickerWebLoading = false
                            phase = .failed(message)
                        }
                    )
                    .id(pickerReloadID)

                    if isPickerWebLoading || isSaving {
                        ProgressView(isSaving ? "Saving songs…" : "Loading Google Picker…")
                            .padding(20)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
                    }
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
                        pickerReloadID = UUID()
                        phase = .preparing
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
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
                    pickerReloadID = UUID()
                    phase = .preparing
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

    private func preparePicker() async {
        isPickerWebLoading = true
        do {
            let token = try await driveService.validAccessTokenForPicker()
            phase = .picking(accessToken: token)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func handlePickedDocuments(_ rawDocs: [[String: Any]]) async {
        let parsed = GoogleDriveService.parsePickedDocuments(rawDocs)
        guard !parsed.audioItems.isEmpty else {
            alertMessage = "No supported audio files were selected. Please choose MP3, M4A, AAC, FLAC, WAV, or AIFF files."
            pickerReloadID = UUID()
            phase = .preparing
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

// MARK: - Google Picker WKWebView Wrapper

private struct GoogleDrivePickerWebView: UIViewRepresentable {
    static let messageHandlerName = "drivePicker"
    static let pickerOrigin = "https://localhost"

    let apiKey: String
    let appId: String
    let oauthToken: String
    let onLoaded: () -> Void
    let onPicked: ([[String: Any]]) -> Void
    let onCancel: () -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onLoaded: onLoaded,
            onPicked: onPicked,
            onCancel: onCancel,
            onError: onError
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: Self.messageHandlerName)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.bounces = false

        let html = GoogleDriveService.buildPickerHTML(
            apiKey: apiKey,
            appId: appId,
            oauthToken: oauthToken,
            origin: Self.pickerOrigin
        )
        webView.loadHTMLString(html, baseURL: URL(string: Self.pickerOrigin))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onLoaded = onLoaded
        context.coordinator.onPicked = onPicked
        context.coordinator.onCancel = onCancel
        context.coordinator.onError = onError
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var onLoaded: () -> Void
        var onPicked: ([[String: Any]]) -> Void
        var onCancel: () -> Void
        var onError: (String) -> Void

        init(
            onLoaded: @escaping () -> Void,
            onPicked: @escaping ([[String: Any]]) -> Void,
            onCancel: @escaping () -> Void,
            onError: @escaping (String) -> Void
        ) {
            self.onLoaded = onLoaded
            self.onPicked = onPicked
            self.onCancel = onCancel
            self.onError = onError
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == GoogleDrivePickerWebView.messageHandlerName,
                  let body = message.body as? [String: Any],
                  let action = body["action"] as? String else {
                return
            }

            Task { @MainActor in
                switch action {
                case "loaded":
                    self.onLoaded()
                case "picked":
                    let docs = (body["documents"] as? [[String: Any]]) ?? []
                    self.onPicked(docs)
                case "cancel":
                    self.onCancel()
                case "error":
                    let msg = (body["message"] as? String) ?? "Failed to open Google Picker."
                    self.onError(msg)
                default:
                    break
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            guard nsError.code != NSURLErrorCancelled else { return }
            Task { @MainActor in
                self.onError(error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            guard nsError.code != NSURLErrorCancelled else { return }
            Task { @MainActor in
                self.onError(error.localizedDescription)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
