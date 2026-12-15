import AppKit
import XCTest
@testable import ShiTieCore

final class CoreTests: XCTestCase {
    private var root: URL!
    private var store: ClipStore!
    private var board: NSPasteboard!   // 专用剪贴板，不碰用户正在用的那个
    private let app = SourceApp(id: "com.google.Chrome", name: "Google Chrome")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "shitie-\(UUID().uuidString)")
        store = try ClipStore(root: root)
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
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.thumbnailURL(id).path))
    }

    func testFileUsesOriginalThenBackupAfterDeletion() throws {
        let file = root.appending(path: "报告 a.txt")
        try Data("内容".utf8).write(to: file)
        let id = try store.add(try copy([[(.fileURL, file.dataRepresentation), (.string, Data("报告 a.txt".utf8))]]), from: app)
        XCTAssertEqual(try store.clips().first?.kind, .file)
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
        XCTAssertEqual(try store.clips().map(\.excerpt), ["甲", "乙"])
    }

    func testSearch() throws {
        try store.add(text(String(repeating: "长", count: 2000) + "Ünique 结尾"), from: app)
        try store.add(text("100% done"), from: SourceApp(id: "n", name: "备忘录"))
        let image = try store.add(copy([[(.png, try png(4, 4))]]), from: app)
        try store.addSearchText("发票 Total", to: image)
        XCTAssertEqual(try store.clips(matching: "ünique").count, 1)
        XCTAssertEqual(try store.clips(matching: "结尾 chrome").count, 1)
        XCTAssertEqual(try store.clips(matching: "%").map(\.excerpt), ["100% done"])
        XCTAssertEqual(try store.clips(matching: "发票").map(\.id), [image])
        XCTAssertEqual(try store.clips(matching: "图片").map(\.id), [image])
        XCTAssertEqual(try store.clips(matching: "没有").count, 0)
    }

    func testBoardsKeepClipsWhenClearing() throws {
        let kept = try store.add(text("留"), from: app)
        let gone = try store.add(text("删"), from: app)
        let b = try store.addBoard(name: "实用链接", colorIndex: 1)
        try store.setMembership(kept, board: b, true)
        XCTAssertEqual(try store.clips(in: b).map(\.id), [kept])
        try store.deleteUngrouped()
        XCTAssertEqual(try store.clips().map(\.id), [kept])
        XCTAssertThrowsError(try store.snapshot(gone))
        try store.deleteBoard(b)
        XCTAssertEqual(try store.boardIDs(containing: kept), [])
    }
}
