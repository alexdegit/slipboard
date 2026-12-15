import AppKit
import ShiTieCore
import SwiftUI

enum Theme {
    static let accent = Color(red: 0.05, green: 0.52, blue: 0.50)
    static let boardColors: [Color] = [
        Color(red: 0.86, green: 0.42, blue: 0.28), Color(red: 0.85, green: 0.64, blue: 0.20),
        Color(red: 0.33, green: 0.60, blue: 0.38), Color(red: 0.22, green: 0.50, blue: 0.68),
        Color(red: 0.48, green: 0.40, blue: 0.70), Color(red: 0.74, green: 0.38, blue: 0.55),
    ]

    static func board(_ index: Int) -> Color { boardColors[index % boardColors.count] }

    static func spine(_ kind: ClipKind) -> Color {
        switch kind {
        case .text: return accent
        case .link: return boardColors[3]
        case .image: return boardColors[1]
        case .file: return boardColors[4]
        case .color: return boardColors[5]
        case .other: return .gray
        }
    }

    private static var icons: [String: NSImage] = [:]
    static func icon(for appID: String) -> NSImage {
        if let icon = icons[appID] { return icon }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID)
        let icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)!
        icons[appID] = icon
        return icon
    }

    static func color(hex text: String) -> Color {
        var hex = text.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst().map(String.init)
        if hex.count == 3 { hex = hex.flatMap { [$0, $0] } }
        let value = UInt64(hex.prefix(6).joined(), radix: 16) ?? 0
        return Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

struct Backdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
