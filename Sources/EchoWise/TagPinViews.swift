import AppKit
import EchoWiseCore
import SwiftUI

// MARK: - model: tags, pins, folders

extension AppModel {
    private func saveTags() {
        do { try TagStore.save(tags) } catch { errorMessage = String(localized: "标签没能保存：\(error.localizedDescription)") }
    }

    func tags(of m: Meeting) -> [MeetingTag] {
        (m.tags ?? []).compactMap { id in tags.first { $0.id == id } }
    }

    /// 新标签: created (or the existing one with that name) and put on the meeting.
    func createTag(_ name: String, assignTo m: Meeting?) {
        var all = tags
        guard let t = TagStore.create(name, in: &all) else { return }
        if all != tags { tags = all; saveTags() }
        if let m, !(m.tags ?? []).contains(t.id) { edit(m.id) { $0.tags = ($0.tags ?? []) + [t.id] } }
    }

    func toggleTag(_ t: MeetingTag, on m: Meeting) {
        edit(m.id) { x in
            var ids = x.tags ?? []
            if let i = ids.firstIndex(of: t.id) { ids.remove(at: i) } else { ids.append(t.id) }
            x.tags = ids.isEmpty ? nil : ids
        }
    }

    func renameTag(_ t: MeetingTag, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = tags.firstIndex(where: { $0.id == t.id }) else { return }
        tags[i].name = String(n.prefix(30)); saveTags()
    }

    func recolorTag(_ t: MeetingTag, _ color: String) {
        guard let i = tags.firstIndex(where: { $0.id == t.id }) else { return }
        tags[i].color = color; saveTags()
    }

    /// Removes the tag from every meeting too.
    func deleteTag(_ t: MeetingTag) {
        tags.removeAll { $0.id == t.id }; saveTags()
        for m in meetings where (m.tags ?? []).contains(t.id) {
            edit(m.id) { x in x.tags = (x.tags ?? []).filter { $0 != t.id }; if x.tags?.isEmpty == true { x.tags = nil } }
        }
    }

    var pinLimit: Int { max(1, UserDefaults.standard.object(forKey: "pinLimit") as? Int ?? PinRules.defaultLimit) }
    var pinnedMeetings: [Meeting] { PinRules.pinned(visibleMeetings) }

    func pin(_ m: Meeting) {
        if let why = PinRules.refusal(pinnedCount: pinnedMeetings.count, limit: pinLimit) { errorMessage = why; return }
        edit(m.id) { $0.pinnedAt = Date() }
    }

    func unpin(_ m: Meeting) { edit(m.id) { $0.pinnedAt = nil } }

    /// `<project>/00会议纪要/<日期-主题>/`, where the meeting's transcripts and notes are published.
    func notesFolder(_ m: Meeting) -> URL? { m.outputDir }

    func copyFolderPath(_ m: Meeting) {
        guard let u = notesFolder(m) else { errorMessage = String(localized: "这场会议还没有所属项目，没有会议文件夹。"); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(u.path, forType: .string)
    }

    func openNotesFolder(_ m: Meeting) {
        guard let u = notesFolder(m) else { errorMessage = String(localized: "这场会议还没有所属项目，没有会议文件夹。"); return }
        guard FileManager.default.fileExists(atPath: u.path) else {
            errorMessage = String(localized: "会议纪要文件夹还没有创建：转录完成后才会生成。\n\(u.path)"); return
        }
        NSWorkspace.shared.open(u)
    }
}

// MARK: - views

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt64(s, radix: 16) ?? 0x57606a
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

/// A tag as a small coloured pill (white text on the tag colour).
struct TagChip: View {
    let tag: MeetingTag
    var small = false
    var body: some View {
        Text(tag.name).font(small ? .caption2.weight(.medium) : .caption.weight(.medium)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, small ? 5 : 7).padding(.vertical, small ? 1 : 2)
            .frame(maxWidth: small ? 52 : nil)
            .background(Capsule().fill(Color(hex: tag.color)))
    }
}

/// 分配标签: Click a tag to add it to the meeting, click again to remove it;
/// type in 「新标签…」 and press Enter to create one (it gets its own colour). Click a colour square to recolour;
/// right-click a tag to rename or delete it.
struct TagAssignSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let meeting: Meeting
    @State private var newName = ""
    @State private var filter = ""
    @State private var palette: String?
    @State private var renaming: MeetingTag?
    @State private var renameText = ""
    @State private var deleting: MeetingTag?
    @FocusState private var newFocused: Bool

    private var m: Meeting { model.meetings.first { $0.id == meeting.id } ?? meeting }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("分配标签").font(.title3.bold())
                    Text(m.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(14)
            Divider()
            if model.tags.isEmpty {
                Text("还没有标签。在下面输入名字，按回车新建。").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if model.tags.count > 8 {
                    TextField("筛选标签", text: $filter).textFieldStyle(.roundedBorder).padding(.horizontal, 14).padding(.top, 10)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.tags.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { t in row(t) }
                    }.padding(10)
                }
            }
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "plus.circle").foregroundStyle(.secondary)
                TextField("新标签…（回车新建并分配）", text: $newName)
                    .textFieldStyle(.plain).focused($newFocused)
                    .onSubmit { model.createTag(newName, assignTo: m); newName = ""; newFocused = true }
            }.padding(14)
        }
        .frame(width: 400, height: 460)
        .onAppear { newFocused = model.tags.isEmpty }
        .alert("重命名标签", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("标签名", text: $renameText)
            Button("保存") { if let t = renaming { model.renameTag(t, to: renameText) }; renaming = nil }
            Button("取消", role: .cancel) { renaming = nil }
        } message: { Text("所有用了这个标签的会议都会显示新名字。") }
        .confirmationDialog("删除标签「\(deleting?.name ?? "")」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) { if let t = deleting { model.deleteTag(t) }; deleting = nil }
            Button("取消", role: .cancel) { deleting = nil }
        } message: { Text("会从所有会议上移除这个标签，会议本身不受影响。") }
    }

    private func row(_ t: MeetingTag) -> some View {
        let on = (m.tags ?? []).contains(t.id)
        let count = model.meetings.filter { ($0.tags ?? []).contains(t.id) }.count
        return HStack(spacing: 10) {
            Button { palette = palette == t.id ? nil : t.id } label: {
                RoundedRectangle(cornerRadius: 4).fill(Color(hex: t.color)).frame(width: 16, height: 16)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.2)))
            }
            .buttonStyle(.plain).help("换颜色")
            .popover(isPresented: Binding(get: { palette == t.id }, set: { if !$0 { palette = nil } }), arrowEdge: .bottom) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 6), count: 6), spacing: 6) {
                    ForEach(TagStore.palette, id: \.self) { c in
                        Button { model.recolorTag(t, c); palette = nil } label: {
                            RoundedRectangle(cornerRadius: 4).fill(Color(hex: c)).frame(width: 22, height: 22)
                                .overlay { if c.lowercased() == t.color.lowercased() { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) } }
                        }.buttonStyle(.plain)
                    }
                }.padding(10)
            }
            TagChip(tag: t)
            Text("\(count) 场").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if on { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold) }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.10) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { model.toggleTag(t, on: m) }
        .contextMenu {
            Button("重命名…") { renameText = t.name; renaming = t }
            Button("删除标签…", role: .destructive) { deleting = t }
        }
        .help(on ? "点一下从这场会议移除" : "点一下分配给这场会议")
    }
}

/// Top right of the meeting page: its tags, and a button to change them.
struct MeetingTagsBar: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    @State private var showSheet = false
    var body: some View {
        let ts = model.tags(of: meeting)
        HStack(spacing: 4) {
            ForEach(ts.prefix(4)) { t in TagChip(tag: t) }
            if ts.count > 4 { Text("+\(ts.count - 4)").font(.caption).foregroundStyle(.secondary) }
            Button { showSheet = true } label: { Image(systemName: ts.isEmpty ? "tag" : "tag.fill") }
                .buttonStyle(.borderless).help(ts.isEmpty ? String(localized: "分配标签") : String(localized: "标签：\(ts.map(\.name).joined(separator: "、"))（点击修改）"))
        }
        .contentShape(Rectangle())
        .onTapGesture { showSheet = true }
        .sheet(isPresented: $showSheet) { TagAssignSheet(meeting: meeting).environmentObject(model) }
    }
}
