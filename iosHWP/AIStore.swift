import Foundation
import Security

// AI: the app's one AI setting. The editors call the AI services from the web view with the person's own key, so the
// app keeps the keys (in the Keychain, never in a file), and hands them to the page when it starts as the
// `ai-settings.json` the editors read (AEAi.export, built in the page's memory only, as in AllEditor).

enum AIProviders {
    /// the services the editors can use: (id, name, the model offered first)
    static let all: [(id: String, name: String, model: String)] = [
        ("gemini", "Google Gemini", "gemini-2.5-flash"), ("openai", "OpenAI", "gpt-4.1-mini"), ("anthropic", "Anthropic Claude", "claude-sonnet-4-5"),
        ("openrouter", "OpenRouter", ""), ("deepseek", "DeepSeek", "deepseek-chat"), ("xai", "xAI Grok", ""), ("mistral", "Mistral", ""),
        ("kimi", "Kimi", ""), ("glm", "GLM", ""), ("qwen", "Qwen", ""), ("upstage", "Upstage Solar", ""), ("exaone", "EXAONE", ""), ("baze", "BAZE", ""),
    ]
    static let bazeBaseURL = "https://factchat-cloud.mindlogic.ai/v1/gateway"
}

enum AIStore {
    private static let service = "iosHWP.ai"
    private static let defaults = UserDefaults.standard

    /// AI is off until the person turns it on (the same default as ieumoffice's mobile app). While off, `export` gives
    /// the page no key and the editor's AI panel is hidden (AIGuard).
    static var enabled: Bool {
        get { defaults.bool(forKey: "ai.enabled") }
        set { defaults.set(newValue, forKey: "ai.enabled") }
    }

    /// the AI may search the web and read pages (off until the person turns it on; asked once per address)
    static var internetTools: Bool {
        get { defaults.bool(forKey: "ai.internetTools") }
        set { defaults.set(newValue, forKey: "ai.internetTools") }
    }

    static var provider: String {
        get { defaults.string(forKey: "ai.provider") ?? "gemini" }
        set { defaults.set(newValue, forKey: "ai.provider") }
    }
    static func model(_ id: String) -> String { defaults.string(forKey: "ai.model.\(id)") ?? "" }
    static func setModel(_ id: String, _ m: String) { defaults.set(m, forKey: "ai.model.\(id)") }

    static func apiKey(_ id: String) -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
    static func setApiKey(_ id: String, _ key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
        SecItemDelete(base as CFDictionary)
        guard !key.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
    static func hasKey(_ id: String) -> Bool { !apiKey(id).isEmpty }

    /// AEAi.get: what the settings show (no keys). Same shape as AllEditor's office.rs (`AiSnapshot` in native-files.ts):
    /// `configuredProviders` is {id: {hasKey, models}}.
    static func snapshot() -> [String: Any] {
        var models: [String: String] = [:], configured: [String: Any] = [:]
        for p in AIProviders.all {
            models[p.id] = model(p.id)
            configured[p.id] = ["hasKey": hasKey(p.id), "models": [String]()] as [String: Any]
        }
        return ["selectedProvider": provider, "modelByProvider": models, "configuredProviders": configured,
                "chatgptVisible": false, "subscriptionNoticeVersion": 0]
    }

    /// AEAi.set: `apiKey` absent keeps the stored key, an empty string removes it
    static func set(_ args: [String: Any]) throws -> [String: Any] {
        guard let id = args["provider"] as? String, AIProviders.all.contains(where: { $0.id == id }) else { throw NSError(domain: "iosHWP", code: 1, userInfo: [NSLocalizedDescriptionKey: "provider missing"]) }
        provider = id
        if let m = (args["model"] as? String)?.trimmingCharacters(in: .whitespaces), !m.isEmpty { setModel(id, m) }
        if let k = (args["apiKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) { setApiKey(id, k) }
        return snapshot()
    }

    /// AEAi.export: the keys and models as the editors' ai-settings.json wants them
    static func export() -> [String: Any] {
        guard enabled else { return ["provider": "gemini", "providers": [String: Any]()] }
        var providers: [String: Any] = [:]
        for p in AIProviders.all {
            let key = apiKey(p.id), m = model(p.id)
            if key.isEmpty && m.isEmpty { continue }
            if p.id == "baze" { providers["custom"] = ["apiKey": key, "model": m, "baseUrl": AIProviders.bazeBaseURL]; continue }
            providers[p.id] = ["apiKey": key, "model": m]
        }
        let selected = provider == "baze" ? "custom" : provider
        // a selection without a key falls to the first provider that has one, else Gemini (the panel then asks for the key)
        func has(_ id: String) -> Bool { ((providers[id] as? [String: Any])?["apiKey"] as? String).map { !$0.isEmpty } ?? false }
        let chosen = has(selected) ? selected : (AIProviders.all.map { $0.id == "baze" ? "custom" : $0.id }.first(where: has) ?? "gemini")
        return ["provider": chosen, "providers": providers]
    }
}
