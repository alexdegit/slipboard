import AppKit
import ImageIO
import UniformTypeIdentifiers

/// 历史记录。索引在 SQLite，原始内容按条目放在 items/<id>/ 下。可在任意线程调用。
public final class ClipStore {
    /// 单次复制的文件总大小不超过此值才备份；更大的只记录位置。
    static let backupLimit = 500_000_000

    private let root: URL
    private let db: Database
    private let queue = DispatchQueue(label: "shitie.store")

    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(
            at: root.appending(path: "items"), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        db = try Database(path: root.appending(path: "history.sqlite").path)
        try db.run("PRAGMA foreign_keys = ON")
        try db.run("""
            CREATE TABLE IF NOT EXISTS clips(
              id TEXT PRIMARY KEY, created REAL NOT NULL, kind TEXT NOT NULL,
              app_id TEXT NOT NULL, app_name TEXT NOT NULL, excerpt TEXT NOT NULL, search TEXT NOT NULL,
              count INTEGER NOT NULL, width INTEGER NOT NULL, height INTEGER NOT NULL,
              fingerprint TEXT NOT NULL UNIQUE)
            """)
        try db.run("CREATE INDEX IF NOT EXISTS clips_created ON clips(created DESC)")
        try db.run("CREATE TABLE IF NOT EXISTS boards(id INTEGER PRIMARY KEY, name TEXT NOT NULL, color INTEGER NOT NULL)")
        try db.run("""
            CREATE TABLE IF NOT EXISTS board_clips(
              board_id INTEGER NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
              clip_id TEXT NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
              PRIMARY KEY(board_id, clip_id))
            """)
    }

    // MARK: 写入

    /// 保存一次复制。内容与已有记录相同时，只把旧记录提到最前。返回条目 id。
    @discardableResult
    public func add(_ snapshot: Snapshot, from app: SourceApp, at date: Date = .now) throws -> String {
        try queue.sync {
            let fingerprint = snapshot.fingerprint
            if let existing = try db.query("SELECT id FROM clips WHERE fingerprint = ?", [.text(fingerprint)], map: { $0.text(0) }).first {
                try db.run("UPDATE clips SET created = ? WHERE id = ?", [.real(date.timeIntervalSince1970), .text(existing)])
                return existing
            }

            let id = UUID().uuidString
            let folder = folder(id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                try encoder.encode(snapshot).write(to: folder.appending(path: "payload.plist"), options: .atomic)
                try insert(id, snapshot, app, date, fingerprint, folder)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            return id
        }
    }

    private func insert(_ id: String, _ snapshot: Snapshot, _ app: SourceApp, _ date: Date, _ fingerprint: String, _ folder: URL) throws {
        let kind = snapshot.kind
        var body = "", count = 0, size = (0, 0)
        switch kind {
        case .file:
            let urls = snapshot.fileURLs
            body = urls.map(\.path).joined(separator: "\n")
            count = urls.count
            backUp(urls, into: folder)
        case .image:
            if let data = snapshot.imageData { size = makeThumbnail(data, at: folder.appending(path: "thumb.png")) }
        default:
            body = snapshot.plainText ?? snapshot.items.flatMap { $0.map(\.type) }.joined(separator: "\n")
            count = body.count
        }
        let search = "\(body)\n\(app.name)\n\(kind.label)".lowercased()
        try db.run("INSERT INTO clips VALUES(?,?,?,?,?,?,?,?,?,?,?)", [
            .text(id), .real(date.timeIntervalSince1970), .text(kind.rawValue), .text(app.id), .text(app.name),
            .text(String(body.prefix(600))), .text(search), .int(Int64(count)),
            .int(Int64(size.0)), .int(Int64(size.1)), .text(fingerprint),
        ])
    }

    private func backUp(_ urls: [URL], into folder: URL) {
        guard Self.totalSize(urls, limit: Self.backupLimit) != nil else { return }
        for (i, url) in urls.enumerated() {
            let slot = folder.appending(path: "files/\(i)")
            do {
                try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
                // 同一磁盘上 APFS 会做克隆，原文件不变时几乎不占空间。
                try FileManager.default.copyItem(at: url, to: slot.appending(path: url.lastPathComponent))
            } catch {
                NSLog("拾贴：备份文件失败 \(url.path)：\(error)")
                try? FileManager.default.removeItem(at: slot)
            }
        }
    }

    /// 超过限制返回 nil，并尽早停止遍历。
    static func totalSize(_ urls: [URL], limit: Int) -> Int? {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        var total = 0, visited = 0
        for url in urls {
            var entries: [URL] = [url]
            let isDirectory = (try? url.resourceValues(forKeys: keys))?.isDirectory == true
            let walker = isDirectory ? FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) : nil
            while let entry = entries.popLast() ?? (walker?.nextObject() as? URL) {
                total += (try? entry.resourceValues(forKeys: keys))?.fileSize ?? 0
                visited += 1
                if total > limit || visited > 5000 { return nil }
            }
        }
        return total
    }

    /// 返回原图像素尺寸。
    private func makeThumbnail(_ data: Data, at url: URL) -> (Int, Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return (0, 0) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let size = (properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
        ] as CFDictionary
        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
           let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
        return size
    }

    /// 追加可搜索文字（图片识别出的内容）。
    public func addSearchText(_ text: String, to id: String) throws {
        try queue.sync {
            try db.run("UPDATE clips SET search = search || char(10) || ? WHERE id = ?", [.text(text.lowercased()), .text(id)])
        }
    }

    public func touch(_ id: String, at date: Date = .now) throws {
        try queue.sync { try db.run("UPDATE clips SET created = ? WHERE id = ?", [.real(date.timeIntervalSince1970), .text(id)]) }
    }

    public func delete(_ id: String) throws {
        try queue.sync { try remove([id]) }
    }

    /// 删除早于 `date` 的记录（nil 表示全部）。放进分组的内容始终保留。
    public func deleteUngrouped(before date: Date? = nil) throws {
        try queue.sync {
            let ids = try db.query(
                "SELECT id FROM clips WHERE created < ? AND id NOT IN (SELECT clip_id FROM board_clips)",
                [.real((date ?? .distantFuture).timeIntervalSince1970)]) { $0.text(0) }
            try remove(ids)
        }
    }

    private func remove(_ ids: [String]) throws {
        for id in ids {
            try db.run("DELETE FROM clips WHERE id = ?", [.text(id)])
            let folder = folder(id)
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        }
    }

    // MARK: 读取

    public func clips(matching query: String = "", in board: Int64? = nil, limit: Int = 100) throws -> [Clip] {
        var conditions: [String] = [], values: [Database.Value] = []
        if let board {
            conditions.append("id IN (SELECT clip_id FROM board_clips WHERE board_id = ?)")
            values.append(.int(board))
        }
        for word in query.lowercased().split(whereSeparator: \.isWhitespace) {
            conditions.append("instr(search, ?) > 0")
            values.append(.text(String(word)))
        }
        let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        values.append(.int(Int64(limit)))
        return try queue.sync {
            try db.query("""
                SELECT id, created, kind, app_id, app_name, excerpt, count, width, height
                FROM clips \(filter) ORDER BY created DESC LIMIT ?
                """, values) { row in
                Clip(id: row.text(0), created: Date(timeIntervalSince1970: row.real(1)),
                     kind: ClipKind(rawValue: row.text(2)) ?? .other,
                     appID: row.text(3), appName: row.text(4), excerpt: row.text(5),
                     count: Int(row.int(6)), width: Int(row.int(7)), height: Int(row.int(8)))
            }
        }
    }

    /// 可直接写回剪贴板的原始内容；丢失的文件已换成备份。
    public func snapshot(_ id: String) throws -> Snapshot {
        let data = try Data(contentsOf: folder(id).appending(path: "payload.plist"))
        return try PropertyListDecoder().decode(Snapshot.self, from: data).resolvingFiles { index in
            let slot = self.folder(id).appending(path: "files/\(index)")
            return (try? FileManager.default.contentsOfDirectory(at: slot, includingPropertiesForKeys: nil))?.first
        }
    }

    public func thumbnailURL(_ id: String) -> URL { folder(id).appending(path: "thumb.png") }

    private func folder(_ id: String) -> URL { root.appending(path: "items/\(id)") }

    // MARK: 分组

    public func boards() throws -> [Board] {
        try queue.sync {
            try db.query("SELECT id, name, color FROM boards ORDER BY id") {
                Board(id: $0.int(0), name: $0.text(1), colorIndex: Int($0.int(2)))
            }
        }
    }

    @discardableResult
    public func addBoard(name: String, colorIndex: Int) throws -> Int64 {
        try queue.sync {
            try db.run("INSERT INTO boards(name, color) VALUES(?,?)", [.text(name), .int(Int64(colorIndex))])
            return db.lastInsertID
        }
    }

    public func updateBoard(_ id: Int64, name: String, colorIndex: Int) throws {
        try queue.sync {
            try db.run("UPDATE boards SET name = ?, color = ? WHERE id = ?", [.text(name), .int(Int64(colorIndex)), .int(id)])
        }
    }

    public func deleteBoard(_ id: Int64) throws {
        try queue.sync { try db.run("DELETE FROM boards WHERE id = ?", [.int(id)]) }
    }

    public func boardIDs(containing clip: String) throws -> Set<Int64> {
        try queue.sync { Set(try db.query("SELECT board_id FROM board_clips WHERE clip_id = ?", [.text(clip)]) { $0.int(0) }) }
    }

    public func setMembership(_ clip: String, board: Int64, _ member: Bool) throws {
        try queue.sync {
            try db.run(member ? "INSERT OR IGNORE INTO board_clips(board_id, clip_id) VALUES(?,?)"
                              : "DELETE FROM board_clips WHERE board_id = ? AND clip_id = ?", [.int(board), .text(clip)])
        }
    }
}
