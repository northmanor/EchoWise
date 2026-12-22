import EchoWiseCore
import SwiftUI

/// 标签 (formerly 参会部门): a list kept in Settings; each meeting picks one (any time, any status); the sidebar can filter by it.
extension AppModel {
    static let departmentsKey = "departments"
    static let defaultDepartments: [String] = []

    var departments: [String] {
        get {
            guard let s = UserDefaults.standard.string(forKey: Self.departmentsKey) else { return Self.defaultDepartments }
            return s.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        }
        set {
            var seen = Set<String>()
            let clean = newValue.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            UserDefaults.standard.set(clean.joined(separator: "\n"), forKey: Self.departmentsKey)
            objectWillChange.send()
        }
    }

    func setDepartment(_ m: Meeting, _ d: String?) { edit(m.id) { $0.department = d } }

    /// Meetings per department (all meetings, archived included), for Settings.
    func departmentCount(_ d: String) -> Int { meetings.filter { $0.department == d }.count }

    /// Rename in the list and on every meeting that uses it.
    func renameDepartment(_ old: String, to new: String) {
        let n = new.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != old else { return }
        departments = departments.map { $0 == old ? n : $0 }
        for m in meetings where m.department == old { edit(m.id) { $0.department = n } }
        if UserDefaults.standard.string(forKey: "departmentFilter") == old { UserDefaults.standard.set(n, forKey: "departmentFilter") }
    }
}

/// Menu items to pick a meeting's department (detail page header and the sidebar right-click menu).
struct DepartmentMenuItems: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    var body: some View {
        let cur = model.meetings.first { $0.id == meeting.id }?.department
        ForEach(model.departments, id: \.self) { d in
            Button { model.setDepartment(meeting, d) } label: {
                if cur == d { Label(d, systemImage: "checkmark") } else { Text(d) }
            }
        }
        if let c = cur, !model.departments.contains(c) { Text("\(c)（已不在列表中）") }
        Divider()
        Button("不指定标签") { model.setDepartment(meeting, nil) }.disabled(cur == nil)
        SettingsLink { Text("编辑标签列表…") }
    }
}

/// Top right of the meeting page.
struct DepartmentBadge: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    var body: some View {
        let d = model.meetings.first { $0.id == meeting.id }?.department
        Menu { DepartmentMenuItems(meeting: meeting) } label: {
            Label(d ?? String(localized: "标签"), systemImage: "bookmark").font(.caption)
                .foregroundStyle(d == nil ? Color.secondary : Color.teal)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help(d.map { String(localized: "标签：\($0)（点击修改）") } ?? String(localized: "给这场会议选一个标签（例如团队、客户、项目阶段），方便以后按标签筛选"))
    }
}

/// 设置 → 纪要默认 → 标签列表.
struct DepartmentSettingsSection: View {
    @EnvironmentObject var model: AppModel
    @State private var newName = ""
    @State private var renaming: String?
    @State private var renameText = ""
    var body: some View {
        Section("标签列表") {
            ForEach(model.departments, id: \.self) { d in
                HStack {
                    Image(systemName: "bookmark").foregroundStyle(.teal)
                    Text(d)
                    Text("\(model.departmentCount(d)) 场").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { renameText = d; renaming = d } label: { Image(systemName: "pencil") }.buttonStyle(.borderless).help("重命名")
                    Button { model.departments = model.departments.filter { $0 != d } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("从列表移除（已选了这个标签的会议保持不变）")
                }
            }
            HStack {
                TextField("新标签名称，回车添加", text: $newName).onSubmit(add)
                Button("添加", action: add).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("在会议详情页右上角或左侧会议右键「标签」里选择，一场会议选一个标签；左侧列表底部可以按标签筛选会议。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert("重命名标签", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("标签名称", text: $renameText)
            Button("保存") { if let o = renaming { model.renameDepartment(o, to: renameText) }; renaming = nil }
            Button("取消", role: .cancel) { renaming = nil }
        } message: { Text("已选了这个标签的会议会一起改名。") }
    }
    private func add() { model.departments = model.departments + [newName]; newName = "" }
}
