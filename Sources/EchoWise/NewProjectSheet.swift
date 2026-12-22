import SwiftUI
import AppKit
import EchoWiseCore

/// 新建项目: a name + a local folder. By default a sub-folder named after the project is created inside it.
struct NewProjectSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var parent: URL?
    @State private var subfolder = false
    @State private var error: String?

    private var target: URL? {
        parent.map { ProjectSetup.target(name: name.isEmpty ? String(localized: "项目名称") : name, parent: $0, subfolder: subfolder) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新建项目").font(.title2.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("项目名称").font(.headline)
                TextField("如：新能源汽车季度复盘", text: $name).textFieldStyle(.roundedBorder).font(.title3)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("本地文件夹").font(.headline)
                HStack {
                    Text(parent?.path ?? String(localized: "还没有选择")).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(parent == nil ? .secondary : .primary)
                    Spacer()
                    Button("选择文件夹…") { choose() }
                }
                Toggle("在所选文件夹里新建一个以项目名称命名的子文件夹", isOn: $subfolder)
                if let t = target {
                    Text("项目位置：\(t.path)").font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Text("会议的转录稿和纪要会保存在项目里的「\(Meeting.projectNotesDir)」文件夹下。").font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("创建") { create() }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || parent == nil)
            }
        }
        .padding(24).frame(width: 560)
    }

    private func choose() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = String(localized: "选择")
        if p.runModal() == .OK, let u = p.url { parent = u; error = nil }
    }

    private func create() {
        do {
            try model.createProject(name: name, parent: parent, subfolder: subfolder)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Confirmation for 移动到项目 (moving takes the meeting's files out of the original project).
struct MoveConfirmation: ViewModifier {
    @ObservedObject var model: AppModel

    private var title: String {
        guard let r = model.moveRequest else { return "" }
        return String(localized: "把「\(r.meeting.title)」移动到「\(model.projectName(r.project))」？")
    }
    private var shown: Binding<Bool> {
        Binding(get: { model.moveRequest != nil }, set: { if !$0 { model.moveRequest = nil } })
    }

    func body(content: Content) -> some View {
        content.confirmationDialog(title, isPresented: shown, titleVisibility: .visible, presenting: model.moveRequest) { r in
            Button("移动") { model.relocate(r.meeting, to: r.project, copy: false); model.moveRequest = nil }
            Button("改为复制（原项目保留）") { model.relocate(r.meeting, to: r.project, copy: true); model.moveRequest = nil }
            Button("取消", role: .cancel) { model.moveRequest = nil }
        } message: { _ in
            Text("这场会议在原项目「\(Meeting.projectNotesDir)」下的文件夹（转录稿、纠错稿、纪要、译文、问答记录）会按相同结构整体移到新项目，原项目里不再保留这场会议的任何文件。")
        }
    }
}
