import AppKit
import ShiTieCore

final class ShelfModel: ObservableObject {
    static let pageSize = 80

    @Published private(set) var clips: [Clip] = []
    @Published private(set) var boards: [Board] = []
    @Published var selectedID: String?
    @Published var query = "" { didSet { if query != oldValue { resetList() } } }
    @Published var boardID: Int64? { didSet { if boardID != oldValue { resetList() } } }
    @Published var previewing = false
    @Published var notice: String?

    let store: ClipStore
    var paste: (Clip, _ plain: Bool) -> Void = { _, _ in }
    var copy: (Clip) -> Void = { _ in }
    private var limit = pageSize

    init(store: ClipStore) { self.store = store }

    var selected: Clip? { clips.first { $0.id == selectedID } }

    func prepareToShow() {
        query = ""
        boardID = nil
        previewing = false
        resetList()
    }

    private func resetList() {
        limit = Self.pageSize
        selectedID = nil
        reload()
    }

    func reload() {
        attempt {
            boards = try store.boards()
            clips = try store.clips(matching: query, in: boardID, limit: limit)
        }
        if selected == nil { selectedID = clips.first?.id }
    }

    func loadMore(after clip: Clip) {
        guard clip.id == clips.last?.id, clips.count == limit else { return }
        limit += Self.pageSize
        reload()
    }

    func move(_ step: Int) {
        guard let i = clips.firstIndex(where: { $0.id == selectedID }) else { return }
        selectedID = clips[min(max(i + step, 0), clips.count - 1)].id
    }

    func cycleBoard(_ step: Int) {
        let all: [Int64?] = [nil] + boards.map(\.id)
        let i = all.firstIndex(of: boardID) ?? 0
        boardID = all[(i + step + all.count) % all.count]
    }

    func delete(_ clip: Clip) {
        let i = clips.firstIndex(of: clip) ?? 0
        attempt { try store.delete(clip.id) }
        reload()
        if !clips.isEmpty, selectedID == nil || i > 0 { selectedID = clips[min(i, clips.count - 1)].id }
    }

    func toggle(_ clip: Clip, in board: Board) {
        attempt {
            let isMember = try store.boardIDs(containing: clip.id).contains(board.id)
            try store.setMembership(clip.id, board: board.id, !isMember)
        }
        reload()
    }

    func attempt(_ body: () throws -> Void) {
        do { try body() } catch {
            NSLog("拾贴：\(error)")
            notice = "出错了：\(error)"
        }
    }
}
