import AVFoundation
import Foundation
import SQLite3

/// Read-only access to Apple's Voice Memos (语音备忘录) library, so recordings can be picked from a list
/// with their real titles instead of being exported and dragged in.
///
/// Recordings live in `~/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings/` as
/// `YYYYMMDD HHMMSS.m4a`; titles / durations come from `CloudRecordings.db` next to them. macOS protects
/// this folder: the first read asks the user, or needs 完全磁盘访问权限. Nothing here ever writes to it --
/// the database is copied to a temp file before it is opened.
public enum VoiceMemos {
    public struct Memo: Identifiable, Hashable, Sendable {
        public var id: String { fileName }
        public var fileName: String          // "20261016 155354.m4a" -- stable identity of the recording
        public var title: String
        public var date: Date
        public var duration: Double
        public var url: URL
        /// false = only in iCloud (not downloaded to this Mac yet)
        public var isLocal: Bool
    }

    public enum AccessError: Error, Equatable { case noAccess, notFound }

    public static var recordingsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings", isDirectory: true)
    }

    /// Newest first. Throws `.noAccess` when macOS denies reading the folder, `.notFound` when Voice Memos
    /// was never used on this Mac.
    public static func list(in dir: URL = recordingsDir) throws -> [Memo] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { throw AccessError.notFound }
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: dir.path) } catch { throw AccessError.noAccess }
        let meta = readDatabase(in: dir)
        var out: [String: Memo] = [:]
        for name in names where name.lowercased().hasSuffix(".m4a") || name.lowercased().hasSuffix(".qta") {
            let url = dir.appendingPathComponent(name)
            let m = meta[name]
            let date = m?.date ?? MeetingStore.voiceMemoDate(name)
                ?? ((try? fm.attributesOfItem(atPath: url.path))?[.creationDate] as? Date) ?? Date()
            out[name] = Memo(fileName: name, title: m?.title ?? defaultTitle(date), date: date,
                             duration: m?.duration ?? AudioConverter.duration(of: url), url: url, isLocal: true)
        }
        // Listed in the library but the audio is not on this Mac (iCloud-only).
        for (name, m) in meta where out[name] == nil {
            out[name] = Memo(fileName: name, title: m.title ?? defaultTitle(m.date ?? Date()), date: m.date ?? Date(),
                             duration: m.duration ?? 0, url: dir.appendingPathComponent(name), isLocal: false)
        }
        return out.values.sorted { $0.date > $1.date }
    }

    static func defaultTitle(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return String(localized: "录音 \(f.string(from: d))")
    }

    struct Meta { var title: String?; var date: Date?; var duration: Double? }

    /// Titles from CloudRecordings.db. Best effort: any problem just means file-name based titles.
    static func readDatabase(in dir: URL) -> [String: Meta] {
        let fm = FileManager.default
        let src = dir.appendingPathComponent("CloudRecordings.db")
        guard fm.isReadableFile(atPath: src.path) else { return [:] }
        let tmp = fm.temporaryDirectory.appendingPathComponent("echowise-vm-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        do {
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] {   // copy WAL too, or the newest recordings are missing
                let s = URL(fileURLWithPath: src.path + suffix)
                if fm.fileExists(atPath: s.path) { try fm.copyItem(at: s, to: tmp.appendingPathComponent("db" + suffix)) }
            }
        } catch { return [:] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp.appendingPathComponent("db").path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close(db); return [:]
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT ZPATH, COALESCE(NULLIF(ZCUSTOMLABEL,''), ZENCRYPTEDTITLE), ZDATE, ZDURATION FROM ZCLOUDRECORDING"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }
        func text(_ i: Int32) -> String? { sqlite3_column_text(stmt, i).map { String(cString: $0) } }
        var out: [String: Meta] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let path = text(0), !path.isEmpty else { continue }
            let name = (path as NSString).lastPathComponent
            let title = text(1)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let date = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 2))
            let dur = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 3)
            out[name] = Meta(title: (title?.isEmpty ?? true) ? nil : title, date: date, duration: dur)
        }
        return out
    }
}
