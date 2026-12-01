import SwiftUI

/// 진단: what the editor page reports (its errors and warnings, and the app's own notes on copy, paste, Pencil and long
/// press), kept in memory (the last 400 lines). An iPad shows no web console; this is what to read when something does not work.
final class DiagLog: ObservableObject {
    static let shared = DiagLog()
    @Published private(set) var lines: [String] = []
    private let formatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    func add(_ text: String) {
        let line = formatter.string(from: Date()) + "  " + text
        let apply = {
            if let last = self.lines.last, last.dropFirst(10) == line.dropFirst(10) { return }   // the same line again: once
            self.lines.append(line)
            if self.lines.count > 400 { self.lines.removeFirst(self.lines.count - 400) }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }
    func clear() { lines.removeAll() }
    var text: String { lines.joined(separator: "\n") }
}

struct DiagView: View {
    @ObservedObject private var log = DiagLog.shared
    @State private var notice: String?

    var body: some View {
        List {
            if log.lines.isEmpty {
                Text("기록이 없습니다. 편집기에서 복사·붙이기·Pencil을 써 본 뒤 여기를 보세요.").foregroundStyle(.secondary)
            } else {
                Text("줄을 누르면 그 줄이, 위의 \"전체 복사\"를 누르면 전부 복사됩니다.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(log.lines.enumerated()), id: \.offset) { _, line in
                Button { copy(line, "한 줄을 복사했습니다") } label: {
                    Text(line).font(.system(.caption, design: .monospaced)).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .navigationTitle("진단")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("전체 복사") { copy(log.text, "기록 \(log.lines.count)줄을 복사했습니다") }.disabled(log.lines.isEmpty)
                Button("지우기") { log.clear() }.disabled(log.lines.isEmpty)
            }
        }
        .overlay(alignment: .bottom) {
            if let n = notice {
                Text(n).font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule()).padding(.bottom, 24).transition(.opacity)
            }
        }
        .animation(.default, value: notice)
    }

    private func copy(_ text: String, _ message: String) {
        UIPasteboard.general.string = text
        notice = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if notice == message { notice = nil } }
    }
}
