import ShiTieCore
import SwiftUI

struct PreviewView: View {
    @ObservedObject var model: ShelfModel

    var body: some View {
        if let clip = model.selected {
            VStack(spacing: 0) {
                HStack {
                    Image(nsImage: Theme.icon(for: clip.appID)).resizable().frame(width: 20, height: 20)
                    Text(clip.appName).font(.headline)
                    Spacer()
                    Text(clip.created.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                }.padding(14)
                Divider()
                PreviewContent(clip: clip, store: model.store).id(clip.id).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.12)))
        }
    }
}

private struct PreviewContent: View {
    let clip: Clip
    let store: ClipStore
    @State private var snapshot: Snapshot?
    @State private var error: String?
    @State private var isRevealed = false

    var body: some View {
        Group {
            if let error { Text(error).foregroundStyle(.secondary) }
            else if let snapshot { content(snapshot) }
            else { ProgressView() }
        }
        .task {
            let id = clip.id, store = store
            do { snapshot = try await Task.detached { try store.snapshot(id) }.value }
            catch { self.error = "读取失败：\(error.localizedDescription)" }
        }
    }

    @ViewBuilder private func content(_ snapshot: Snapshot) -> some View {
        switch clip.kind {
        case .image where clip.isSensitive && !isRevealed:
            VStack(spacing: 12) {
                Label("图片里有密码或密钥", systemImage: "lock.fill").foregroundStyle(.secondary)
                Button("显示原图") { isRevealed = true }
            }
        case .image:
            if let image = snapshot.imageData.flatMap(NSImage.init(data:)) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: image.size.width, maxHeight: image.size.height).padding(16)
            }
        case .file:
            List(Array(snapshot.fileURLs.enumerated()), id: \.offset) { _, url in
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 28, height: 28)
                    VStack(alignment: .leading) {
                        Text(url.lastPathComponent)
                        Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        case .color: Theme.color(hex: clip.excerpt)
        case _ where clip.isSensitive && !isRevealed:
            VStack(spacing: 0) {
                TextPreview(rich: nil, plain: SecretScan(snapshot.plainText ?? "").redacted)
                Button("显示原文") { isRevealed = true }.padding(12)
            }
        default: TextPreview(rich: snapshot.richText, plain: snapshot.plainText ?? clip.excerpt)
        }
    }
}

private struct TextPreview: NSViewRepresentable {
    let rich: NSAttributedString?
    let plain: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.textContainerInset = NSSize(width: 14, height: 14)
        if let rich {
            // 富文本自带颜色，固定用浅色底才能如实显示。
            view.appearance = NSAppearance(named: .aqua)
            view.backgroundColor = .white
            view.textStorage?.setAttributedString(rich)
        } else {
            view.font = .systemFont(ofSize: 14)
            view.string = plain
        }
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}
