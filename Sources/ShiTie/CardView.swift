import QuickLookThumbnailing
import ShiTieCore
import SwiftUI
import UniformTypeIdentifiers

/// 纸签：左侧书脊标明类型，右上折角。
struct CardView: View {
    static let size = CGSize(width: 232, height: 238)

    let clip: Clip
    let index: Int
    let isSelected: Bool
    let store: ClipStore

    var body: some View {
        HStack(spacing: 0) {
            Theme.spine(clip.kind).frame(width: 6)
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 9)
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
                footer.padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(SlipShape())
        .overlay(alignment: .topTrailing) {
            FoldShape().fill(Theme.spine(clip.kind).opacity(0.45)).frame(width: SlipShape.fold, height: SlipShape.fold)
        }
        .overlay(SlipShape().stroke(isSelected ? Theme.accent : .primary.opacity(0.10), lineWidth: isSelected ? 3 : 1))
        .shadow(color: .black.opacity(isSelected ? 0.22 : 0.08), radius: isSelected ? 10 : 4, y: isSelected ? 5 : 2)
        .frame(width: Self.size.width, height: Self.size.height)
        .offset(y: isSelected ? -5 : 0)
        .animation(.easeOut(duration: 0.12), value: isSelected)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(clip.isSensitive ? "敏感" : "")\(clip.kind.label)，来自\(clip.appName)，\(clip.excerpt.prefix(80))")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: Theme.icon(for: clip.appID)).resizable().frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(clip.kind.label)
                    if clip.isSensitive { Image(systemName: "lock.fill").font(.system(size: 10)).help("含密码或密钥，已打码") }
                }.font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.spine(clip.kind))
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    Text(Self.age(clip.created, now: context.date)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch clip.kind {
        case .text, .other:
            Text(clip.excerpt).font(.system(size: 12.5)).lineSpacing(2).padding(.horizontal, 12)
        case .link:
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "link").font(.system(size: 22)).foregroundStyle(Theme.spine(.link))
                Text(URL(string: clip.excerpt)?.host() ?? "").font(.system(size: 14, weight: .semibold)).lineLimit(2)
                Text(clip.excerpt).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(5)
            }.padding(.horizontal, 12)
        case .color:
            Theme.color(hex: clip.excerpt).overlay(
                Text(clip.excerpt.uppercased()).font(.system(size: 15, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 4).background(.regularMaterial, in: Capsule()))
        case .image where clip.isSensitive:
            VStack(spacing: 8) {
                Image(systemName: "lock.fill").font(.system(size: 24))
                Text("图片里有密码或密钥").font(.system(size: 12))
            }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .image:
            Thumbnail(id: clip.id, store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(0.04))
        case .file:
            FileContent(paths: clip.excerpt.components(separatedBy: "\n"), count: clip.count)
        }
    }

    private var footer: some View {
        HStack {
            Text(detail).lineLimit(1)
            Spacer()
            if index < 9 { Text("⌘\(index + 1)").monospacedDigit() }
        }.font(.system(size: 11)).foregroundStyle(.secondary)
    }

    private var detail: String {
        switch clip.kind {
        case .image: return "\(clip.width) × \(clip.height)"
        case .file: return "\(clip.count) 个文件"
        case .other: return "\(clip.appName) 专用格式"
        default: return "\(clip.count.formatted()) 个字符"
        }
    }

    static func age(_ date: Date, now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        switch seconds {
        case ..<10: return "刚刚"
        case ..<60: return "\(seconds) 秒前"
        case ..<3600: return "\(seconds / 60) 分钟前"
        case ..<86400: return "\(seconds / 3600) 小时前"
        case ..<(86400 * 7): return "\(seconds / 86400) 天前"
        default: return date.formatted(.dateTime.year().month().day())
        }
    }
}

struct SlipShape: Shape {
    static let fold: CGFloat = 18
    func path(in r: CGRect) -> Path {
        let c: CGFloat = 8
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - Self.fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + Self.fold))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: c)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: c)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: c)
        p.closeSubpath()
        return p
    }
}

struct FoldShape: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: r.origin)
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
    }
}

struct Thumbnail: View {
    let id: String
    let store: ClipStore
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() } else { Color.clear }
        }
        .task(id: id) {
            let data = await Task.detached { [store, id] in store.thumbnail(id) }.value
            image = data.flatMap(NSImage.init(data:))
        }
    }
}

struct FileContent: View {
    let paths: [String]
    let count: Int
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: paths[0])).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(count > 1 ? "\(name(0)) 等 \(count) 个" : name(0))
                .font(.system(size: 12, weight: .medium)).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity)
        .task(id: paths) {
            guard Self.hasVisualPreview(paths[0]) else { return }
            let request = QLThumbnailGenerator.Request(
                fileAt: URL(filePath: paths[0]), size: CGSize(width: 200, height: 130), scale: 2, representationTypes: .thumbnail)
            // 没有缩略图的文件类型会报错，此时保留系统图标。
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }

    /// 文本类文件的缩略图缩小后近乎空白，不如图标好认。
    private static func hasVisualPreview(_ path: String) -> Bool {
        guard let type = UTType(filenameExtension: (path as NSString).pathExtension) else { return false }
        return [.image, .audiovisualContent, .pdf, .presentation].contains { type.conforms(to: $0) }
    }

    private func name(_ i: Int) -> String { (paths[i] as NSString).lastPathComponent }
}
