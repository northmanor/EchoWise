import Foundation

/// A project the user created with 新建项目: a display name for a local folder. Projects that only exist
/// because a meeting points at them are not listed here; they show under their folder name.
public struct ProjectEntry: Codable, Hashable, Sendable {
    public var path: String
    public var name: String
    public var created: Date
    public init(path: String, name: String, created: Date = Date()) { self.path = path; self.name = name; self.created = created }
}

public enum ProjectSetup {
    public enum SetupError: LocalizedError {
        case emptyName, noFolder, alreadyProject(String), notFolder
        public var errorDescription: String? {
            switch self {
            case .emptyName: return String(localized: "请输入项目名称")
            case .noFolder: return String(localized: "请选择项目所在的文件夹")
            case .alreadyProject(let n): return String(localized: "这个文件夹已经是项目「\(n)」了")
            case .notFolder: return String(localized: "所选位置不是文件夹")
            }
        }
    }

    /// Folder the new project will use: `<parent>/<name>/` when `subfolder` is on, else `parent` itself.
    public static func target(name: String, parent: URL, subfolder: Bool) -> URL {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = parent.standardizedFileURL
        guard subfolder else { return base }
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>\n\r\t")
        return base.appendingPathComponent(n.components(separatedBy: bad).joined(separator: "-"), isDirectory: true)
    }

    /// Validate, create the folder if needed, and return the entry to register.
    /// `existing` = project path -> display name of everything already in the sidebar.
    public static func create(name: String, parent: URL?, subfolder: Bool, existing: [String: String]) throws -> ProjectEntry {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw SetupError.emptyName }
        guard let parent else { throw SetupError.noFolder }
        let dir = target(name: n, parent: parent, subfolder: subfolder)
        if let other = existing[dir.path] { throw SetupError.alreadyProject(other) }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw SetupError.notFolder }
        } else {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return ProjectEntry(path: dir.path, name: n)
    }
}
