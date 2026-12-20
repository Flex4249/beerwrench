import Foundation

public enum Platform: String, CaseIterable, Identifiable, Sendable {
    case iphone, ipad, appletv, watchos, visionos, macos

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iphone:   return "iPhone"
        case .ipad:     return "iPad"
        case .appletv:  return "Apple TV"
        case .watchos:  return "Apple Watch"
        case .visionos: return "Apple Vision"
        case .macos:    return "Mac"
        }
    }
}

public struct Account: Hashable, Sendable {
    public let name: String
    public let email: String
}

public struct AppInfo: Hashable, Identifiable, Sendable {
    public let id: Int64            // App Store track ID
    public let bundleID: String
    public let name: String
    public let version: String
    public let price: Double
    public let purchaseDate: Date?
    public let platforms: [String]

    init?(json: [String: Any]) {
        guard let id = (json["id"] as? NSNumber)?.int64Value else { return nil }
        self.id = id
        self.bundleID = json["bundleID"] as? String ?? ""
        self.name = json["name"] as? String ?? "Unknown"
        self.version = json["version"] as? String ?? ""
        self.price = (json["price"] as? NSNumber)?.doubleValue ?? 0
        self.purchaseDate = (json["purchaseDate"] as? String).flatMap(parseISODate)
        self.platforms = json["platforms"] as? [String] ?? []
    }
}

public struct PurchasesPage: Sendable {
    public let apps: [AppInfo]
    public let count: Int
    public let totalCount: Int
    public let page: Int
}

public struct VersionMetadata: Hashable, Sendable {
    public let externalVersionID: String
    public let displayVersion: String
    public let releaseDate: Date?
}

public struct DownloadResult: Sendable {
    public let outputPath: String
    public let purchased: Bool
}

public enum IPAToolError: LocalizedError {
    case executableNotFound
    case twoFactorRequired
    case commandFailed(String)
    case unexpectedOutput(String)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return "Could not find the ipatool executable. On a Mac install it with `brew install ipatool`; on iOS it must be bundled in the app or installed on the jailbroken device."
        case .twoFactorRequired:
            return "Apple sent a 2FA code. Enter it and sign in again."
        case .commandFailed(let message):
            return message
        case .unexpectedOutput(let raw):
            return "Unexpected output from ipatool: \(raw)"
        }
    }
}

func parseISODate(_ string: String) -> Date? {
    let withFraction = ISO8601DateFormatter()
    withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = withFraction.date(from: string) { return d }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: string)
}
