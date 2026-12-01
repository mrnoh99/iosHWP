import SwiftUI

/// 다른 문서로 만들기 — a copy of this document becomes a new document in a new tab, and the AI is asked to change the copy as
/// told here. The original is not touched. (The desktop app's "Create another document" window, for HWP only.)
struct GenerateSheet: View {
    let source: DocTab
    let onMake: (String) -> Void
    let onCancel: () -> Void
    @State private var text = ""
    @FocusState private var focus: Bool

    private let examples = ["한 쪽 요약본으로 만들어 줘", "공문서 형식으로 바꿔 줘", "존댓말로 다듬어 줘", "표로 정리해 줘"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("원본", value: source.title)
                    Text("원본은 그대로 두고, 이 문서의 사본을 새 탭에서 열어 AI가 아래 지시대로 고칩니다.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("지시") {
                    TextEditor(text: $text).frame(minHeight: 120).focused($focus)
                    ForEach(examples, id: \.self) { e in
                        Button(e) { text = e }.font(.callout)
                    }
                }
            }
            .navigationTitle("다른 문서로 만들기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("만들기") { onMake(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focus = true }
        }
    }
}
