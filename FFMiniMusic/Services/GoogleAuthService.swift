import Foundation
import GoogleAPIClientForREST_Drive
import GoogleSignIn
import Observation
import UIKit

/// Pure client-side Google Sign-In manager using OAuth 2.0 + PKCE (no backend endpoint required).
@MainActor
@Observable
final class GoogleAuthService {
    static let requiredDriveScopes = [kGTLRAuthScopeDriveReadonly]

    private(set) var isSignedIn = false
    private(set) var hasDriveScope = false
    private(set) var userName: String?
    private(set) var userEmail: String?
    private(set) var userAvatarURL: URL?
    private(set) var isBusy = false
    var errorMessage: String?

    let config: AppConfig
    var onUserChanged: ((GIDGoogleUser?) -> Void)?

    var isConfigured: Bool {
        config.isGoogleSignInConfigured
    }

    init(config: AppConfig = .current) {
        self.config = config
        if config.isGoogleSignInConfigured {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: config.googleClientID)
        }
    }

    func handleOpenURL(_ url: URL) -> Bool {
        guard config.isGoogleSignInConfigured else { return false }
        return GIDSignIn.sharedInstance.handle(url)
    }

    func restorePreviousSignIn() async {
        guard config.isGoogleSignInConfigured else { return }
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
        guard config.isGoogleSignInConfigured else {
            errorMessage = "Google OAuth Client ID is not configured yet. Update FFMiniMusic/Config/Secrets.xcconfig first."
            return
        }
        guard let presentingVC = Self.topViewController() else {
            errorMessage = "Unable to find an active window to present Google Sign-In."
            return
        }

        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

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

    func requestDriveScopeIfNeeded() async {
        guard config.isGoogleSignInConfigured,
              let user = GIDSignIn.sharedInstance.currentUser,
              !hasDriveScope,
              let presentingVC = Self.topViewController() else {
            return
        }

        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        do {
            let result = try await user.addScopes(Self.requiredDriveScopes, presenting: presentingVC)
            applySignedInUser(result.user)
        } catch let error as NSError {
            if error.code == GIDSignInError.canceled.rawValue {
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    func signOut() {
        if config.isGoogleSignInConfigured {
            GIDSignIn.sharedInstance.signOut()
        }
        errorMessage = nil
        applySignedInUser(nil)
    }

    func disconnect() async {
        guard config.isGoogleSignInConfigured else { return }
        isBusy = true
        defer { isBusy = false }

        try? await GIDSignIn.sharedInstance.disconnect()
        errorMessage = nil
        applySignedInUser(nil)
    }

    private func applySignedInUser(_ user: GIDGoogleUser?) {
        if let user {
            isSignedIn = true
            userName = user.profile?.name
            userEmail = user.profile?.email
            userAvatarURL = user.profile?.imageURL(withDimension: 120)
            let granted = user.grantedScopes ?? []
            hasDriveScope = Self.requiredDriveScopes.allSatisfy { granted.contains($0) }
            onUserChanged?(user)
        } else {
            isSignedIn = false
            hasDriveScope = false
            userName = nil
            userEmail = nil
            userAvatarURL = nil
            onUserChanged?(nil)
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? scenes.first?.windows.first

        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
