import SwiftUI

/// AI 연결 — the screen of AllEditor's settings (shim/home/home.ts `renderAiConnect`): which service, its key and model,
/// "키 만들기", "연결 확인", "이 AI로 연결".
struct AIConnectView: View {
    private struct Card { let id: String; let name: String; let sub: String; let keyURL: String; var free = false }
    private let cards: [Card] = [
        Card(id: "gemini", name: "Google Gemini", sub: "무료 키로 시작할 수 있습니다 (하루 한도 있음)", keyURL: "https://aistudio.google.com/apikey", free: true),
        Card(id: "openai", name: "ChatGPT (OpenAI API)", sub: "OpenAI API 키 — 쓴 만큼 요금이 나갑니다", keyURL: "https://platform.openai.com/api-keys"),
        Card(id: "anthropic", name: "Claude (Anthropic API)", sub: "Anthropic API 키 — 쓴 만큼 요금이 나갑니다", keyURL: "https://console.anthropic.com/settings/keys"),
        Card(id: "baze", name: "BAZE Gateway (factchat-cloud)", sub: "키 하나로 Claude·GPT·Gemini 등 — 쓴 만큼 크레딧 차감", keyURL: "https://docs.mindlogic.ai"),
        Card(id: "openrouter", name: "OpenRouter", sub: "여러 회사 모델을 키 하나로, 무료 모델도 있습니다", keyURL: "https://openrouter.ai/keys", free: true),
    ]
    private let bazeModels = ["claude-sonnet-5", "claude-opus-5", "claude-fable-5-1", "claude-fable-5", "gpt-5.6-luna", "gpt-5.6-terra", "gpt-5.6-sol", "gpt-5.5"]

    @Environment(\.openURL) private var openURL
    @State private var selected = AIStore.provider
    @State private var key = ""
    @State private var model = ""
    @State private var message: String?
    @State private var found: [String] = []
    @State private var checking = false
    @State private var refresh = 0     // the stored setting changed: redraw

    private var cardIDs: [String] { cards.map { $0.id } }
    private var others: [(id: String, name: String, model: String)] { AIProviders.all.filter { !cardIDs.contains($0.id) } }
    private func meta(_ id: String) -> (id: String, name: String, model: String)? { AIProviders.all.first { $0.id == id } }
    private func label(_ id: String) -> String { cards.first { $0.id == id }?.name ?? meta(id)?.name ?? id }
    private var card: Card? { cards.first { $0.id == selected } }
    private var hasKey: Bool { _ = refresh; return AIStore.hasKey(selected) }

    var body: some View {
        Form {
            Section {
                let cur = AIStore.provider
                let on = AIStore.hasKey(cur)
                Text(on ? "● 연결됨: \(label(cur)) · \(AIStore.model(cur).isEmpty ? (meta(cur)?.model ?? "") : AIStore.model(cur))"
                        : "○ 아직 연결되지 않았습니다. 아래에서 하나를 골라 키를 넣으세요.")
                    .foregroundStyle(on ? .green : .secondary)
                    .id(refresh)
            }

            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                    ForEach(cards, id: \.id) { c in providerButton(title: c.name, sub: c.sub, on: selected == c.id, current: AIStore.provider == c.id && AIStore.hasKey(c.id)) { select(c.id) } }
                    providerButton(title: "다른 제공자", sub: "DeepSeek, Mistral, xAI …", on: !cardIDs.contains(selected), current: false) {
                        if cardIDs.contains(selected) { select(others.first?.id ?? "gemini") }
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            } header: { Text("서비스") }

            Section {
                if !cardIDs.contains(selected) {
                    Picker("제공자", selection: Binding(get: { selected }, set: { select($0) })) { ForEach(others, id: \.id) { Text($0.name).tag($0.id) } }
                }
                SecureField(hasKey && key.isEmpty ? "저장된 키가 있습니다 — 바꾸려면 새 키 입력" : "API 키", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    TextField("모델 (비우면 기본)", text: $model).textInputAutocapitalization(.never).autocorrectionDisabled()
                    let choices = suggestions
                    if !choices.isEmpty {
                        Menu { ForEach(choices, id: \.self) { m in Button(m) { model = m } } } label: { Image(systemName: "list.bullet") }
                    }
                }
                HStack {
                    if let c = card, let u = URL(string: c.keyURL) { Button("키 만들기 ↗") { openURL(u) } }
                    Spacer()
                    Button(checking ? "확인하는 중…" : "연결 확인") { Task { await check() } }.disabled(checking)
                }
                Button { connect() } label: { Text("이 AI로 연결").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                if let m = message { Text(m).font(.callout).foregroundStyle(m.hasPrefix("✕") ? .red : .secondary) }
                if hasKey { Button("저장된 키 지우기", role: .destructive) { AIStore.setApiKey(selected, ""); key = ""; message = nil; changed() } }
            } header: { Text(label(selected)) } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if card?.free == true { Text("무료로 쓰는 동안 보낸 내용은 그 회사의 AI 개선에 쓰일 수 있습니다. 개인정보가 담긴 문서는 주의하세요.") }
                    Text("이 설정은 앱 전체에 하나입니다. 키는 이 기기의 키체인에 저장되고, AI 요청은 이 기기에서 그 회사로 바로 갑니다. AI는 설정에서 \"AI 사용\"을 켠 경우에만 편집기에 나타납니다.")
                }
            }
        }
        .navigationTitle("AI 연결")
        .onAppear { select(AIStore.provider) }
    }

    private var suggestions: [String] {
        var out = found
        if selected == "baze" { out += bazeModels }
        if let d = meta(selected)?.model, !d.isEmpty { out.append(d) }
        var seen = Set<String>(); return out.filter { seen.insert($0).inserted }
    }

    private func providerButton(title: String, sub: String, on: Bool, current: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(sub).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading).padding(10)
            .background(on ? Color.accentColor.opacity(0.12) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Color.accentColor : (current ? Color.green : .clear), lineWidth: 1.5))
        }.buttonStyle(.plain)
    }

    private func select(_ id: String) {
        selected = id; key = ""; message = nil; found = []
        model = AIStore.model(id).isEmpty ? (meta(id)?.model ?? "") : AIStore.model(id)
    }

    private func connect() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty && !AIStore.hasKey(selected) { message = "✕ 키를 먼저 넣으세요."; return }
        AIStore.provider = selected
        AIStore.setModel(selected, model.trimmingCharacters(in: .whitespaces))
        if !k.isEmpty { AIStore.setApiKey(selected, k) }
        key = ""; message = "✓ 저장했습니다."
        changed()
    }

    private func changed() { refresh += 1; NotificationCenter.default.post(name: .aiChanged, object: nil) }

    @MainActor private func check() async {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { message = hasKey ? "저장된 키는 화면에 다시 보이지 않습니다. 확인하려면 키를 다시 넣으세요." : "✕ 키를 먼저 넣으세요."; return }
        checking = true; message = "확인하는 중…"
        let r = await AIKeyCheck.run(selected, key: k)
        checking = false
        if let e = r.error { message = "✕ " + e; return }
        if r.unsupported { message = "이 제공자는 연결 확인을 지원하지 않습니다. 연결한 뒤 AI 패널에서 확인하세요."; return }
        found = r.models
        message = "✓ 키가 맞습니다." + (r.models.isEmpty ? "" : " 모델 \(r.models.count)개 — 모델 칸의 목록에서 고르세요.")
    }
}

/// a cheap request that only succeeds with a valid key (AllEditor's `checkKey`)
enum AIKeyCheck {
    static let bazeBase = AIProviders.bazeBaseURL

    static func run(_ id: String, key: String) async -> (error: String?, models: [String], unsupported: Bool) {
        var req: URLRequest
        func bearer(_ url: String) -> URLRequest { var r = URLRequest(url: URL(string: url)!); r.setValue("Bearer \(key)", forHTTPHeaderField: "authorization"); return r }
        switch id {
        case "gemini":
            let q = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
            req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?key=\(q)")!)
        case "anthropic":
            req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
            req.setValue(key, forHTTPHeaderField: "x-api-key"); req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case "openrouter": req = bearer("https://openrouter.ai/api/v1/key")
        case "openai": req = bearer("https://api.openai.com/v1/models")
        case "baze": req = bearer(bazeBase + "/models/")
        default: return (nil, [], true)
        }
        req.timeoutInterval = 20
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(code) {
                var models: [String] = []
                if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    for m in (j["data"] as? [Any]) ?? (j["models"] as? [Any]) ?? [] {
                        if let s = m as? String { models.append(s) }
                        else if let d = m as? [String: Any], let mid = (d["id"] as? String) ?? (d["name"] as? String) { models.append(mid.hasPrefix("models/") ? String(mid.dropFirst(7)) : mid) }
                    }
                }
                return (nil, models, false)
            }
            if [400, 401, 403].contains(code) { return ("키가 맞지 않습니다 (HTTP \(code))", [], false) }
            return ("HTTP \(code)", [], false)
        } catch { return ("네트워크 오류: " + error.localizedDescription, [], false) }
    }
}
