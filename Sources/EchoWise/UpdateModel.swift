import AppKit
import EchoWiseCore
import SwiftUI

/// 检查更新 (menu EchoWise → 检查更新…, or 设置 → 关于).
extension AppModel {
    var updateFolder: URL {
        get { UserDefaults.standard.string(forKey: "updateFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Updater.defaultFolder }
        set { UserDefaults.standard.set(newValue.path, forKey: "updateFolder"); objectWillChange.send() }
    }

    static var bareVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    func checkForUpdate() {
        let folder = updateFolder
        guard FileManager.default.fileExists(atPath: folder.path) else {
            updatePrompt = .info("找不到更新包文件夹", "\(folder.path)\n\n请在 设置 → 关于 里重新选择存放 EchoWise 安装包（EchoWise-x.y.z.dmg）的文件夹。")
            return
        }
        if let p = Updater.check(current: Self.bareVersion, folder: folder) {
            updatePrompt = .available(p)
        } else {
            let newest = Updater.latest(in: folder)?.version.description
            updatePrompt = .info("已是最新版本", "当前版本 v\(Self.bareVersion)" + (newest.map { "，文件夹里最新的安装包是 v\($0)" } ?? "，文件夹里没有找到安装包") + "。")
        }
    }

    func installUpdate(_ p: Updater.Package) {
        if let id = recordingID, meetings.contains(where: { $0.id == id }) {
            updatePrompt = .info("正在录音，暂不更新", "请先结束录音，再检查更新。"); return
        }
        if !busy.isEmpty || batch != nil {
            updatePrompt = .info("有任务正在运行，暂不更新", "请等转录 / 纠错 / 生成纪要完成，或先「中断」，再检查更新。"); return
        }
        let target = Bundle.main.bundleURL
        do {
            try Updater.stageAndScheduleInstall(p, target: target, pid: ProcessInfo.processInfo.processIdentifier)
            NSApp.terminate(nil)   // the installer waits for this, replaces the app and opens the new version
        } catch {
            updatePrompt = .info("更新失败", error.localizedDescription + "\n\n也可以手动双击安装包：\(p.url.path)")
        }
    }
}

enum UpdatePrompt: Identifiable {
    case available(Updater.Package), info(String, String)
    var id: String { switch self { case .available(let p): return "a" + p.version.description; case .info(let t, _): return "i" + t } }
}

struct UpdateAlert: ViewModifier {
    @ObservedObject var model: AppModel
    func body(content: Content) -> some View {
        content.alert(item: $model.updatePrompt) { p in
            switch p {
            case .available(let pkg):
                return Alert(title: Text("发现新版本 v\(pkg.version.description)"),
                             message: Text("当前版本 v\(AppModel.bareVersion)。更新时 EchoWise 会自动退出、替换为新版本并重新打开，会议和设置都会保留。"),
                             primaryButton: .default(Text("更新至 v\(pkg.version.description)")) { model.installUpdate(pkg) },
                             secondaryButton: .cancel(Text("取消升级")))
            case .info(let t, let m):
                return Alert(title: Text(t), message: Text(m), dismissButton: .default(Text("好")))
            }
        }
    }
}

/// 设置 → 关于: the update folder and a 检查更新 button.
struct UpdateSettingsRow: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("检查更新").font(.headline)
            Text("在这个文件夹里查找比当前版本新的 EchoWise-x.y.z.dmg：").font(.caption).foregroundStyle(.secondary)
            Text(model.updateFolder.path).font(.caption).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            HStack {
                Button("检查更新…") { model.checkForUpdate() }
                Button("更换文件夹…") {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    p.directoryURL = model.updateFolder
                    if p.runModal() == .OK, let u = p.url { model.updateFolder = u }
                }
            }
        }
        .padding(14).frame(maxWidth: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
