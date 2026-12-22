import CryptoKit
import Foundation

/// 检查更新: ask GitHub Releases for a newer `EchoWise-<x.y.z>.dmg` (or look in a local folder), download it,
/// verify its SHA-256, then install it over the running copy and restart.
/// A file EchoWise downloads itself carries no quarantine flag, so Gatekeeper does not stop the update even though
/// the app is not notarized: users approve 「仍要打开」 only once, at first install.
public enum Updater {
    public static let repo = "northmanor/EchoWise"

    /// One release as GitHub reports it: the newest `EchoWise-*.dmg` asset and its published SHA-256.
    public struct Release: Sendable, Equatable {
        public var version: Version
        public var tag: String
        public var notes: String
        public var pageURL: URL
        public var dmgURL: URL
        /// The same file through api.github.com (needs `Accept: application/octet-stream`); used when github.com itself
        /// is unreachable but the API is not.
        public var apiURL: URL?
        public var dmgName: String
        public var size: Int
        public var sha256: String?
        /// The tag as written ("0.01", not the parsed "0.1"), for display.
        public var displayVersion: String { tag.hasPrefix("v") ? String(tag.dropFirst()) : tag }
    }

    struct ReleaseJSON: Decodable {
        struct Asset: Decodable { var name: String; var browser_download_url: String; var url: String?; var size: Int?; var digest: String? }
        var tag_name: String; var body: String?; var html_url: String
        var draft: Bool?; var prerelease: Bool?; var assets: [Asset]
    }

    /// Parses `GET /repos/{repo}/releases/latest`. Nil for a draft / pre-release, an unparseable tag, or no DMG.
    public static func parseRelease(_ data: Data) -> Release? {
        guard let r = try? JSONDecoder().decode(ReleaseJSON.self, from: data), r.draft != true, r.prerelease != true,
              let v = Version(r.tag_name), let page = URL(string: r.html_url) else { return nil }
        let dmgs = r.assets.filter { $0.name.hasPrefix("EchoWise-") && $0.name.lowercased().hasSuffix(".dmg") }
        guard let a = dmgs.first(where: { $0.name == "EchoWise-\(v).dmg" || $0.name == "EchoWise-\(r.tag_name.dropFirst(r.tag_name.hasPrefix("v") ? 1 : 0)).dmg" }) ?? dmgs.first,
              let u = URL(string: a.browser_download_url) else { return nil }
        var sha = a.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        if sha == nil, let body = r.body { sha = sha256(inNotes: body) }
        return Release(version: v, tag: r.tag_name, notes: r.body ?? "", pageURL: page, dmgURL: u, apiURL: a.url.flatMap(URL.init(string:)),
                       dmgName: a.name, size: a.size ?? 0, sha256: sha?.lowercased())
    }

    /// A 64-hex-digit SHA-256 written in the release notes (fallback when GitHub reports no asset digest).
    static func sha256(inNotes s: String) -> String? {
        guard let r = s.range(of: #"(?i)\b[0-9a-f]{64}\b"#, options: .regularExpression) else { return nil }
        return String(s[r])
    }

    public enum RemoteError: LocalizedError {
        case network(String), noRelease, checksum
        public var errorDescription: String? {
            switch self {
            case .network(let s): return String(localized: "连不上 GitHub：\(s)")
            case .noRelease: return String(localized: "GitHub 上还没有可下载的版本")
            case .checksum: return String(localized: "下载的安装包校验不一致（可能下载不完整或被篡改），已删除，请稍后重试")
            }
        }
    }

    /// The latest published release, from the GitHub API.
    public static func latestRelease(session: URLSession = .shared) async throws -> Release {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("EchoWise", forHTTPHeaderField: "User-Agent")
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw RemoteError.network(error.localizedDescription) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw RemoteError.noRelease }
        guard code == 200 else { throw RemoteError.network("HTTP \(code)") }
        guard let r = parseRelease(data) else { throw RemoteError.noRelease }
        return r
    }

    /// Newer than `current`?
    public static func isNewer(_ r: Release, than current: String) -> Bool {
        guard let cur = Version(current) else { return true }
        return cur < r.version
    }

    /// Downloads the DMG to `~/Downloads/EchoWise-x.y.z.dmg` (replacing a partial copy) and checks its SHA-256.
    /// `progress` gets 0...1 on the main actor's caller side.
    public static func download(_ r: Release, to folder: URL = defaultFolder,
                                progress: (@Sendable (Double) -> Void)? = nil) async throws -> Package {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(r.dmgName)
        var sources = [URLRequest(url: r.dmgURL, timeoutInterval: 60)]
        if let api = r.apiURL {
            var q = URLRequest(url: api, timeoutInterval: 60)
            q.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            sources.append(q)
        }
        var opened: (URLSession.AsyncBytes, URLResponse)?, lastError = String(localized: "未知错误")
        attempts: for attempt in 0..<3 {
            for var req in sources {
                req.setValue("EchoWise", forHTTPHeaderField: "User-Agent")
                do {
                    let (b, resp) = try await URLSession.shared.bytes(for: req)
                    if (resp as? HTTPURLResponse)?.statusCode == 200 { opened = (b, resp); break attempts }
                    lastError = "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"
                } catch { lastError = error.localizedDescription }
            }
            try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 2_000_000_000)
        }
        guard let (bytes, resp) = opened else { throw RemoteError.network(lastError) }
        let total = max(Int(resp.expectedContentLength), r.size)
        let tmp = folder.appendingPathComponent(".\(r.dmgName).part")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let fh = try FileHandle(forWritingTo: tmp)
        var hasher = SHA256(), buf = Data(), done = 0, lastReport = 0
        do {
            for try await b in bytes {
                buf.append(b)
                if buf.count >= 256 * 1024 {
                    hasher.update(data: buf); try fh.write(contentsOf: buf); done += buf.count; buf.removeAll(keepingCapacity: true)
                    if total > 0, done - lastReport > total / 100 { lastReport = done; progress?(Double(done) / Double(total)) }
                }
            }
            if !buf.isEmpty { hasher.update(data: buf); try fh.write(contentsOf: buf); done += buf.count }
            try fh.close()
        } catch {
            try? fh.close(); try? FileManager.default.removeItem(at: tmp)
            throw RemoteError.network(error.localizedDescription)
        }
        let got = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        if let want = r.sha256, want != got {
            try? FileManager.default.removeItem(at: tmp); throw RemoteError.checksum
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        progress?(1)
        return Package(version: r.version, url: dest)
    }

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
            case .mount(let s): return String(localized: "无法打开安装包：\(s)")
            case .noApp: return String(localized: "安装包里没有找到 EchoWise.app")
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
        // A copy that came from a browser download would carry the quarantine flag; ours never should, but make sure
        // the update itself never triggers Gatekeeper's 「无法验证开发者」 again.
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])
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
