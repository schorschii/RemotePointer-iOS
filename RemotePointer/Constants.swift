import Foundation

enum Constants {
    static let controlPort: UInt16 = 4444
    static let broadcastPort: UInt16 = 4445
    static let discoveryPrefix = "HELLOREMOTEPOINTER"

    /// Desktop application version this client is compatible with.
    static let desktopAppVersion = "v3.2"

    static let websiteURL = URL(string: "https://georg-sieber.de")!
    /// Download page of the desktop application.
    static let downloadURL = URL(string: "https://sieber.systems/s/rp")!
    static let repoURL = URL(string: "https://github.com/schorschii/RemotePointer-iOS")!
    static let emailAddress = "support@georg-sieber.de"
    static let copyright = "© Georg Sieber 2018–2026"
}

/// UserDefaults keys, identical to the Android SharedPreferences keys.
enum PrefKey {
    static let address = "address"
    static let port = "port"
    /// Dictionary of connection codes, keyed by IP address.
    static let authCodes = "authCodes"
    static let syncClipboard = "sync-clipboard"
    static let purchasedKeyboard = "purchased-keyboard"
    static let purchasedScanner = "purchased-scanner"
}

/// Remembers the connection code for each computer address.
enum AuthCodeStore {
    static func code(for address: String) -> String {
        let codes = UserDefaults.standard.dictionary(forKey: PrefKey.authCodes) as? [String: String]
        return codes?[normalized(address)] ?? ""
    }

    static func save(_ code: String, for address: String) {
        var codes = UserDefaults.standard.dictionary(forKey: PrefKey.authCodes) as? [String: String] ?? [:]
        codes[normalized(address)] = code
        UserDefaults.standard.set(codes, forKey: PrefKey.authCodes)
    }

    private static func normalized(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespaces).lowercased()
    }
}

/// A computer the app can connect to.
struct ConnectionTarget: Hashable {
    var name: String
    var address: String
    var port: UInt16
    var authCode: String
    /// Demo session: the control screen works without connecting to a computer.
    var isDemo = false

    static let demo = ConnectionTarget(name: "Demo", address: "", port: Constants.controlPort,
                                       authCode: "", isDemo: true)
}

/// Why a control session ended.
enum SessionEndReason {
    case normalExit
    case authFailed
    case connectionFailed
    case connectionClosed

    var message: String? {
        switch self {
        case .normalExit: return nil
        case .authFailed: return String(localized: "authfailed_text")
        case .connectionFailed: return String(localized: "connfailed_text")
        case .connectionClosed: return String(localized: "connclosed_text")
        }
    }
}
