import Foundation

struct AppConfig: Sendable {
    static let placeholderMarker = "YOUR_IOS_CLIENT_ID"
    static let pickerAPIKeyPlaceholderMarker = "YOUR_GOOGLE_PICKER_API_KEY"

    let googleClientID: String
    let googleReversedClientID: String?
    let registeredURLSchemes: [String]
    let googlePickerAPIKey: String

    init(
        googleClientID: String,
        googleReversedClientID: String?,
        registeredURLSchemes: [String]? = nil,
        googlePickerAPIKey: String = ""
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
        self.googlePickerAPIKey = googlePickerAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var current: AppConfig {
        let info = Bundle.main.infoDictionary ?? [:]
        let clientID = (info["GIDClientID"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pickerAPIKey = (info["GooglePickerAPIKey"] as? String)?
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
            registeredURLSchemes: schemes,
            googlePickerAPIKey: pickerAPIKey
        )
    }

    var expectedReversedClientID: String {
        Self.reversedClientID(for: googleClientID.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Numeric Google Cloud project number extracted from `googleClientID`, required by Google Picker (`setAppId`)
    /// so `drive.file` grants are bound to this Google Cloud project.
    var googleAppID: String {
        Self.appID(for: googleClientID)
    }

    var isGoogleSignInConfigured: Bool {
        Self.isValidGoogleConfiguration(
            clientID: googleClientID,
            reversedClientID: googleReversedClientID
        )
    }

    var isGooglePickerConfigured: Bool {
        Self.isValidPickerAPIKey(googlePickerAPIKey)
    }

    /// Mirrors GoogleSignIn SDK's `GIDSignInCallbackSchemes` check so we can prevent
    /// `NSInvalidArgumentException` before invoking `GIDSignIn`.
    var hasRegisteredCallbackURLScheme: Bool {
        guard isGoogleSignInConfigured else { return false }
        let expectedLower = expectedReversedClientID.lowercased()
        return registeredURLSchemes.contains { $0.lowercased() == expectedLower }
    }

    static func isValidPickerAPIKey(_ apiKey: String) -> Bool {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(pickerAPIKeyPlaceholderMarker),
              !trimmed.contains("$(") else {
            return false
        }
        return true
    }

    static func appID(for clientID: String) -> String {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prefix = trimmed.split(separator: "-", maxSplits: 1).first,
              !prefix.isEmpty,
              prefix.allSatisfy(\.isNumber) else {
            return ""
        }
        return String(prefix)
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
