import Foundation
import GoogleSignIn
import Observation
import UIKit

/// Pure client-side Google Sign-In manager using OAuth 2.0 + PKCE (no backend endpoint required).
@MainActor
@Observable
final class GoogleAuthService {
    /// Google Drive's recommended minimal non-restricted scope: grants access only to files
    /// explicitly selected by the user in Google Picker or created by FFmini Music.
    static let driveFileScope = "https://www.googleapis.com/auth/drive.file"
    static let requiredDriveScopes = [driveFileScope]

    private(set) var isSignedIn = false
    private(set) var hasDriveScope = false
    private(set) var userName: String?
    private(set) var userEmail: String?
    private(set) var userAvatarURL: URL?
    private(set) var isBusy = false
    var errorMessage: String?

    let config: AppConfig
    var onUserChanged: ((GIDGoogleUser?) -> Void)?

    /// Guards `GIDSignIn.handle(_:)` against duplicate redirect deliveries after `ASWebAuthenticationSession`
    /// already finished (prevents `OIDAuthorizationSession` NSException crash on iOS 17/18+).
    private var isInteractiveAuthInProgress = false

    var isConfigured: Bool {
        config.isGoogleSignInConfigured && config.hasRegisteredCallbackURLScheme
    }

    init(config: AppConfig = .current) {
        self.config = config
        if isConfigured {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: config.googleClientID)
        }
    }

    func handleOpenURL(_ url: URL) -> Bool {
        guard isConfigured, isInteractiveAuthInProgress else { return false }
        guard let scheme = url.scheme?.lowercased(),
              scheme == config.expectedReversedClientID.lowercased() else {
            return false
        }
        return GIDSignIn.sharedInstance.handle(url)
    }

    func restorePreviousSignIn() async {
        guard isConfigured, !isBusy else { return }
        ensureSDKConfiguration()
        isBusy = true
        defer { isBusy = false }

        do {
            let user = try await GIDSignIn.sharedInstance.restorePreviousSignIn()
            applySignedInUser(user)
        } catch {
            // Normal when the user has not signed in yet.
            applySignedInUser(nil)
        }
    }

    func signIn() async {
        guard !isBusy else { return }
        guard isConfigured else {
            errorMessage = "Google Drive sign-in is unavailable in this build."
            return
        }
        guard let presentingVC = Self.topViewController() else {
            errorMessage = "Unable to find an active window to present Google Sign-In."
            return
        }

        ensureSDKConfiguration()
        isBusy = true
        isInteractiveAuthInProgress = true
        errorMessage = nil
        defer {
            isInteractiveAuthInProgress = false
            isBusy = false
        }

        do {
            let result = try await GIDSignIn.sharedInstance.signIn(
                withPresenting: presentingVC,
                hint: nil,
                additionalScopes: Self.requiredDriveScopes
            )
            applySignedInUser(result.user)
        } catch let error as NSError {
            if error.code == GIDSignInError.canceled.rawValue {
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func requestDriveScopeIfNeeded() async -> Bool {
        guard !isBusy else { return hasDriveScope }
        guard isConfigured else {
            errorMessage = "Google Drive sign-in is unavailable in this build."
            return false
        }
        if hasDriveScope {
            return true
        }
        guard let presentingVC = Self.topViewController() else {
            errorMessage = "Unable to find an active window to present Google Sign-In."
            return false
        }

        ensureSDKConfiguration()
        isBusy = true
        isInteractiveAuthInProgress = true
        errorMessage = nil
        defer {
            isInteractiveAuthInProgress = false
            isBusy = false
        }

        do {
            let result: GIDSignInResult
            if let user = GIDSignIn.sharedInstance.currentUser,
               user.configuration.clientID.caseInsensitiveCompare(config.googleClientID) == .orderedSame {
                result = try await user.addScopes(Self.requiredDriveScopes, presenting: presentingVC)
            } else {
                // Avoids GoogleSignIn-iOS crash when a restored user lacks a matching GIDConfiguration.
                result = try await GIDSignIn.sharedInstance.signIn(
                    withPresenting: presentingVC,
                    hint: GIDSignIn.sharedInstance.currentUser?.profile?.email,
                    additionalScopes: Self.requiredDriveScopes
                )
            }
            applySignedInUser(result.user)
            return hasDriveScope
        } catch let error as NSError {
            if error.code == GIDSignInError.canceled.rawValue {
                return false
            }
            errorMessage = error.localizedDescription
            return false
        }
    }

    func signOut() {
        if isConfigured {
            GIDSignIn.sharedInstance.signOut()
        }
        errorMessage = nil
        applySignedInUser(nil)
    }

    func disconnect() async {
        guard isConfigured, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        try? await GIDSignIn.sharedInstance.disconnect()
        errorMessage = nil
        applySignedInUser(nil)
    }

    /// Returns a fresh Google OIDC ID token (`aud == GIDClientID`) for authenticating
    /// share management requests against `music.ffmini.com/api/share`.
    func validIDToken() async throws -> String {
        if GIDSignIn.sharedInstance.currentUser == nil && isConfigured {
            await restorePreviousSignIn()
        }
        guard let user = GIDSignIn.sharedInstance.currentUser else {
            throw GoogleDriveService.DriveError.notSignedIn
        }
        let refreshed = try await user.refreshTokensIfNeeded()
        applySignedInUser(refreshed)
        guard let idToken = refreshed.idToken?.tokenString, !idToken.isEmpty else {
            throw GoogleDriveService.DriveError.apiError(
                statusCode: 401,
                message: "Your Google sign-in token expired. Please sign in again."
            )
        }
        return idToken
    }

    private func ensureSDKConfiguration() {
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: config.googleClientID)
    }

    private func applySignedInUser(_ user: GIDGoogleUser?) {
        // Always update downstream Drive service authorizer/user BEFORE publishing UI state changes
        // so DriveFolderView never mounts before credentials are attached.
        onUserChanged?(user)

        if let user {
            userName = user.profile?.name
            userEmail = user.profile?.email
            userAvatarURL = (user.profile?.hasImage == true)
                ? user.profile?.imageURL(withDimension: 120)
                : nil
            let granted = user.grantedScopes ?? []
            hasDriveScope = Self.requiredDriveScopes.allSatisfy { granted.contains($0) }
            isSignedIn = true
        } else {
            isSignedIn = false
            hasDriveScope = false
            userName = nil
            userEmail = nil
            userAvatarURL = nil
        }
    }

    private static func topViewController() -> UIViewController? {
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }

        let activeScenes = windowScenes.filter { $0.activationState == .foregroundActive }
        let candidateScenes = activeScenes.isEmpty ? windowScenes : activeScenes

        let keyWindow = candidateScenes
            .flatMap(\.windows)
            .first(where: { $0.isKeyWindow && !$0.isHidden && $0.rootViewController != nil })
            ?? candidateScenes.flatMap(\.windows).first(where: { !$0.isHidden && $0.rootViewController != nil })

        guard var top = keyWindow?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        guard top.viewIfLoaded?.window != nil || keyWindow?.rootViewController === top else {
            return keyWindow?.rootViewController
        }
        return top
    }
}
