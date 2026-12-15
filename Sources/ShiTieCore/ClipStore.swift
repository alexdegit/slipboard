import AppKit
import ImageIO
import UniformTypeIdentifiers

/// 剪贴板历史。可在任意线程调用。
///
/// 磁盘布局（除文件备份外全部加密）：
/// - `index.sqlite`：每条记录的摘要和搜索文字，启动时解密进内存。
/// - `items/<id>/payload.sealed`：完整内容。它自带来源和时间，索引损坏时可凭它重建。
/// - `items/<id>/thumb.sealed`：图片缩略图。
/// - `items/<id>/files/`：所复制文件的备份，APFS 克隆，不加密。
public final class ClipStore {
    /// 单次复制的文件总大小不超过此值才备份；更大的只记录位置。
    static let backupLimit = 500_000_000

    /// 索引里加密保存的部分。
    private struct Meta: Codable {
        var kind: ClipKind
        var app: SourceApp
        var excerpt: String
        var search: String
        var count: Int
        var width: Int
        var height: Int
        var isSensitive: Bool
        var isSecretOnly: Bool
        /// 图片还没识别文字。退出前没做完的，下次启动接着做。
        var needsRecognition: Bool
    }

    private struct Envelope: Codable {
        var created: Date
        var app: SourceApp
        var snapshot: Snapshot
    }

    private struct Entry {
        let id: String
        var created: Date
        let fingerprint: String
        var meta: Meta
        var haystack: Data

        var clip: Clip {
            Clip(id: id, created: created, isSensitive: meta.isSensitive, kind: meta.kind, appID: meta.app.id, appName: meta.app.name,
                 excerpt: meta.excerpt, count: meta.count, width: meta.width, height: meta.height)
        }
    }

    private let root: URL
    private let vault: Vault
    private let db: Database
    private let lock: Int32
    private let queue = DispatchQueue(label: "shitie.store")
    /// 按时间从新到旧。
    private var entries: [Entry] = []
    private var members: [Int64: Set<String>] = [:]

    /// 目录里是否已有加密历史。有的话密钥必须已存在。
    public static func hasEncryptedHistory(at root: URL) -> Bool {
        let files = FileManager.default, items = root.appending(path: "items")
        return files.fileExists(atPath: root.appending(path: "index.sqlite").path)
            || ((try? files.contentsOfDirectory(atPath: items.path)) ?? []).contains {
                files.fileExists(atPath: items.appending(path: "\($0)/payload.sealed").path)
            }
    }

    public init(root: URL, vault: Vault) throws {
        self.root = root
        self.vault = vault
        let files = FileManager.default
        try files.createDirectory(at: root.appending(path: "items"), withIntermediateDirectories: true)
        for folder in [root, root.appending(path: "items")] {
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        // 两个进程同时写会让内存索引和磁盘对不上。
        lock = open(root.appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            throw StoreError.alreadyOpen
        }
        do { db = try Self.openIndex(root) } catch { close(lock); throw error }
        // 从这里起属性已齐全，再抛错会走 deinit 释放锁。
        try prepareSchema()
        try loadEntries()
        try migratePlaintextHistory()
        try reconcileWithDisk()
    }

    deinit { close(lock) }

    // MARK: 打开与恢复

    private static func openIndex(_ root: URL) throws -> Database {
        let url = root.appending(path: "index.sqlite")
        if let db = try? Database(path: url.path), (try? db.query("PRAGMA quick_check") { $0.text(0) }) == ["ok"] { return db }
        // 索引损坏：留档，再由 items/ 里的完整内容重建。
        NSLog("拾贴：索引损坏，已留档并重建")
        let stamp = Int(Date().timeIntervalSince1970)
        try FileManager.default.moveItem(at: url, to: root.appending(path: "index-损坏-\(stamp).sqlite"))
        let journal = root.appending(path: "index.sqlite-journal")
        if FileManager.default.fileExists(atPath: journal.path) { try FileManager.default.removeItem(at: journal) }
        return try Database(path: url.path)
    }

    private func prepareSchema() throws {
        try db.run("PRAGMA foreign_keys = ON")
        try db.run("PRAGMA secure_delete = ON")
        // 断电也不丢已确认的写入。
        _ = try db.query("PRAGMA synchronous = FULL") { _ in }
        _ = try db.query("PRAGMA fullfsync = ON") { _ in }
        try db.run("CREATE TABLE IF NOT EXISTS config(name TEXT PRIMARY KEY, value BLOB NOT NULL)")
        try db.run("CREATE TABLE IF NOT EXISTS clips(id TEXT PRIMARY KEY, created REAL NOT NULL, fingerprint TEXT NOT NULL UNIQUE, meta BLOB NOT NULL)")
        try db.run("CREATE TABLE IF NOT EXISTS boards(id INTEGER PRIMARY KEY, name BLOB NOT NULL, color INTEGER NOT NULL)")
        try db.run("""
            CREATE TABLE IF NOT EXISTS board_clips(
              board_id INTEGER NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
              clip_id TEXT NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
              PRIMARY KEY(board_id, clip_id))
            """)
        // 先确认密钥正确，避免把“打不开”误当成“已损坏”而动用户数据。
        if let check = try db.query("SELECT value FROM config WHERE name = 'key-check'", map: { $0.blob(0) }).first {
            guard (try? vault.open(check, context: "key-check")) != nil else { throw StoreError.wrongKey }
        } else {
            let sealed = folders().filter { FileManager.default.fileExists(atPath: self.payloadURL($0).path) }
            if !sealed.isEmpty, !sealed.contains(where: { (try? readEnvelope($0)) != nil }) { throw StoreError.wrongKey }
            try db.run("INSERT INTO config VALUES('key-check', ?)", [.blob(vault.seal(Data("ok".utf8), context: "key-check"))])
        }
    }

    private func loadEntries() throws {
        let rows = try db.query("SELECT id, created, fingerprint, meta FROM clips ORDER BY created DESC") {
            ($0.text(0), $0.real(1), $0.text(2), $0.blob(3))
        }
        for (id, created, fingerprint, sealed) in rows {
            do {
                let meta = try JSONDecoder().decode(Meta.self, from: vault.open(sealed, context: "meta:\(id)"))
                entries.append(Entry(id: id, created: Date(timeIntervalSince1970: created), fingerprint: fingerprint,
                                     meta: meta, haystack: Self.searchable(meta.search)))
            } catch {
                // 删掉索引行即可，内容还在 items/ 里，稍后会重建。
                NSLog("拾贴：一条索引无法读取，将从内容重建")
                try db.run("DELETE FROM clips WHERE id = ?", [.text(id)])
            }
        }
        for (board, clip) in try db.query("SELECT board_id, clip_id FROM board_clips", map: { ($0.int(0), $0.text(1)) }) {
            members[board, default: []].insert(clip)
        }
    }

    /// 让索引与 items/ 一致：写到一半就退出的补上，没有内容的去掉。
    private func reconcileWithDisk() throws {
        let known = Set(entries.map(\.id)), onDisk = folders()
        for id in onDisk where !known.contains(id) {
            guard FileManager.default.fileExists(atPath: payloadURL(id).path) else {
                // 内容最后才写，没有它说明保存没完成。此时迁移已结束，剩下的旧版明文也是没登记过的残留。
                try Self.removeFolder(folder(id))
                continue
            }
            do {
                let envelope = try readEnvelope(id)
                let digest = vault.fingerprint(envelope.snapshot.digest)
                guard !entries.contains(where: { $0.fingerprint == digest }) else { continue }
                try index(id, envelope.created, digest, Self.makeMeta(envelope, size: imageSize(envelope.snapshot)))
            } catch { NSLog("拾贴：一条内容无法恢复，已原样保留") }
        }
        for id in known.subtracting(onDisk) {
            try db.run("DELETE FROM clips WHERE id = ?", [.text(id)])
            entries.removeAll { $0.id == id }
        }
    }

    /// 第一版是明文。全部加密并读回核对后，才删除明文。
    private func migratePlaintextHistory() throws {
        let old = root.appending(path: "history.sqlite")
        guard FileManager.default.fileExists(atPath: old.path) else { return }
        let legacy = try Database(path: old.path)
        let rows = try legacy.query("SELECT id, created, app_id, app_name FROM clips") {
            (id: $0.text(0), created: $0.real(1), app: SourceApp(id: $0.text(2), name: $0.text(3)))
        }
        for row in rows where !entries.contains(where: { $0.id == row.id }) {
            let plain = try Data(contentsOf: folder(row.id).appending(path: "payload.plist"))
            let snapshot = try PropertyListDecoder().decode(Snapshot.self, from: plain)
            let envelope = Envelope(created: Date(timeIntervalSince1970: row.created), app: row.app, snapshot: snapshot)
            let size = try writeContent(row.id, envelope)
            guard try readEnvelope(row.id).snapshot == snapshot else { throw StoreError(description: "迁移核对失败，旧历史保持原样") }
            try index(row.id, envelope.created, vault.fingerprint(snapshot.digest), Self.makeMeta(envelope, size: size))
        }
        for board in try legacy.query("SELECT id, name, color FROM boards", map: { ($0.int(0), $0.text(1), $0.int(2)) }) {
            try db.run("INSERT OR IGNORE INTO boards VALUES(?,?,?)", [.int(board.0), .blob(sealName(board.1)), .int(board.2)])
        }
        for pair in try legacy.query("SELECT board_id, clip_id FROM board_clips", map: { ($0.int(0), $0.text(1)) }) {
            try db.run("INSERT OR IGNORE INTO board_clips VALUES(?,?)", [.int(pair.0), .text(pair.1)])
            members[pair.0, default: []].insert(pair.1)
        }
        for row in rows {
            for name in ["payload.plist", "thumb.png"] {
                let url = folder(row.id).appending(path: name)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            }
            // 第一版会备份密钥文件，按现在的规则去掉。
            let backup = folder(row.id).appending(path: "files")
            let walker = FileManager.default.enumerator(at: backup, includingPropertiesForKeys: nil)
            if walker?.contains(where: { ($0 as? URL).map(SecretScan.isSensitiveFile) ?? false }) == true {
                try Self.removeFolder(backup)
            }
        }
        try FileManager.default.removeItem(at: old)
    }

    // MARK: 写入

    /// 保存一次复制。内容与已有记录相同时，只把旧记录提到最前。返回条目 id。
    @discardableResult
    public func add(_ snapshot: Snapshot, from app: SourceApp, at date: Date = .now) throws -> String {
        let fingerprint = vault.fingerprint(snapshot.digest)
        if let existing = queue.sync(execute: { entries.first { $0.fingerprint == fingerprint }?.id }) {
            try touch(existing, at: date)
            return existing
        }
        // 加密和复制文件可能较慢，放在锁外，不卡界面。
        let id = UUID().uuidString
        let envelope = Envelope(created: date, app: app, snapshot: snapshot)
        do {
            try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
            if snapshot.kind == .file { backUp(snapshot.fileURLs, into: folder(id)) }
            let meta = Self.makeMeta(envelope, size: try writeContent(id, envelope))
            try queue.sync { try index(id, envelope.created, fingerprint, meta) }
        } catch {
            try? FileManager.default.removeItem(at: folder(id))
            throw error
        }
        return id
    }

    /// 内容最后写入并落盘：有 payload 就代表这条是完整的。返回图片尺寸。
    private func writeContent(_ id: String, _ envelope: Envelope) throws -> (Int, Int) {
        var size = (0, 0)
        if envelope.snapshot.kind == .image, let data = envelope.snapshot.imageData {
            size = imageSize(envelope.snapshot)
            if let thumbnail = Self.thumbnail(data) {
                try vault.seal(thumbnail, context: "thumb:\(id)").write(to: folder(id).appending(path: "thumb.sealed"), options: .atomic)
            }
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try vault.seal(encoder.encode(envelope), context: "payload:\(id)").write(to: payloadURL(id), options: .atomic)
        let handle = try FileHandle(forUpdating: payloadURL(id))
        try handle.synchronize()
        try handle.close()
        return size
    }

    /// 含敏感内容识别，长文本较慢，`add` 在锁外调用。
    private static func makeMeta(_ envelope: Envelope, size: (Int, Int)) -> Meta {
        let snapshot = envelope.snapshot, kind = snapshot.kind
        var body = "", count = 0
        var scan: SecretScan?
        switch kind {
        case .file:
            let urls = snapshot.fileURLs
            body = urls.map(\.path).joined(separator: "\n")
            count = urls.count
        case .image: break
        case .other: body = snapshot.items.flatMap { $0.map(\.type) }.joined(separator: "\n")
        case .text, .link, .color:
            body = snapshot.plainText ?? ""
            count = body.count
            scan = SecretScan(body)
        }
        let isSensitive = scan?.found ?? false
        let visible = scan?.redacted ?? body
        return Meta(
            kind: kind, app: envelope.app, excerpt: String(visible.prefix(600)),
            search: "\(visible)\n\(envelope.app.name)\n\(kind.label)\(isSensitive ? "\n敏感" : "")",
            count: count, width: size.0, height: size.1, isSensitive: isSensitive,
            isSecretOnly: scan?.isSecretOnly ?? false, needsRecognition: kind == .image)
    }

    private func index(_ id: String, _ created: Date, _ fingerprint: String, _ meta: Meta) throws {
        try db.run("INSERT INTO clips VALUES(?,?,?,?)", [
            .text(id), .real(created.timeIntervalSince1970), .text(fingerprint), .blob(try sealMeta(meta, id)),
        ])
        place(Entry(id: id, created: created, fingerprint: fingerprint, meta: meta, haystack: Self.searchable(meta.search)))
    }

    private func place(_ entry: Entry) {
        entries.insert(entry, at: entries.firstIndex { $0.created <= entry.created } ?? entries.endIndex)
    }

    private func sealMeta(_ meta: Meta, _ id: String) throws -> Data {
        try vault.seal(JSONEncoder().encode(meta), context: "meta:\(id)")
    }

    private func sealName(_ name: String) throws -> Data { try vault.seal(Data(name.utf8), context: "board") }

    private func backUp(_ urls: [URL], into folder: URL) {
        guard Self.canBackUp(urls, limit: Self.backupLimit) else { return }
        for (i, url) in urls.enumerated() {
            let slot = folder.appending(path: "files/\(i)")
            do {
                try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
                // 同一磁盘上 APFS 会做克隆，原文件不变时几乎不占空间。
                try FileManager.default.copyItem(at: url, to: slot.appending(path: url.lastPathComponent))
            } catch {
                NSLog("拾贴：备份文件失败，错误码 \((error as NSError).code)")
                try? FileManager.default.removeItem(at: slot)
            }
        }
    }

    /// 太大、太多，或含密钥类文件的不备份。会尽早停止遍历。
    static func canBackUp(_ urls: [URL], limit: Int) -> Bool {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        var total = 0, visited = 0
        for url in urls {
            var first: URL? = url
            let isDirectory = (try? url.resourceValues(forKeys: keys))?.isDirectory == true
            let walker = isDirectory ? FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) : nil
            while let entry = first ?? (walker?.nextObject() as? URL) {
                first = nil
                total += (try? entry.resourceValues(forKeys: keys))?.fileSize ?? 0
                visited += 1
                if total > limit || visited > 5000 || SecretScan.isSensitiveFile(entry) { return false }
            }
        }
        return true
    }

    private func imageSize(_ snapshot: Snapshot) -> (Int, Int) {
        guard snapshot.kind == .image, let data = snapshot.imageData,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return (0, 0) }
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    private static func thumbnail(_ data: Data) -> Data? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
        ] as CFDictionary
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// 记下图片里识别出的文字，供搜索。
    public func setRecognizedText(_ text: String, for id: String) throws {
        let scan = SecretScan(text)
        try queue.sync {
            guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
            var entry = entries[i]
            entry.meta.needsRecognition = false
            // 截图里的密钥同样不进搜索文字。
            if !text.isEmpty { entry.meta.search += "\n" + scan.redacted }
            // 遮住图片，但不当作“纯密码”自动删除：截图里通常还有别的内容。
            if scan.found {
                entry.meta.isSensitive = true
                entry.meta.search += "\n敏感"
            }
            entry.haystack = Self.searchable(entry.meta.search)
            try db.run("UPDATE clips SET meta = ? WHERE id = ?", [.blob(sealMeta(entry.meta, id)), .text(id)])
            entries[i] = entry
        }
    }

    public func touch(_ id: String, at date: Date = .now) throws {
        try queue.sync {
            guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
            try db.run("UPDATE clips SET created = ? WHERE id = ?", [.real(date.timeIntervalSince1970), .text(id)])
            var entry = entries.remove(at: i)
            entry.created = date
            place(entry)
        }
    }

    public func delete(_ id: String) throws {
        try queue.sync { try remove([id]) }
    }

    /// 删除早于 `date` 的记录（nil 表示全部）。放进分组的内容始终保留。
    public func deleteUngrouped(before date: Date? = nil, secretsOnly: Bool = false) throws {
        try queue.sync {
            let grouped = members.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            try remove(entries.filter {
                $0.created < date ?? .distantFuture && !grouped.contains($0.id) && (!secretsOnly || $0.meta.isSecretOnly)
            }.map(\.id))
        }
    }

    /// 先删内容再删索引：中途退出时，启动核对会清掉空索引，而不会让已删的内容复活。
    private func remove(_ ids: [String]) throws {
        var failure: Error?
        for id in ids {
            do {
                try Self.removeFolder(folder(id))
                try db.run("DELETE FROM clips WHERE id = ?", [.text(id)])
                entries.removeAll { $0.id == id }
                for board in members.keys { members[board]?.remove(id) }
            } catch { failure = error }   // 一条删不掉，不能让其余的也留着。
        }
        if let failure { throw failure }
    }

    /// 备份会带上原文件的“锁定”标记和只读权限，直接删除会失败。
    private static func removeFolder(_ url: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: url.path) else { return }
        if (try? files.removeItem(at: url)) != nil { return }
        func unlock(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return }
            lchflags(path, 0)
            guard info.st_mode & S_IFMT == S_IFDIR else { return }
            chmod(path, 0o700)
            for name in (try? files.contentsOfDirectory(atPath: path)) ?? [] { unlock("\(path)/\(name)") }
        }
        unlock(url.path)
        try files.removeItem(at: url)
    }

    // MARK: 读取

    public func clips(matching query: String = "", in board: Int64? = nil, limit: Int = 100) -> [Clip] {
        let words = query.split(whereSeparator: \.isWhitespace).map { Self.searchable(String($0)) }
        return queue.sync {
            let group = board.map { members[$0] ?? [] }
            var found: [Clip] = []
            for entry in entries where group?.contains(entry.id) ?? true {
                guard words.allSatisfy({ Self.contains(entry.haystack, $0) }) else { continue }
                found.append(entry.clip)
                if found.count == limit { break }
            }
            return found
        }
    }

    /// 忽略大小写、全角半角、重音符号，并统一 Unicode 写法（访达给的文件名写法与键盘输入不同）。
    private static func searchable(_ text: String) -> Data {
        Data(text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping.utf8)
    }

    private static func contains(_ haystack: Data, _ needle: Data) -> Bool {
        haystack.withUnsafeBytes { h in
            needle.withUnsafeBytes { n in memmem(h.baseAddress, h.count, n.baseAddress, n.count) != nil }
        }
    }

    public var count: Int { queue.sync { entries.count } }

    public func isSecretOnly(_ id: String) -> Bool {
        queue.sync { entries.first { $0.id == id }?.meta.isSecretOnly ?? false }
    }

    public func imagesAwaitingRecognition() -> [String] {
        queue.sync { entries.filter(\.meta.needsRecognition).map(\.id) }
    }

    /// 可直接写回剪贴板的原始内容；丢失的文件已换成备份。
    public func snapshot(_ id: String) throws -> Snapshot {
        try readEnvelope(id).snapshot.resolvingFiles { index in
            let slot = self.folder(id).appending(path: "files/\(index)")
            return (try? FileManager.default.contentsOfDirectory(at: slot, includingPropertiesForKeys: nil))?.first
        }
    }

    public func thumbnail(_ id: String) -> Data? {
        (try? Data(contentsOf: folder(id).appending(path: "thumb.sealed"))).flatMap { try? vault.open($0, context: "thumb:\(id)") }
    }

    private func readEnvelope(_ id: String) throws -> Envelope {
        try PropertyListDecoder().decode(Envelope.self, from: vault.open(Data(contentsOf: payloadURL(id)), context: "payload:\(id)"))
    }

    private func folders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "items").path)) ?? []).filter { UUID(uuidString: $0) != nil }
    }

    private func folder(_ id: String) -> URL { root.appending(path: "items/\(id)") }
    private func payloadURL(_ id: String) -> URL { folder(id).appending(path: "payload.sealed") }

    // MARK: 分组

    public func boards() throws -> [Board] {
        try queue.sync {
            try db.query("SELECT id, name, color FROM boards ORDER BY id") { ($0.int(0), $0.blob(1), Int($0.int(2))) }
                .map { Board(id: $0.0, name: String(decoding: try vault.open($0.1, context: "board"), as: UTF8.self), colorIndex: $0.2) }
        }
    }

    @discardableResult
    public func addBoard(name: String, colorIndex: Int) throws -> Int64 {
        try queue.sync {
            try db.run("INSERT INTO boards(name, color) VALUES(?,?)", [.blob(sealName(name)), .int(Int64(colorIndex))])
            return db.lastInsertID
        }
    }

    public func updateBoard(_ id: Int64, name: String, colorIndex: Int) throws {
        try queue.sync {
            try db.run("UPDATE boards SET name = ?, color = ? WHERE id = ?", [.blob(sealName(name)), .int(Int64(colorIndex)), .int(id)])
        }
    }

    public func deleteBoard(_ id: Int64) throws {
        try queue.sync {
            try db.run("DELETE FROM boards WHERE id = ?", [.int(id)])
            members[id] = nil
        }
    }

    public func boardIDs(containing clip: String) -> Set<Int64> {
        queue.sync { Set(members.filter { $0.value.contains(clip) }.keys) }
    }

    public func setMembership(_ clip: String, board: Int64, _ member: Bool) throws {
        try queue.sync {
            try db.run(member ? "INSERT OR IGNORE INTO board_clips(board_id, clip_id) VALUES(?,?)"
                              : "DELETE FROM board_clips WHERE board_id = ? AND clip_id = ?", [.int(board), .text(clip)])
            if member { members[board, default: []].insert(clip) } else { members[board]?.remove(clip) }
        }
    }
}
