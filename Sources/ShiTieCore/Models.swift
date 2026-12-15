import Foundation

public enum ClipKind: String, Codable, CaseIterable {
    case text, link, image, file, color, other

    public var label: String {
        switch self {
        case .text: return "文本"
        case .link: return "链接"
        case .image: return "图片"
        case .file: return "文件"
        case .color: return "颜色"
        case .other: return "其他"
        }
    }
}

public struct Clip: Identifiable, Equatable {
    public let id: String
    public var created: Date
    /// 含密码、密钥等，`excerpt` 已打码。
    public let isSensitive: Bool
    public let kind: ClipKind
    public let appID: String
    public let appName: String
    /// 卡片上显示的开头部分；完整内容在 payload 里。
    public let excerpt: String
    /// 文本为字符数，文件为文件数。
    public let count: Int
    public let width: Int
    public let height: Int
}

public struct Board: Identifiable, Equatable {
    public let id: Int64
    public let name: String
    public let colorIndex: Int
}

public struct SourceApp: Codable, Equatable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}
