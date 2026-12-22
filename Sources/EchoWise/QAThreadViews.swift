import AppKit
import EchoWiseCore
import SwiftUI
import UniformTypeIdentifiers

/// Under an answer that changed the notes: what was updated, what could not be found, and 撤销.
struct NoteChangeList: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    let item: QAItem
    let changes: [QANoteChange]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(changes, id: \.self) { c in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if c.undone == true {
                        Label("已撤销对「\(c.kind.uiKindName)」的修改", systemImage: "arrow.uturn.backward.circle").foregroundStyle(.secondary)
                    } else if c.applied > 0 {
                        Label(c.failed.isEmpty ? String(localized: "已更新「\(c.kind.uiKindName)」\(c.applied) 处") : String(localized: "已更新「\(c.kind.uiKindName)」\(c.applied) 处，另有 \(c.failed.count) 处没找到原文"),
                              systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Button("撤销") { model.undoQAChange(meeting, item: item, change: c) }.buttonStyle(.link)
                    } else {
                        Label("「\(c.kind.uiKindName)」没有改动：纪要里没找到要改的原文", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.callout)
                .help(c.failed.isEmpty ? "" : String(localized: "没找到的原文：\n\(c.failed.joined(separator: "\n"))"))
            }
            if changes.contains(where: { $0.applied > 0 && $0.undone != true }) {
                Text("切到对应的纪要标签就能看到修改后的内容；翻译版会在下次切换语言时重新生成。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.green.opacity(0.08)))
    }
}
