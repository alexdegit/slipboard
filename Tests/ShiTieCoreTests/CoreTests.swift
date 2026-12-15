import AppKit
import CryptoKit
import XCTest
@testable import ShiTieCore

final class CoreTests: XCTestCase {
    private var root: URL!
    private var store: ClipStore!
    private let vault = Vault(key: SymmetricKey(size: .bits256))
    private var board: NSPasteboard!   // 专用剪贴板，不碰用户正在用的那个
    private let app = SourceApp(id: "com.google.Chrome", name: "Google Chrome")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "shitie-\(UUID().uuidString)")
        store = try ClipStore(root: root, vault: vault)
        board = NSPasteboard.withUniqueName()
    }

    override func tearDownWithError() throws {
        board.releaseGlobally()
        try FileManager.default.removeItem(at: root)
    }

    private func copy(_ items: [[(NSPasteboard.PasteboardType, Data)]]) throws -> Snapshot {
        board.clearContents()
        board.writeObjects(items.map { reps in
            let item = NSPasteboardItem()
            reps.forEach { item.setData($0.1, forType: $0.0) }
            return item
        })
        return try XCTUnwrap(Snapshot(pasteboard: board))
    }

    private func text(_ s: String) throws -> Snapshot { try copy([[(.string, Data(s.utf8))]]) }

    private func png(_ w: Int, _ h: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testEveryFormatSurvivesRoundTripByteForByte() throws {
        let original = try copy([
            [(.html, Data("<b>粗体</b>".utf8)), (.rtf, Data("{\\rtf1\\b hi}".utf8)), (.string, Data("粗体".utf8)),
             (.init("com.example.private"), Data([0, 255, 1]))],
            [(.string, Data("第二项".utf8))],
        ])
        let id = try store.add(original, from: app)
        let restored = try store.snapshot(id)
        XCTAssertEqual(restored, original)
        restored.write(to: board)
        let again = try XCTUnwrap(Snapshot(pasteboard: board))
        XCTAssertEqual(again.items.map { $0.prefix(4).map(\.data) }, original.items.map { $0.prefix(4).map(\.data) })
    }

    func testImageBytesAndSizeAreKept() throws {
        let data = try png(1774, 378)
        let id = try store.add(try copy([[(.png, data)]]), from: app)
        let clip = try XCTUnwrap(store.clips().first)
        XCTAssertEqual(clip.kind, .image)
        XCTAssertEqual([clip.width, clip.height], [1774, 378])
        XCTAssertEqual(try store.snapshot(id).data(.png), data)
        XCTAssertNotNil(store.thumbnail(id).flatMap(NSImage.init(data:)))
    }

    func testFileUsesOriginalThenBackupAfterDeletion() throws {
        let file = root.appending(path: "报告 a.txt")
        try Data("内容".utf8).write(to: file)
        let id = try store.add(try copy([[(.fileURL, file.dataRepresentation), (.string, Data("报告 a.txt".utf8))]]), from: app)
        XCTAssertEqual(store.clips().first?.kind, .file)
        XCTAssertEqual(try store.snapshot(id).fileURLs.map(\.path), [file.path])

        try FileManager.default.removeItem(at: file)
        let saved = try XCTUnwrap(store.snapshot(id).fileURLs.first)
        XCTAssertEqual(saved.lastPathComponent, "报告 a.txt")
        XCTAssertEqual(try Data(contentsOf: saved), Data("内容".utf8))
    }

    func testKinds() throws {
        XCTAssertEqual(try text("你好 https://a.com").kind, .text)
        XCTAssertEqual(try text("https://a.com/x?y=1").kind, .link)
        XCTAssertEqual(try text("#FF8800").kind, .color)
    }

    func testSecretsAreNotRecorded() {
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("hunter2", forType: .string)
        item.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        board.writeObjects([item])
        XCTAssertNil(Snapshot(pasteboard: board))
    }

    func testDuplicateMovesToFront() throws {
        let first = try store.add(text("甲"), from: app, at: Date(timeIntervalSince1970: 1))
        try store.add(text("乙"), from: app, at: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(try store.add(text("甲"), from: app, at: Date(timeIntervalSince1970: 3)), first)
        XCTAssertEqual(store.clips().map(\.excerpt), ["甲", "乙"])
    }

    func testSearch() throws {
        try store.add(text(String(repeating: "长", count: 2000) + "Ünique 结尾"), from: app)
        try store.add(text("100% done"), from: SourceApp(id: "n", name: "备忘录"))
        let image = try store.add(copy([[(.png, try png(4, 4))]]), from: app)
        try store.setRecognizedText("发票 Total", for: image)
        XCTAssertEqual(store.clips(matching: "ünique").count, 1)
        XCTAssertEqual(store.clips(matching: "结尾 chrome").count, 1)
        XCTAssertEqual(store.clips(matching: "%").map(\.excerpt), ["100% done"])
        XCTAssertEqual(store.clips(matching: "发票").map(\.id), [image])
        XCTAssertEqual(store.clips(matching: "图片").map(\.id), [image])
        XCTAssertEqual(store.clips(matching: "没有").count, 0)
    }

    func testBoardsKeepClipsWhenClearing() throws {
        let kept = try store.add(text("留"), from: app)
        let gone = try store.add(text("删"), from: app)
        let b = try store.addBoard(name: "实用链接", colorIndex: 1)
        try store.setMembership(kept, board: b, true)
        XCTAssertEqual(store.clips(in: b).map(\.id), [kept])
        try store.deleteUngrouped()
        XCTAssertEqual(store.clips().map(\.id), [kept])
        XCTAssertThrowsError(try store.snapshot(gone))
        try store.deleteBoard(b)
        XCTAssertEqual(store.boardIDs(containing: kept), [])
    }

    // MARK: 搜索

    func testSearchIgnoresWidthAccentsAndUnicodeForm() throws {
        try store.add(text("Cafe\u{301} ＡＰＩ 한글".decomposedStringWithCanonicalMapping), from: app)
        for query in ["café", "cafe", "API", "ａｐｉ", "한글", "chrome 한글"] {
            XCTAssertEqual(store.clips(matching: query).count, 1, query)
        }
    }

    func testSearchReachesOldestOfManyQuickly() throws {
        try store.add(text("最早的一条 needle"), from: app, at: Date(timeIntervalSince1970: 0))
        for i in 1...3000 { try store.add(text("第 \(i) 条 " + String(repeating: "填充内容", count: 100)), from: app, at: Date(timeIntervalSince1970: Double(i))) }
        let start = Date()
        XCTAssertEqual(store.clips(matching: "needle").map(\.excerpt), ["最早的一条 needle"])
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
        XCTAssertEqual(store.clips(limit: 80).first?.excerpt.hasPrefix("第 3000 条"), true)
        try reopen()
        XCTAssertEqual(store.count, 3001)
        XCTAssertEqual(store.clips(matching: "needle").count, 1)
    }

    // MARK: 保留

    private func reopen() throws {
        store = nil
        store = try ClipStore(root: root, vault: vault)
    }

    private func item(_ id: String, _ file: String = "") -> URL { root.appending(path: "items/\(id)/\(file)") }

    func testEverythingSurvivesRestart() throws {
        let a = try store.add(text("甲"), from: app, at: Date(timeIntervalSince1970: 1))
        let image = try store.add(copy([[(.png, png(8, 8))]]), from: app, at: Date(timeIntervalSince1970: 2))
        try store.setRecognizedText("图中字", for: image)
        let b = try store.addBoard(name: "工作", colorIndex: 2)
        try store.setMembership(a, board: b, true)
        let before = store.clips()
        try reopen()
        XCTAssertEqual(store.clips(), before)
        XCTAssertEqual(store.clips(matching: "图中字").map(\.id), [image])
        XCTAssertEqual(store.imagesAwaitingRecognition(), [])
        XCTAssertEqual(try store.boards().map(\.name), ["工作"])
        XCTAssertEqual(store.clips(in: b).map(\.id), [a])
    }

    func testCorruptIndexIsRebuiltFromContent() throws {
        let snapshot = try text("重要内容")
        let id = try store.add(snapshot, from: app, at: Date(timeIntervalSince1970: 5))
        store = nil
        try Data(repeating: 7, count: 9000).write(to: root.appending(path: "index.sqlite"))
        try reopen()
        XCTAssertEqual(store.clips(matching: "重要").map(\.id), [id])
        XCTAssertEqual(store.clips().first?.created, Date(timeIntervalSince1970: 5))
        XCTAssertEqual(try store.snapshot(id), snapshot)
    }

    func testInterruptedSaveAndDelete() throws {
        let saved = try store.add(text("已写内容未写索引"), from: app)
        let deleted = try store.add(text("已删内容未删索引"), from: app)
        let db = try Database(path: root.appending(path: "index.sqlite").path)
        try db.run("DELETE FROM clips WHERE id = ?", [.text(saved)])
        try FileManager.default.removeItem(at: item(deleted))
        try reopen()
        XCTAssertEqual(store.clips().map(\.id), [saved])
    }

    func testWrongKeyChangesNothing() throws {
        let id = try store.add(text("甲"), from: app)
        store = nil
        let other = Vault(key: SymmetricKey(size: .bits256))
        XCTAssertThrowsError(try ClipStore(root: root, vault: other)) { XCTAssertEqual($0 as? StoreError, .wrongKey) }
        // 索引也没了时，同样不能用错误的密钥覆盖。
        try FileManager.default.removeItem(at: root.appending(path: "index.sqlite"))
        XCTAssertTrue(ClipStore.hasEncryptedHistory(at: root))
        XCTAssertThrowsError(try ClipStore(root: root, vault: other)) { XCTAssertEqual($0 as? StoreError, .wrongKey) }
        try reopen()
        XCTAssertEqual(store.clips().map(\.id), [id])
    }

    func testSecondProcessCannotOpenSameHistory() {
        XCTAssertThrowsError(try ClipStore(root: root, vault: vault)) { XCTAssertEqual($0 as? StoreError, .alreadyOpen) }
    }

    func testMigratesPlaintextHistory() throws {
        let snapshot = try text("旧版内容")
        store = nil
        try FileManager.default.removeItem(at: root.appending(path: "index.sqlite"))
        let id = UUID().uuidString
        try FileManager.default.createDirectory(at: item(id), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(snapshot).write(to: item(id, "payload.plist"))
        do {
            let old = try Database(path: root.appending(path: "history.sqlite").path)
            try old.run("CREATE TABLE clips(id TEXT, created REAL, app_id TEXT, app_name TEXT)")
            try old.run("CREATE TABLE boards(id INTEGER, name TEXT, color INTEGER)")
            try old.run("CREATE TABLE board_clips(board_id INTEGER, clip_id TEXT)")
            try old.run("INSERT INTO clips VALUES(?, 9, 'a', '旧应用')", [.text(id)])
            try old.run("INSERT INTO boards VALUES(4, '链接', 1)")
            try old.run("INSERT INTO board_clips VALUES(4, ?)", [.text(id)])
        }
        try reopen()
        XCTAssertEqual(try store.snapshot(id), snapshot)
        XCTAssertEqual(store.clips(matching: "旧应用", in: 4).map(\.id), [id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "history.sqlite").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item(id, "payload.plist").path))
    }

    // MARK: 隐私

    func testNothingReadableOnDisk() throws {
        let secret = "PLAINTEXTMARKER标记"
        let id = try store.add(text(secret), from: SourceApp(id: "x", name: secret))
        let image = try store.add(copy([[(.png, png(9, 9))]]), from: app)
        try store.setRecognizedText(secret, for: image)
        try store.addBoard(name: secret, colorIndex: 0)
        try store.delete(id)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])!.compactMap { $0 as? URL }
        for file in files {
            guard let data = try? Data(contentsOf: file) else { continue }
            XCTAssertNil(data.range(of: Data("PLAINTEXTMARKER".utf8)), file.lastPathComponent)
            XCTAssertNil(data.range(of: Data([0x89, 0x50, 0x4E, 0x47])), file.lastPathComponent)
        }
        XCTAssertGreaterThan(files.count, 3)
    }

    func testSecretIsMaskedUnsearchableButStillPastes() throws {
        let key = "sk-ant-" + String(repeating: "aB3dE5fG", count: 5)
        let id = try store.add(text(key), from: app)
        let clip = try XCTUnwrap(store.clips().first)
        XCTAssertTrue(clip.isSensitive)
        XCTAssertFalse(clip.excerpt.contains("aB3"))
        XCTAssertEqual(store.clips(matching: "aB3dE5").count, 0)
        XCTAssertEqual(store.clips(matching: "敏感").count, 1)
        XCTAssertEqual(try store.snapshot(id).plainText, key)
    }

    func testOnlyOldUngroupedSecretsExpire() throws {
        let old = Date(timeIntervalSince1970: 100)
        let pinned = try store.add(text("密码：abc12345"), from: app, at: old)
        try store.add(text("password=hunter22"), from: app, at: old)
        let plain = try store.add(text("普通文字"), from: app, at: old)
        let long = try store.add(text(String(repeating: "长文。", count: 200) + "password=hunter22"), from: app, at: old)
        let fresh = try store.add(text("password=hunter33"), from: app)
        let b = try store.addBoard(name: "留", colorIndex: 0)
        try store.setMembership(pinned, board: b, true)
        try store.deleteUngrouped(before: Date(timeIntervalSince1970: 1000), secretsOnly: true)
        XCTAssertEqual(Set(store.clips().map(\.id)), [pinned, plain, long, fresh])
    }

    func testConcealedWriteIsSkippedByClipboardTools() throws {
        try text("x").write(to: board, concealed: true)
        XCTAssertEqual(board.string(forType: .string), "x")
        XCTAssertNil(Snapshot(pasteboard: board))
    }

    func testKeyFilesAreNotBackedUp() throws {
        let folder = root.appending(path: "项目")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("A=1".utf8).write(to: folder.appending(path: ".env"))
        XCTAssertFalse(ClipStore.canBackUp([folder], limit: 1000))
        try FileManager.default.removeItem(at: folder.appending(path: ".env"))
        XCTAssertTrue(ClipStore.canBackUp([folder], limit: 1000))
    }

    func testImageWithSecretIsMarkedButNotAutoDeleted() throws {
        let id = try store.add(copy([[(.png, png(7, 7))]]), from: app, at: Date(timeIntervalSince1970: 1))
        try store.setRecognizedText("登录信息 密码：abcd1234", for: id)
        XCTAssertEqual(store.clips().first?.isSensitive, true)
        XCTAssertEqual(store.clips(matching: "abcd1234").count, 0)
        XCTAssertEqual(store.clips(matching: "登录信息").count, 1)
        try store.deleteUngrouped(before: .now, secretsOnly: true)
        XCTAssertEqual(store.count, 1)
    }

    func testLockedBackupDoesNotBlockDeletion() throws {
        let file = root.appending(path: "锁定.txt")
        try Data("x".utf8).write(to: file)
        XCTAssertEqual(chflags(file.path, UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(file.path, 0) }
        try store.add(copy([[(.fileURL, file.dataRepresentation)]]), from: app)
        try store.add(text("另一条"), from: app)
        try store.deleteUngrouped()
        XCTAssertEqual(store.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "items").path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testMigrationLeavesNoPlaintextOrKeyFiles() throws {
        store = nil
        let id = UUID().uuidString, orphan = UUID().uuidString
        for folder in [item(id, "files/0"), item(orphan)] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try PropertyListEncoder().encode(text("甲")).write(to: item(id, "payload.plist"))
        try Data("k".utf8).write(to: item(id, "files/0/server.pem"))
        try Data("残留".utf8).write(to: item(orphan, "payload.plist"))
        do {
            let old = try Database(path: root.appending(path: "history.sqlite").path)
            try old.run("CREATE TABLE clips(id TEXT, created REAL, app_id TEXT, app_name TEXT)")
            try old.run("CREATE TABLE boards(id INTEGER, name TEXT, color INTEGER)")
            try old.run("CREATE TABLE board_clips(board_id INTEGER, clip_id TEXT)")
            try old.run("INSERT INTO clips VALUES(?, 9, 'a', 'b')", [.text(id)])
        }
        try reopen()
        XCTAssertEqual(store.clips().map(\.id), [id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: item(orphan).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item(id, "files").path))
    }

    func testTransientContentFollowsSetting() {
        for type in Snapshot.transientTypes {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString("临时", forType: .string)
            item.setData(Data(), forType: .init(type))
            board.writeObjects([item])
            XCTAssertNil(Snapshot(pasteboard: board), type)
            XCTAssertNotNil(Snapshot(pasteboard: board, ignoringTransient: false), type)
        }
    }

    func testContainsSecret() throws {
        XCTAssertTrue(try text("密码：abcd1234").containsSecret)
        XCTAssertFalse(try text("普通文字").containsSecret)
        XCTAssertFalse(try copy([[(.fileURL, URL(filePath: "/tmp/password=abc123").dataRepresentation)]]).containsSecret)
    }
}
