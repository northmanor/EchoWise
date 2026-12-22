import AppKit
import EchoWiseCore
import SwiftUI

/// 检查更新 (menu EchoWise → 检查更新…, 设置 → 关于, and once a day at launch).
/// Looks at GitHub Releases first; when GitHub cannot be reached it falls back to a local folder of
/// `EchoWise-x.y.z.dmg` files (default ~/Downloads), so offline / intranet installs still update.
extension AppModel {
    var updateFolder: URL {
        get { UserDefaults.standard.string(forKey: "updateFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Updater.defaultFolder }
        set { UserDefaults.standard.set(newValue.path, forKey: "updateFolder"); objectWillChange.send() }
    }

    /// 自动检查更新 (default on): at most once a day, at launch, silent unless there is a new version.
    var autoCheckUpdates: Bool {
        get { UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoCheckUpdates"); objectWillChange.send() }
    }

    static var bareVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// Called at launch: checks GitHub quietly once a day.
    func autoCheckForUpdateIfDue() {
        guard autoCheckUpdates else { return }
        let last = UserDefaults.standard.double(forKey: "lastUpdateCheck")
        guard Date().timeIntervalSince1970 - last > 20 * 3600 else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)   // let launch, recovery and auto mode settle first
            self?.checkForUpdate(silent: true)
        }
    }

    /// `silent`: only speak up when a newer version exists (the automatic check).
    func checkForUpdate(silent: Bool = false) {
        guard updateProgress == nil else { return }
        let current = Self.bareVersion, folder = updateFolder
        Task { [weak self] in
            do {
                let r = try await Updater.latestRelease()
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
                guard let self else { return }
                if Updater.isNewer(r, than: current) {
                    if silent, UserDefaults.standard.string(forKey: "skippedUpdate") == r.tag { return }
                    self.updatePrompt = .remote(r)
                } else if !silent {
                    self.updatePrompt = .info(String(localized: "已是最新版本"), String(localized: "当前版本 v\(current)，GitHub 上最新的是 v\(r.displayVersion)。"))
                }
            } catch {
                guard let self, !silent else { return }
                // Offline or GitHub blocked: fall back to the local folder.
                if let p = Updater.check(current: current, folder: folder) {
                    self.updatePrompt = .available(p)
                } else {
                    self.updatePrompt = .info(String(localized: "暂时无法检查更新"), error.localizedDescription
                        + "\n\n" + String(localized: "也可以到 https://github.com/\(Updater.repo)/releases 手动下载安装包（EchoWise-x.y.z.dmg），")
                        + String(localized: "放进「\(folder.lastPathComponent)」文件夹后再点「检查更新」，或直接双击安装。"))
                }
            }
        }
    }

    func downloadAndInstall(_ r: Updater.Release) {
        guard canUpdateNow() else { return }
        updateProgress = 0
        Task { [weak self] in
            do {
                let p = try await Updater.download(r) { f in Task { @MainActor in self?.updateProgress = f } }
                self?.updateProgress = nil
                self?.installUpdate(p)
            } catch {
                self?.updateProgress = nil
                self?.updatePrompt = .info(String(localized: "下载新版本失败"), error.localizedDescription
                    + "\n\n" + String(localized: "也可以到 \(r.pageURL.absoluteString) 手动下载。"))
            }
        }
    }

    func skipUpdate(_ r: Updater.Release) { UserDefaults.standard.set(r.tag, forKey: "skippedUpdate") }

    private func canUpdateNow() -> Bool {
        if let id = recordingID, meetings.contains(where: { $0.id == id }) {
            updatePrompt = .info(String(localized: "正在录音，暂不更新"), String(localized: "请先结束录音，再检查更新。")); return false
        }
        if !busy.isEmpty || batch != nil {
            updatePrompt = .info(String(localized: "有任务正在运行，暂不更新"), String(localized: "请等转录 / 纠错 / 生成纪要完成，或先「中断」，再检查更新。")); return false
        }
        return true
    }

    func installUpdate(_ p: Updater.Package) {
        guard canUpdateNow() else { return }
        let target = Bundle.main.bundleURL
        do {
            try Updater.stageAndScheduleInstall(p, target: target, pid: ProcessInfo.processInfo.processIdentifier)
            NSApp.terminate(nil)   // the installer waits for this, replaces the app and opens the new version
        } catch {
            updatePrompt = .info(String(localized: "更新失败"), error.localizedDescription + "\n\n" + String(localized: "也可以手动双击安装包：\(p.url.path)"))
        }
    }
}

enum UpdatePrompt: Identifiable {
    case remote(Updater.Release), available(Updater.Package), info(String, String)
    var id: String {
        switch self {
        case .remote(let r): return "r" + r.tag
        case .available(let p): return "a" + p.version.description
        case .info(let t, _): return "i" + t
        }
    }
}

struct UpdateAlert: ViewModifier {
    @ObservedObject var model: AppModel
    func body(content: Content) -> some View {
        content
            .alert(item: $model.updatePrompt) { p in
                switch p {
                case .remote(let r):
                    let notes = UpdateAlert.summary(r.notes)
                    return Alert(title: Text("发现新版本 v\(r.displayVersion)"),
                                 message: Text(String(localized: "当前版本 v\(AppModel.bareVersion)。") + (notes.isEmpty ? "" : "\n\n\(notes)\n\n")
                                               + String(localized: "EchoWise 会下载新版本（约 \(max(1, r.size / 1_000_000)) MB），然后自动退出、替换并重新打开，会议和设置都会保留。")),
                                 primaryButton: .default(Text("下载并更新")) { model.downloadAndInstall(r) },
                                 secondaryButton: .cancel(Text("以后再说")) { model.skipUpdate(r) })
                case .available(let pkg):
                    return Alert(title: Text("发现新版本 v\(pkg.version.description)"),
                                 message: Text("当前版本 v\(AppModel.bareVersion)。更新时 EchoWise 会自动退出、替换为新版本并重新打开，会议和设置都会保留。"),
                                 primaryButton: .default(Text("更新至 v\(pkg.version.description)")) { model.installUpdate(pkg) },
                                 secondaryButton: .cancel(Text("取消升级")))
                case .info(let t, let m):
                    return Alert(title: Text(t), message: Text(m), dismissButton: .default(Text("好")))
                }
            }
            .overlay(alignment: .bottom) {
                if let f = model.updateProgress {
                    HStack(spacing: 10) {
                        ProgressView(value: f).frame(width: 180)
                        Text("正在下载新版本… \(Int(f * 100))%").font(.callout)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule()).padding(.bottom, 16)
                }
            }
    }

    /// The first few bullet lines of the release notes, for the alert.
    static func summary(_ notes: String) -> String {
        let lines = notes.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }
            .map { "• " + $0.dropFirst(2).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }
        return lines.prefix(5).joined(separator: "\n")
    }
}

/// 设置 → 关于: automatic check toggle, a 检查更新 button and the offline fallback folder.
struct UpdateSettingsRow: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("检查更新").font(.headline)
            Text("从 GitHub（github.com/\(Updater.repo)）检查新版本，一键下载并替换；安装包会校验 SHA-256。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("每天自动检查一次", isOn: Binding(get: { model.autoCheckUpdates }, set: { model.autoCheckUpdates = $0 }))
            HStack {
                Button("检查更新…") { model.checkForUpdate() }.disabled(model.updateProgress != nil)
                Button("打开发布页") { NSWorkspace.shared.open(URL(string: "https://github.com/\(Updater.repo)/releases")!) }
            }
            Divider().padding(.vertical, 2)
            Text("连不上 GitHub 时，在这个文件夹里查找 EchoWise-x.y.z.dmg：").font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(model.updateFolder.path).font(.caption).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Button("更换…") {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    p.directoryURL = model.updateFolder
                    if p.runModal() == .OK, let u = p.url { model.updateFolder = u }
                }.controlSize(.small)
            }
        }
        .padding(14).frame(maxWidth: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
