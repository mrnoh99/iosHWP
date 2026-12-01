import SwiftUI

/// 백업: the originals kept before a document was first overwritten; put one back, take one out (share), or delete it
struct BackupsView: View {
    @State private var items = Backup.items()
    @State private var restoring: Backup.Item?
    @State private var message: String?

    var body: some View {
        List {
            if items.isEmpty {
                Text("백업이 없습니다. 문서를 처음 저장할 때 원본이 자동으로 여기에 보관됩니다.").foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.headline)
                    Text("\(item.date.formatted(date: .abbreviated, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)) · \(item.place)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { Backup.delete(item); items = Backup.items() } label: { Label("지우기", systemImage: "trash") }
                    ShareLink(item: item.url) { Label("내보내기", systemImage: "square.and.arrow.up") }.tint(.gray)
                }
                .swipeActions(edge: .leading) {
                    if item.canRestore { Button { restoring = item } label: { Label("복원", systemImage: "arrow.uturn.backward") }.tint(.blue) }
                }
            }
        }
        .navigationTitle("백업")
        .confirmationDialog("이 백업으로 되돌릴까요?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }), titleVisibility: .visible, presenting: restoring) { item in
            Button("복원") {
                do { try Backup.restore(item); message = "복원했습니다. 열려 있는 문서는 닫았다가 다시 여세요."; items = Backup.items() }
                catch { message = error.localizedDescription }
            }
            Button("취소", role: .cancel) {}
        } message: { item in
            Text("\(item.name)이(가) \(item.date.formatted(date: .abbreviated, time: .shortened))의 내용으로 바뀝니다. 지금 내용도 백업으로 남습니다.")
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("확인") {} }
        .onAppear { items = Backup.items() }
    }
}
