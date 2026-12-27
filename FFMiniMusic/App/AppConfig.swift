import Foundation

struct AppConfig: Sendable {
    static let placeholderMarker = "YOUR_IOS_CLIENT_ID"

    let googleClientID: String
    let googleReversedClientID: String?
    let registeredURLSchemes: [String]

    init(
        googleClientID: String,
        googleReversedClientID: String?,
        registeredURLSchemes: [String]? = nil
    ) {
        self.googleClientID = googleClientID
        self.googleReversedClientID = googleReversedClientID
        if let registeredURLSchemes {
            self.registeredURLSchemes = registeredURLSchemes
        } else if let googleReversedClientID, !googleReversedClientID.isEmpty {
            self.registeredURLSchemes = [googleReversedClientID]
        } else {
            self.registeredURLSchemes = []
        }
    }

    static var current: AppConfig {
        let info = Bundle.main.infoDictionary ?? [:]
        let clientID = (info["GIDClientID"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let schemes = urlTypes
            .flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let expected = Self.reversedClientID(for: clientID)
        let matchingReversed = schemes.first {
            !expected.isEmpty && $0.caseInsensitiveCompare(expected) == .orderedSame
        } ?? schemes.first {
            $0.lowercased().hasPrefix("com.googleusercontent.apps.")
        }

        return AppConfig(
            googleClientID: clientID,
            googleReversedClientID: matchingReversed,
            registeredURLSchemes: schemes
        )
    }

    var expectedReversedClientID: String {
        Self.reversedClientID(for: googleClientID.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var isGoogleSignInConfigured: Bool {
        Self.isValidGoogleConfiguration(
            clientID: googleClientID,
            reversedClientID: googleReversedClientID
        )
    }

    /// Mirrors GoogleSignIn SDK's `GIDSignInCallbackSchemes` check so we can prevent
    /// `NSInvalidArgumentException` before invoking `GIDSignIn`.
    var hasRegisteredCallbackURLScheme: Bool {
        guard isGoogleSignInConfigured else { return false }
        let expectedLower = expectedReversedClientID.lowercased()
        return registeredURLSchemes.contains { $0.lowercased() == expectedLower }
    }

    static func isValidGoogleConfiguration(clientID: String, reversedClientID: String?) -> Bool {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              !trimmedID.contains(placeholderMarker),
              !trimmedID.contains("$("),
              trimmedID.lowercased().hasSuffix(".apps.googleusercontent.com") else {
            return false
        }

        let expectedReversed = Self.reversedClientID(for: trimmedID)
        guard let reversed = reversedClientID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reversed.isEmpty,
              !reversed.contains(placeholderMarker),
              !reversed.contains("$("),
              reversed.caseInsensitiveCompare(expectedReversed) == .orderedSame else {
            return false
        }

        return true
    }

    static func reversedClientID(for clientID: String) -> String {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.split(separator: ".").reversed().joined(separator: ".")
    }
}
