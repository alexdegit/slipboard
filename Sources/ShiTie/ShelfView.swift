import ShiTieCore
import SwiftUI

struct ShelfView: View {
    @ObservedObject var model: ShelfModel
    @State private var editing: BoardDraft?

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(.horizontal, 24).frame(height: 54)
            if model.clips.isEmpty { emptyState } else { cards }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                Text(notice).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.8), in: Capsule()).padding(.bottom, 10)
                    .task(id: notice) { try? await Task.sleep(for: .seconds(4)); model.notice = nil }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            SearchField(text: $model.query).frame(width: 240, height: 28)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tab("全部", icon: "tray.full", id: nil)
                    ForEach(model.boards) { board in
                        tab(board.name, color: Theme.board(board.colorIndex), id: board.id)
                            .contextMenu {
                                Button("编辑分组…") { editing = BoardDraft(board) }
                                Button("删除分组", role: .destructive) {
                                    model.attempt { try model.store.deleteBoard(board.id) }
                                    if model.boardID == board.id { model.boardID = nil } else { model.reload() }
                                }
                            }
                    }
                    Button { editing = BoardDraft(nil) } label: {
                        Image(systemName: "plus").frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("新建分组")
                    .popover(item: $editing) { draft in
                        BoardEditor(draft: draft) { save($0); editing = nil }
                    }
                }
            }
            Text("↩ 粘贴   ⇧↩ 纯文本   空格 预览   ⌘⌫ 删除").font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize()
        }
    }

    private func tab(_ name: String, icon: String? = nil, color: Color = .secondary, id: Int64?) -> some View {
        Button { model.boardID = id } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 12)) }
                else { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 5, height: 14) }
                Text(name).font(.system(size: 13, weight: model.boardID == id ? .semibold : .regular))
            }
            .padding(.horizontal, 11).frame(height: 28)
            .background(model.boardID == id ? Color.primary.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var cards: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 16) {
                    ForEach(Array(model.clips.enumerated()), id: \.element.id) { index, clip in
                        CardView(clip: clip, index: index, isSelected: clip.id == model.selectedID, store: model.store)
                            .id(clip.id)
                            .onTapGesture(count: 2) { model.paste(clip, false) }
                            .simultaneousGesture(TapGesture().onEnded { model.selectedID = clip.id })
                            .onDrag { dragProvider(clip) }
                            .contextMenu { menu(clip) }
                            .onAppear { model.loadMore(after: clip) }
                    }
                }.padding(.horizontal, 24).padding(.vertical, 12)
            }
            .onChange(of: model.selectedID) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: model.query.isEmpty ? "doc.on.clipboard" : "magnifyingglass").font(.system(size: 30)).foregroundStyle(.tertiary)
            Text(!model.query.isEmpty ? "没有找到“\(model.query)”"
                 : model.boardID != nil ? "分组还是空的。右键任意卡片即可加入" : "复制任何内容，它就会出现在这里")
                .foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 30)
    }

    @ViewBuilder private func menu(_ clip: Clip) -> some View {
        Button("粘贴") { model.paste(clip, false) }
        if [.text, .link, .color].contains(clip.kind) { Button("粘贴为纯文本") { model.paste(clip, true) } }
        Button("复制") { model.copy(clip) }
        Button("预览") { model.selectedID = clip.id; model.previewing = true }
        if !model.boards.isEmpty {
            let current = (try? model.store.boardIDs(containing: clip.id)) ?? []
            Menu("分组") {
                ForEach(model.boards) { board in
                    Toggle(board.name, isOn: Binding(get: { current.contains(board.id) }, set: { _ in model.toggle(clip, in: board) }))
                }
            }
        }
        Divider()
        Button("删除", role: .destructive) { model.delete(clip) }
    }

    private func dragProvider(_ clip: Clip) -> NSItemProvider {
        guard let snapshot = try? model.store.snapshot(clip.id) else { return NSItemProvider() }
        if let url = snapshot.fileURLs.first { return NSItemProvider(object: url as NSURL) }
        if clip.kind == .image, let image = snapshot.imageData.flatMap(NSImage.init(data:)) { return NSItemProvider(object: image) }
        return NSItemProvider(object: (snapshot.plainText ?? "") as NSString)
    }

    private func save(_ draft: BoardDraft) {
        model.attempt {
            if let id = draft.boardID {
                try model.store.updateBoard(id, name: draft.name, colorIndex: draft.colorIndex)
            } else {
                try model.store.addBoard(name: draft.name, colorIndex: draft.colorIndex)
            }
        }
        model.reload()
    }
}

struct BoardDraft: Identifiable {
    let id = UUID()
    let boardID: Int64?
    var name: String
    var colorIndex: Int

    init(_ board: Board?) {
        boardID = board?.id
        name = board?.name ?? ""
        colorIndex = board?.colorIndex ?? 0
    }
}

struct BoardEditor: View {
    @State var draft: BoardDraft
    let onSave: (BoardDraft) -> Void
    @FocusState private var focused: Bool

    private var isValid: Bool { !draft.name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("分组名称", text: $draft.name).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if isValid { onSave(draft) } }
            HStack(spacing: 8) {
                ForEach(Theme.boardColors.indices, id: \.self) { i in
                    Button { draft.colorIndex = i } label: {
                        RoundedRectangle(cornerRadius: 5).fill(Theme.board(i)).frame(width: 22, height: 22)
                            .overlay { if draft.colorIndex == i { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) } }
                    }.buttonStyle(.plain).accessibilityLabel("颜色 \(i + 1)")
                }
            }
            Button(draft.boardID == nil ? "新建分组" : "保存") { onSave(draft) }.disabled(!isValid).frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(14).frame(width: 220).onAppear { focused = true }
    }
}

/// 面板打开期间始终是焦点，所以直接打字（包括中文输入法）就能搜索。
struct SearchField: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "直接输入即可搜索"
        field.focusRingType = .none
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        let isComposing = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if field.stringValue != text, !isComposing { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField
        init(_ parent: SearchField) { self.parent = parent }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }
    }
}
