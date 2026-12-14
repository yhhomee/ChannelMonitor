import Foundation

/// 应用直接管理的文件。只读元数据，不为展示清单创建目录或打开 SQLite。
public enum StorePaths {
    public static func defaultDatabasePath() -> String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ChannelMonitor/events.sqlite").path
    }

    public static func resolvedDatabasePath() -> String {
        if let override = ProcessInfo.processInfo.environment["CHANNELMON_DB_PATH"], !override.isEmpty {
            return override
        }
        return defaultDatabasePath()
    }

    public struct FileEntry: Identifiable, Sendable {
        public enum Status: Equatable, Sendable {
            case present(Int64), missing, unreadable
        }
        public var id: String { path }
        public let title: String
        public let path: String
        public let status: Status

        fileprivate init(_ title: String, _ path: String) {
            self.title = title
            self.path = path
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      let size = attributes[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
                status = .present(size.int64Value)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                status = .missing
            } catch {
                status = .unreadable
            }
        }
    }

    public static func databaseFiles(at path: String) -> [FileEntry] {
        [FileEntry("历史与网络基线", path), FileEntry("预写日志", path + "-wal"),
         FileEntry("共享内存", path + "-shm"), FileEntry("回滚日志", path + "-journal")]
    }

    public static func inventory(at path: String, preferencesDomain: String) -> [FileEntry] {
        let preferences = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(preferencesDomain).plist")
        return databaseFiles(at: path) + [FileEntry("应用偏好", preferences.path)]
    }

    public static func totalSize(_ entries: [FileEntry]) throws -> Int64 {
        try entries.reduce(0) { total, entry in
            switch entry.status {
            case .present(let bytes): return total + bytes
            case .missing: return total
            case .unreadable: throw CocoaError(.fileReadUnknown)
            }
        }
    }

    public static func databaseSize(at path: String) throws -> Int64 {
        try totalSize(databaseFiles(at: path))
    }
}
