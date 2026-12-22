import Foundation

/// 检查更新: look for a newer `EchoWise-<x.y.z>.dmg` in a local folder (default: the project's `app/dist`),
/// then install it over the running copy and restart.
public enum Updater {
    public struct Version: Comparable, CustomStringConvertible, Sendable {
        public var parts: [Int]
        public init?(_ s: String) {
            let t = s.hasPrefix("v") ? String(s.dropFirst()) : s
            let p = t.split(separator: ".").map { Int($0) }
            guard (1...4).contains(p.count), p.allSatisfy({ $0 != nil }) else { return nil }
            parts = p.compactMap { $0 }
        }
        public static func < (a: Version, b: Version) -> Bool {
            for i in 0..<max(a.parts.count, b.parts.count) {
                let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
                if x != y { return x < y }
            }
            return false
        }
        public var description: String { parts.map(String.init).joined(separator: ".") }
    }

    public struct Package: Sendable { public var version: Version; public var url: URL }

    public static let defaultFolder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Downloads", isDirectory: true)

    /// The highest-versioned `EchoWise-x.y.z.dmg` in `folder`, nil when there is none.
    public static func latest(in folder: URL) -> Package? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { n -> Package? in
            guard n.hasPrefix("EchoWise-"), n.lowercased().hasSuffix(".dmg"),
                  let v = Version(String(n.dropFirst("EchoWise-".count).dropLast(4))) else { return nil }
            return Package(version: v, url: folder.appendingPathComponent(n))
        }.max { $0.version < $1.version }
    }

    /// Newer than `current`? Returns the package to offer.
    public static func check(current: String, folder: URL) -> Package? {
        guard let cur = Version(current), let p = latest(in: folder), cur < p.version else { return nil }
        return p
    }

    public enum InstallError: LocalizedError {
        case mount(String), noApp
        public var errorDescription: String? {
            switch self {
            case .mount(let s): return "无法打开安装包：\(s)"
            case .noApp: return "安装包里没有找到 EchoWise.app"
            }
        }
    }

    /// Copy the new app out of the DMG into a staging folder, then hand over to a small script that waits for
    /// this process to quit, replaces `target` (normally /Applications/EchoWise.app) and opens the new version.
    /// The caller quits the app right after this returns.
    public static func stageAndScheduleInstall(_ p: Package, target: URL, pid: Int32, relaunch: Bool = true) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("echowise-update-\(p.version)", isDirectory: true)
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let mount = work.appendingPathComponent("mnt", isDirectory: true)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", p.url.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        let src = mount.appendingPathComponent("EchoWise.app")
        guard fm.fileExists(atPath: src.path) else { throw InstallError.noApp }
        let staged = work.appendingPathComponent("EchoWise.app")
        try run("/usr/bin/ditto", [src.path, staged.path])
        // Replace only after EchoWise has quit (it has finalized any recording by then); keep the old copy until the new
        // one is in place, and put it back if the copy fails. Every step is logged; if macOS refuses the replacement
        // (e.g. 「App 管理」 privacy protection), the DMG is opened in Finder and the reason is left for the next launch.
        let log = Self.logURL, failed = Self.failureURL
        try? fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: failed)
        let script = """
        #!/bin/sh
        exec >>\(sh(log.path)) 2>&1
        echo "== $(date '+%F %T') 更新到 v\(p.version)（等待进程 \(pid) 退出）"
        T=\(sh(target.path)); OLD="$T.old-update"; NEW=\(sh(staged.path)); FAILED=\(sh(failed.path)); DMG=\(sh(p.url.path))
        fail() { echo "失败：$1"; printf '%s' "$1" > "$FAILED"; [ -d "$T" ] || mv "$OLD" "$T"; \(relaunch ? "/usr/bin/open \"$DMG\"; /usr/bin/open \"$T\"; " : "")exit 1; }
        i=0
        while kill -0 \(pid) 2>/dev/null; do sleep 0.5; i=$((i+1)); [ $i -gt 240 ] && fail "等了 2 分钟 EchoWise 仍未退出"; done
        rm -rf "$OLD"
        if [ -d "$T" ]; then mv "$T" "$OLD" || fail "macOS 不允许替换 $T（可能需要在 系统设置 → 隐私与安全性 → App 管理 里允许 EchoWise）"; fi
        if /usr/bin/ditto "$NEW" "$T"; then rm -rf "$OLD"; else rm -rf "$T"; mv "$OLD" "$T"; fail "复制新版本失败"; fi
        echo "完成：$(/usr/bin/defaults read "$T/Contents/Info.plist" CFBundleShortVersionString)"
        \(relaunch ? "/usr/bin/open \"$T\"" : ":")
        rm -rf \(sh(work.path))
        """
        let sp = work.appendingPathComponent("install.sh")
        try script.write(to: sp, atomically: true, encoding: .utf8)
        // Detach: the installer runs in its own session (nohup + background), so it is not ended together with EchoWise.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "/usr/bin/nohup /bin/sh \(sh(sp.path)) >/dev/null 2>&1 &"]
        proc.standardOutput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
    }

    /// ~/Library/Logs/EchoWise/update.log
    public static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/EchoWise/update.log")
    }
    /// Written by the installer when it could not replace the app; read (and removed) at the next launch.
    public static var failureURL: URL { AppPaths.root.appendingPathComponent("update-failed.txt") }

    /// The reason the last automatic update failed, once (the file is removed).
    public static func takeFailure() -> String? {
        guard let s = try? String(contentsOf: failureURL, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: failureURL)
        return s.isEmpty ? nil : s
    }

    static func sh(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    @discardableResult
    static func run(_ exe: String, _ args: [String]) throws -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        try p.run(); p.waitUntilExit()
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard p.terminationStatus == 0 else { throw InstallError.mount(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return s
    }
}
