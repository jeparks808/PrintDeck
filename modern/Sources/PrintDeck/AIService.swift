#if os(iOS)
import Foundation
import Security
import PrintDeckCore

/// Where Claude requests go: straight from this phone with the user's own API key (kept in the Keychain), or
/// through the printer's AI relay (tools/ai-relay on COSMOS, port 8092), which holds its own key.
enum AIBackend: String, CaseIterable, Identifiable {
    case phone, printer
    var id: String { rawValue }
    var title: String { self == .phone ? "Claude, from this phone" : "The printer's AI relay" }
}

@Observable @MainActor
final class AIService {
    static let shared = AIService()

    var backend: AIBackend = AIBackend(rawValue: UserDefaults.standard.string(forKey: "PDAIBackend") ?? "") ?? .phone {
        didSet { UserDefaults.standard.set(backend.rawValue, forKey: "PDAIBackend") }
    }
    private(set) var hasKey = false
    /// The relay's /info, in words, after Check.
    var relayStatus: String?

    private init() { hasKey = Self.readKey() != nil }

    /// Ready to ask for a model with the current backend (the relay is checked when it's asked).
    var ready: Bool { backend == .printer || hasKey }

    // MARK: Key (typed by the user; never shown again)

    private static let service = "PrintDeck.Claude", account = "anthropic-api-key"

    func saveKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        Self.deleteKey()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                kSecAttrAccount as String: Self.account, kSecValueData as String: Data(k.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
        hasKey = Self.readKey() != nil
    }

    func forgetKey() { Self.deleteKey(); hasKey = false }

    private static func deleteKey() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }

    private static func readKey() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    // MARK: Requests

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 300
        c.timeoutIntervalForResource = 600
        return URLSession(configuration: c)
    }()

    /// Sends a Messages API request with the stored key; returns the answer's JSON text.
    func claude(_ body: Data) async throws -> String {
        guard let key = Self.readKey() else { throw DesignError("Add your Claude API key in AI settings first.") }
        var r = URLRequest(url: ClaudeAPI.url)
        r.httpMethod = "POST"
        for (k, v) in ClaudeAPI.headers(key: key) { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = body
        let (data, resp) = try await Self.session.data(for: r)
        return try ClaudeAPI.answer(data, status: (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// A model from a description (or a change to the last one), with the chosen backend.
    func design(prompt: String, previous: AIDesign?, previousPrompt: String?, printer: String) async throws -> AIDesign {
        switch backend {
        case .phone:
            return try DesignAI.parse(try await claude(DesignAI.requestBody(prompt: prompt, previous: previous, previousPrompt: previousPrompt)))
        case .printer:
            guard let url = Self.relayURL(printer, "/generate") else { throw DesignError("Connect to the printer first.") }
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "content-type")
            r.httpBody = DesignAI.relayBody(prompt: prompt, previous: previous)
            do {
                let (data, resp) = try await Self.session.data(for: r)
                return try DesignAI.parseRelay(data, status: (resp as? HTTPURLResponse)?.statusCode ?? 0)
            } catch let e as URLError {
                throw DesignError("The printer's AI relay didn't answer (\(e.localizedDescription)). Is it installed? See tools/ai-relay.")
            }
        }
    }

    /// Asks the relay what it can do.
    func checkRelay(printer: String) async {
        guard let url = Self.relayURL(printer, "/info") else { relayStatus = "Connect to the printer first."; return }
        relayStatus = "Checking…"
        do {
            let (data, _) = try await Self.session.data(from: url)
            let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let claude = j["claude"] as? Bool ?? false, local = j["local"] as? String
            relayStatus = (j["ready"] as? Bool ?? false)
                ? "Ready: " + [claude ? "Claude" : nil, local.map { "local model \($0)" }].compactMap { $0 }.joined(separator: " and ")
                : "The relay is running but has no Claude key or local model set up."
        } catch {
            relayStatus = "No relay on the printer (port 8092). Install it with tools/ai-relay/install.sh."
        }
    }

    static func relayURL(_ address: String, _ path: String) -> URL? {
        var host = address.trimmingCharacters(in: .whitespaces)
        if let r = host.range(of: "://") { host = String(host[r.upperBound...]) }
        host = String(host.prefix { $0 != "/" })
        if host.hasPrefix("[") { host = String(host.prefix { $0 != "]" }) + "]" }
        else if let c = host.firstIndex(of: ":") { host = String(host[..<c]) }
        guard !host.isEmpty else { return nil }
        return URL(string: "http://\(host):8092\(path)")
    }
}
#endif
