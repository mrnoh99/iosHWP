import SwiftUI
import UniformTypeIdentifiers

/// 설정: where the documents live, the AI connection, 받아쓰기
struct SettingsView: View {
    let onDone: () -> Void
    @State private var info = Storage.info()
    @State private var copy = true
    @State private var busy = false
    @State private var message: String?
    @State private var pickingFolder = false
    @State private var aiOn = AIStore.enabled
    @State private var webOn = AIStore.internetTools

    private var kind: String { (info["kind"] as? String) ?? "local" }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("iCloud Drive", "icloud", "iCloud Drive › iosHWP — 다른 기기와 같은 문서")
                    row("이 기기", "local", "이 기기 › iosHWP — 파일 앱 'iosHWP'")
                    Button { copyAndPick() } label: {
                        HStack { Image(systemName: kind == "custom" ? "checkmark.circle.fill" : "circle").foregroundStyle(kind == "custom" ? .blue : .secondary)
                            VStack(alignment: .leading) { Text("다른 폴더…").foregroundStyle(.primary); Text("파일 앱의 다른 폴더(공급자 앱, 외장 저장소 등)").font(.caption).foregroundStyle(.secondary) } }
                    }
                    Toggle("지금 있는 문서를 새 위치로 복사", isOn: $copy)
                    LabeledContent("지금 위치", value: (info["label"] as? String) ?? "")
                    if (info["icloudAvailable"] as? Bool) != true { Text("iCloud Drive를 쓸 수 없습니다 (로그인하지 않았거나 꺼져 있음).").font(.caption).foregroundStyle(.orange) }
                    if let m = message { Text(m).font(.caption).foregroundStyle(.secondary) }
                } header: { Text("문서 저장 위치") } footer: { Text("위치를 바꾸면 열려 있는 편집기가 다시 열립니다.") }

                Section {
                    Toggle("AI 사용", isOn: $aiOn).onChange(of: aiOn) { AIStore.enabled = $0; changed() }
                    Toggle("AI의 인터넷 도구 사용", isOn: $webOn).disabled(!aiOn).onChange(of: webOn) { AIStore.internetTools = $0; changed() }
                    NavigationLink { AIConnectView() } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("AI 연결")
                            Text(AIStore.hasKey(AIStore.provider) ? "● 연결됨: \(AIProviders.all.first { $0.id == AIStore.provider }?.name ?? AIStore.provider)" : "○ 아직 연결되지 않았습니다")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("AI") } footer: { Text("\"인터넷 도구\"를 켜면 AI가 웹을 검색하고 주소의 내용을 읽을 수 있습니다. 검색어와 읽는 주소가 인터넷으로 나가며, 주소는 열기 전에 확인을 묻습니다. AI는 처음에 꺼져 있습니다. 켜면 편집기에 AI 패널이 나타납니다. 키는 AI를 켰을 때만 편집기로 전달되고, 편집 중인 문서의 내용이 고른 서비스로 보내지기 전에는 서비스마다 한 번 확인을 묻습니다.") }

                Section {
                    NavigationLink("백업 보기 · 복원") { BackupsView() }
                } header: { Text("백업") } footer: { Text("문서를 처음 저장하기 전에 원본이 자동으로 보관됩니다(최근 20개). 열려 있는 문서를 복원했다면 닫았다가 다시 여세요.") }

                Section {
                    NavigationLink("진단 기록 보기") { DiagView() }
                } header: { Text("진단") } footer: { Text("편집기의 오류와 복사·붙이기·Pencil 동작이 기록됩니다. 동작이 이상할 때 내보내기로 보내 주세요.") }

                Section {
                    let info = Bundle.main.infoDictionary
                    LabeledContent("버전", value: "\(info?["CFBundleShortVersionString"] as? String ?? "1.0") (빌드 \(info?["CFBundleVersion"] as? String ?? "1"))")
                } header: { Text("앱 정보") }

                Section("받아쓰기") { Text("편집기 오른쪽 아래의 마이크 버튼을 누르고 말하면, 다시 눌렀을 때 커서 자리에 글이 들어갑니다. 처음에는 마이크와 음성 인식을 허용해 주세요.").font(.callout).foregroundStyle(.secondary) }
            }
            .navigationTitle("설정")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료", action: onDone) } }
            .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { change("custom", parent: url) }
            }
            .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        }
    }

    private func row(_ title: String, _ k: String, _ sub: String) -> some View {
        Button { change(k, parent: nil) } label: {
            HStack { Image(systemName: kind == k ? "checkmark.circle.fill" : "circle").foregroundStyle(kind == k ? .blue : .secondary)
                VStack(alignment: .leading) { Text(title).foregroundStyle(.primary); Text(sub).font(.caption).foregroundStyle(.secondary) } }
        }
    }

    private func copyAndPick() { pickingFolder = true }

    private func change(_ k: String, parent: URL?) {
        busy = true; message = nil
        Storage.set(kind: k, copy: copy, parent: parent) { result in
            DispatchQueue.main.async {
                busy = false
                switch result {
                case .success: info = Storage.info(); message = "바꿨습니다"; NotificationCenter.default.post(name: .storageChanged, object: nil)
                case .failure(let e): message = e.localizedDescription
                }
            }
        }
    }

    private func changed() { NotificationCenter.default.post(name: .aiChanged, object: nil) }
}
