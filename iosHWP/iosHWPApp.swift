import SwiftUI
import UniformTypeIdentifiers

@main
struct IosHWPApp: App {
    @StateObject private var library = Library()
    @StateObject private var workspace = Workspace()

    var body: some Scene {
        WindowGroup {
            RootView(workspace: workspace)
                .environmentObject(library)
                .task { Storage.setup { library.reload(); workspace.restore() } }   // tabs come back once the documents folder is settled
                .onOpenURL { url in
                    // "Open in iosHWP" from Files, Mail, …: opened where it is (no copy)
                    if url.isFileURL, let p = library.openFile(url) { workspace.open(path: p) }
                }
        }
    }
}

/// the tab strip on top; below it the home screen or the editor of the selected tab. The editors of the other tabs stay
/// alive behind it (a document's page keeps its state while another tab shows).
struct RootView: View {
    @EnvironmentObject var library: Library
    @ObservedObject var workspace: Workspace
    @State private var closing: DocTab?
    @State private var generating: DocTab?
    @State private var notice: String?

    var body: some View {
        VStack(spacing: 0) {
            TabBar(workspace: workspace) { closing = $0 }
            ZStack {
                HomeView(workspace: workspace)
                    .opacity(workspace.selected == nil ? 1 : 0).allowsHitTesting(workspace.selected == nil).zIndex(workspace.selected == nil ? 1 : 0)
                ForEach(workspace.tabs) { tab in
                    let on = workspace.selected == tab.id
                    HwpScreen(open: tab.path, prompt: tab.prompt, onGenerate: { startGenerate(tab) }) { workspace.showHome() }
                        .ignoresSafeArea(.container, edges: .bottom)
                        .opacity(on ? 1 : 0).allowsHitTesting(on).zIndex(on ? 1 : 0)
                        .accessibilityHidden(!on)
                }
            }
        }
        .sheet(item: $generating) { tab in
            GenerateSheet(source: tab, onMake: { make(from: tab, instruction: $0) }, onCancel: { generating = nil })
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("확인") {} }
        .confirmationDialog("탭을 닫을까요?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }), titleVisibility: .visible, presenting: closing) { tab in
            Button("닫기", role: .destructive) { workspace.close(tab); library.reload() }
            Button("취소", role: .cancel) {}
        } message: { tab in
            Text("\(tab.title) — 저장하지 않은 변경은 사라질 수 있습니다. 먼저 편집기에서 저장하세요.")
        }
    }

    /// the editor's chip "다른 문서로 만들기"
    private func startGenerate(_ tab: DocTab) {
        guard tab.path != nil else { notice = "새 문서는 먼저 저장하세요 (파일 › 저장). 저장한 문서를 바탕으로 만듭니다."; return }
        guard AIStore.enabled else { notice = "AI가 꺼져 있습니다. 설정 › AI에서 \"AI 사용\"을 켜세요."; return }
        guard AIStore.hasKey(AIStore.provider) else { notice = "AI가 연결되지 않았습니다. 설정 › AI › AI 연결에서 키를 넣으세요."; return }
        generating = tab
    }

    private func make(from tab: DocTab, instruction: String) {
        guard let path = tab.path else { return }
        guard let copy = library.duplicate(path: path) else { generating = nil; notice = "문서의 사본을 만들지 못했습니다."; return }
        generating = nil
        let prompt = "이 문서는 원본 '\(tab.title)'의 사본입니다. 아래 지시에 따라 이 문서의 내용을 고쳐 새 문서로 완성해 주세요. 원본의 서식과 구조는 가능한 한 유지하고, 지시와 관계없는 부분은 바꾸지 마세요.\n\n지시: " + instruction
        workspace.open(path: copy, prompt: prompt)
    }
}
