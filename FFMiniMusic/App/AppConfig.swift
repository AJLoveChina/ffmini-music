import Foundation

struct AppConfig: Sendable {
    static let placeholderMarker = "YOUR_IOS_CLIENT_ID"

    let googleClientID: String
    let googleReversedClientID: String?

    static var current: AppConfig {
        let info = Bundle.main.infoDictionary ?? [:]
        let clientID = (info["GIDClientID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let schemes = urlTypes.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
        let reversed = schemes.first { $0.hasPrefix("com.googleusercontent.apps.") }
        return AppConfig(googleClientID: clientID, googleReversedClientID: reversed)
    }

    var isGoogleSignInConfigured: Bool {
        Self.isValidGoogleConfiguration(
            clientID: googleClientID,
            reversedClientID: googleReversedClientID
        )
    }

    static func isValidGoogleConfiguration(clientID: String, reversedClientID: String?) -> Bool {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              !trimmedID.contains(placeholderMarker),
              trimmedID.hasSuffix(".apps.googleusercontent.com") else {
            return false
        }

        let expectedReversed = Self.reversedClientID(for: trimmedID)
        guard let reversed = reversedClientID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reversed.isEmpty,
              !reversed.contains(placeholderMarker),
              reversed == expectedReversed else {
            return false
        }

        return true
    }

    static func reversedClientID(for clientID: String) -> String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }
}
