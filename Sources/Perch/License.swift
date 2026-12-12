import AppKit
import CryptoKit
import IOKit

/// A statement signed by the Perch site: base64url(JSON).base64url(Ed25519 signature).
/// It says whose Mac this is. The app checks it with a public key, so nobody else can.
struct License: Equatable, Decodable {
    let v: Int
    let device: String
    let email: String
    let issued: TimeInterval
    let expires: TimeInterval

    /// Nil unless the signature is ours, it names this Mac, and it is in date.
    static func verify(_ text: String, publicKey: String, device: String, now: Date = Date()) -> License? {
        let parts = text.split(separator: ".").map { Data(base64URL: String($0)) }
        guard parts.count == 2, let payload = parts[0], let signature = parts[1],
              let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              key.isValidSignature(signature, for: payload),
              let license = try? JSONDecoder().decode(License.self, from: payload),
              license.v == 1, license.device == device.lowercased(),
              // A day of slack for clocks that run behind.
              license.issued < now.timeIntervalSince1970 + 86_400, license.expires > now.timeIntervalSince1970 else { return nil }
        return license
    }
}

extension Data {
    init?(base64URL text: String) {
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: standard.padding(toLength: (standard.count + 3) / 4 * 4, withPad: "=", startingAt: 0))
    }
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum ThisMac {
    /// An ID made from the hardware's own, which cannot be worked back from it.
    static let id: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let hardware = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, nil, 0)?.takeRetainedValue() as? String
        var bytes = Array(SHA256.hash(data: Data("perch:\(hardware ?? "unknown")".utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x40 // marks it as a standard version 4 UUID
        bytes[8] = bytes[8] & 0x3F | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }.uuidString.lowercased()
    }()

    /// "MacBook Pro", so the account page can tell Macs apart. Never the Mac's own name, which often holds a person's.
    static let model: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var bytes = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("product"))
        defer { if service != 0 { IOObjectRelease(service) } }
        let data = service == 0 ? nil
            : IORegistryEntryCreateCFProperty(service, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data
        let name = data.map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } ?? String(cString: bytes)
        return String(name.prefix(60))
    }()
}

/// Signs in through the browser, which is only needed to see other Macs and a team.
@MainActor
final class Account {
    enum Status: Equatable {
        /// This build has no site behind it, so there is nobody to sign in to.
        case noSite
        case signedOut
        case signedIn(email: String)
    }

    private struct Saved: Codable { var token: String; var license: String }
    private struct Pending: Codable { let verifier: String; let state: String; let startedAt: Date }
    enum Arrival: Equatable { case signedIn, failed(String), refresh }
    enum Failure: Error { case server(String) }

    private(set) var status: Status = .signedOut { didSet { if status != oldValue { onChange() } } }
    var onChange: () -> Void = {}
    var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private let site: URL?
    private let key: String
    private let file: URL
    /// On disk, because macOS may hand the browser's answer to another copy of the app.
    private var pendingFile: URL { file.deletingLastPathComponent().appendingPathComponent("sign-in.json") }
    private var timer: Timer?

    init(site: String? = BuildConfig.site, key: String? = BuildConfig.licenseKey,
         folder: URL = ClaudeConnection(configDir: URL(fileURLWithPath: "/")).support) {
        self.site = site.flatMap(URL.init(string:))
        self.key = key ?? ""
        file = folder.appendingPathComponent("license.json")
        updateStatus()
    }

    func start() {
        guard site != nil else { return }
        Task { await refresh() }
        let timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.refresh() } }
        }
        timer.tolerance = 600
        self.timer = timer
    }

    func openTeam() { if let site { openLink(site.appendingPathComponent("team")) } }

    /// The browser gets only a hash. The app later proves it holds the secret
    /// behind it, so a code that leaks from the browser is useless.
    func signIn() {
        guard let site else { return }
        func random() -> String { Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL }
        let request = Pending(verifier: random(), state: random(), startedAt: Date())
        savePrivately(request, to: pendingFile)
        let challenge = Data(SHA256.hash(data: Data(request.verifier.utf8))).base64URL
        openLink(site.appendingPathComponent("connect").appending(queryItems: [
            URLQueryItem(name: "challenge", value: challenge), URLQueryItem(name: "state", value: request.state),
        ]))
    }

    func cancelSignIn() { try? FileManager.default.removeItem(at: pendingFile) }

    /// Handles a perch:// link from the browser.
    func handle(_ url: URL) async -> Arrival {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if url.host == "refresh" {
            await refresh()
            return .refresh
        }
        let request = (try? Data(contentsOf: pendingFile)).flatMap { try? JSONDecoder().decode(Pending.self, from: $0) }
        guard url.host == "connect", let request, Date().timeIntervalSince(request.startedAt) < 1800,
              value("state") == request.state, let code = value("code") else {
            return .failed("That link was for an earlier try. Start again from here.")
        }
        cancelSignIn()
        do {
            let reply = try await send("api/device/token", body: [
                "code": code, "verifier": request.verifier, "deviceId": ThisMac.id, "model": ThisMac.model,
            ])
            guard let token = reply["token"], let license = reply["license"] else { throw Failure.server("") }
            save(Saved(token: token, license: license))
            return .signedIn
        } catch Failure.server("device_limit") {
            return .failed("This account has as many Macs as it can hold. Remove one on your account page first.")
        } catch {
            return .failed("The site could not be reached. Check your connection.")
        }
    }

    func refresh() async {
        guard let saved = load() else { return }
        do {
            if let license = try await send("api/device/license", token: saved.token)["license"] {
                // Signed out while the request was on its way.
                guard load()?.token == saved.token else { return }
                save(Saved(token: saved.token, license: license))
            }
        } catch Failure.server("signed_out") {
            clear()
        } catch {
            updateStatus() // offline: the saved license counts until it expires
        }
    }

    func signOut() {
        let token = load()?.token
        clear()
        if let token { Task { _ = try? await send("api/device/license", method: "DELETE", token: token) } }
    }

    /// A signed-in request whose reply the caller reads.
    func post(_ path: String, body: Data) async throws -> Data {
        guard let token = load()?.token else { throw Failure.server("signed_out") }
        return try await fetch(path, method: "POST", token: token, body: body)
    }

    private func send(_ path: String, method: String = "POST", token: String? = nil, body: [String: String] = [:]) async throws -> [String: String] {
        let data = try await fetch(path, method: method, token: token, body: try JSONEncoder().encode(body))
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func fetch(_ path: String, method: String, token: String?, body: Data) async throws -> Data {
        guard let site else { throw Failure.server("") }
        var request = URLRequest(url: site.appendingPathComponent(path), timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure.server((try? JSONDecoder().decode([String: String].self, from: data))?["error"] ?? "")
        }
        return data
    }

    private func load() -> Saved? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } }

    private func save(_ saved: Saved) {
        savePrivately(saved, to: file)
        updateStatus()
    }

    private func savePrivately(_ value: some Encodable, to file: URL) {
        let files = FileManager.default
        try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(value).write(to: file, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func clear() {
        try? FileManager.default.removeItem(at: file)
        updateStatus()
    }

    private func updateStatus() {
        guard site != nil else { return status = .noSite }
        guard let saved = load() else { return status = .signedOut }
        let license = License.verify(saved.license, publicKey: key, device: ThisMac.id)
        status = .signedIn(email: license?.email ?? "your account")
    }
}
