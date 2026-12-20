import Foundation

/// Swift wrapper around the `ipatool` CLI (https://github.com/majd/ipatool).
/// Every call shells out with `--format json --non-interactive` and parses the JSON log lines.
public final class IPAToolClient: @unchecked Sendable {
    private let explicitPath: String?
    private let keychainPassphrase: String?
    private let limiter = Limiter(3)

    public init(executablePath: String? = nil, keychainPassphrase: String? = nil) {
        self.explicitPath = executablePath
        self.keychainPassphrase = keychainPassphrase
    }

    // MARK: - Account

    /// Signs in. If Apple requires 2FA this throws `.twoFactorRequired` (Apple sends a code
    /// to your devices); call again with the code in `authCode`.
    @discardableResult
    public func login(email: String, password: String, authCode: String? = nil) async throws -> Account {
        var args = ["auth", "login", "--email", email, "--password", password]
        if let code = authCode, !code.isEmpty { args += ["--auth-code", code] }
        let objs = try await execute(args)
        return try account(from: objs)
    }

    public func accountInfo() async throws -> Account {
        try account(from: await execute(["auth", "info"]))
    }

    public func logout() async throws {
        _ = try await execute(["auth", "revoke"])
    }

    // MARK: - Discovery

    public func search(_ term: String, limit: Int = 10, platform: Platform? = nil) async throws -> [AppInfo] {
        var args = ["search", term, "--limit", String(limit)]
        if let p = platform { args += ["--platform", p.rawValue] }
        let objs = try await execute(args)
        guard let result = objs.last(where: { $0["apps"] != nil }) else {
            throw IPAToolError.unexpectedOutput(describe(objs))
        }
        return (result["apps"] as? [[String: Any]] ?? []).compactMap(AppInfo.init(json:))
    }

    /// Apps owned by the signed-in account.
    public func purchases(page: Int = 1, pageSize: Int = 100, platform: Platform? = nil) async throws -> PurchasesPage {
        var args = ["list-purchases", "--max-results", String(min(pageSize, 100)), "--page", String(page)]
        if let p = platform { args += ["--platform", p.rawValue] }
        let objs = try await execute(args)
        guard let r = objs.last(where: { $0["apps"] != nil }) else {
            throw IPAToolError.unexpectedOutput(describe(objs))
        }
        let apps = (r["apps"] as? [[String: Any]] ?? []).compactMap(AppInfo.init(json:))
        return PurchasesPage(apps: apps,
                             count: (r["count"] as? Int) ?? apps.count,
                             totalCount: (r["totalCount"] as? Int) ?? apps.count,
                             page: (r["page"] as? Int) ?? page)
    }

    /// Obtains a license for an app (Apple only allows this for free apps).
    public func purchase(appID: Int64, platform: Platform? = nil) async throws {
        var args = ["purchase", "--app-id", String(appID)]
        if let p = platform { args += ["--platform", p.rawValue] }
        _ = try await execute(args)
    }

    // MARK: - Versions

    /// All external version identifiers available for an app.
    public func versionIDs(appID: Int64, platform: Platform? = nil) async throws -> [String] {
        var args = ["list-versions", "--app-id", String(appID)]
        if let p = platform { args += ["--platform", p.rawValue] }
        let objs = try await execute(args)
        guard let r = objs.last(where: { $0["externalVersionIdentifiers"] != nil }) else {
            throw IPAToolError.unexpectedOutput(describe(objs))
        }
        return (r["externalVersionIdentifiers"] as? [Any] ?? []).map { "\($0)" }
    }

    /// Human-readable version string + release date for one external version ID.
    public func versionMetadata(appID: Int64, versionID: String, platform: Platform? = nil) async throws -> VersionMetadata {
        var args = ["get-version-metadata", "--app-id", String(appID), "--external-version-id", versionID]
        if let p = platform { args += ["--platform", p.rawValue] }
        let objs = try await execute(args)
        guard let r = objs.last(where: { $0["displayVersion"] != nil }) else {
            throw IPAToolError.unexpectedOutput(describe(objs))
        }
        return VersionMetadata(externalVersionID: versionID,
                               displayVersion: r["displayVersion"] as? String ?? "?",
                               releaseDate: (r["releaseDate"] as? String).flatMap(parseISODate))
    }

    // MARK: - Download

    /// Downloads an IPA straight from Apple. Pass `versionID` for a specific version;
    /// `destination` may be a directory (ipatool picks the filename) or a full file path.
    public func download(appID: Int64,
                         versionID: String? = nil,
                         destination: URL,
                         acquireLicenseIfNeeded: Bool = false,
                         platform: Platform? = nil) async throws -> DownloadResult {
        var args = ["download", "--app-id", String(appID), "--output", destination.path]
        if let v = versionID { args += ["--external-version-id", v] }
        if acquireLicenseIfNeeded { args.append("--purchase") }
        if let p = platform { args += ["--platform", p.rawValue] }
        let objs = try await execute(args, rateLimited: false)
        guard let r = objs.last(where: { $0["output"] != nil }),
              let path = r["output"] as? String else {
            throw IPAToolError.unexpectedOutput(describe(objs))
        }
        return DownloadResult(outputPath: path, purchased: r["purchased"] as? Bool ?? false)
    }

    // MARK: - Internals

    private func execute(_ args: [String], rateLimited: Bool = true) async throws -> [[String: Any]] {
        let exe = try resolveExecutable()
        var full = ["--format", "json", "--non-interactive"] + args
        if let pass = keychainPassphrase { full += ["--keychain-passphrase", pass] }

        if rateLimited { await limiter.acquire() }
        let output: ProcessOutput
        do {
            output = try await runProcess(exe, arguments: full)
        } catch {
            if rateLimited { await limiter.release() }
            throw error
        }
        if rateLimited { await limiter.release() }

        let objects = parseJSONLines(output.stdout) + parseJSONLines(output.stderr)
        let messages = objects.compactMap { $0["message"] as? String }

        if messages.contains(where: { $0.contains("2FA code is required") || $0.lowercased().contains("auth code") }) {
            throw IPAToolError.twoFactorRequired
        }
        if output.status != 0 {
            let errors = objects.filter { ($0["level"] as? String) == "error" }.compactMap { $0["message"] as? String }
            let text = (errors.isEmpty ? messages : errors).joined(separator: "\n")
            let raw = (output.stderr + output.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            throw IPAToolError.commandFailed(text.isEmpty ? (raw.isEmpty ? "ipatool exited with status \(output.status)" : raw) : text)
        }
        return objects
    }

    private func parseJSONLines(_ text: String) -> [[String: Any]] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return obj
        }
    }

    private func account(from objs: [[String: Any]]) throws -> Account {
        guard let r = objs.last(where: { $0["email"] != nil && $0["success"] != nil }) else {
            throw IPAToolError.unexpectedOutput(describe(objs))
        }
        return Account(name: r["name"] as? String ?? "", email: r["email"] as? String ?? "")
    }

    private func describe(_ objs: [[String: Any]]) -> String {
        objs.map { "\($0)" }.joined(separator: "\n")
    }

    private func resolveExecutable() throws -> URL {
        let fm = FileManager.default
        var candidates: [String] = []
        if let p = explicitPath { candidates.append(p) }
        // Bundled copy (the iOS app ships upstream's ipatool-ios-arm64 next to its main binary).
        candidates.append(Bundle.main.bundlePath + "/ipatool")
        if let url = Bundle.main.url(forResource: "ipatool", withExtension: nil) { candidates.append(url.path) }
        // Homebrew on macOS, and common jailbreak locations (rootless /var/jb and rootful).
        candidates += ["/opt/homebrew/bin/ipatool", "/usr/local/bin/ipatool",
                       "/var/jb/usr/local/bin/ipatool", "/var/jb/usr/bin/ipatool", "/usr/bin/ipatool"]
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        candidates += pathDirs.map { "\($0)/ipatool" }
        for c in candidates where fm.isExecutableFile(atPath: c) { return URL(fileURLWithPath: c) }
        throw IPAToolError.executableNotFound
    }
}
