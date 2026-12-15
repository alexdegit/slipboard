import Foundation

/// 识别密码、API key、私钥、银行卡号、身份证号等。只能识别常见形式，不保证全部命中。
public struct SecretScan: Equatable {
    /// 打码后的文字。
    public let redacted: String
    public let found: Bool
    /// 除了秘密几乎没有别的文字。便条、文章里夹着密码则为 false，这种不应自动删除。
    public let isSecretOnly: Bool

    static let otherTextLimit = 24

    public init(_ text: String) {
        let ranges = Self.ranges(in: text)
        found = !ranges.isEmpty
        isSecretOnly = found && text.utf16.count - ranges.reduce(0) { $0 + $1.length } <= Self.otherTextLimit
        // 是否自动删除按识别到的部分算，打码则宁多勿少：一直遮到引号或空白为止。
        var result = "", position = 0
        let ns = text as NSString
        for found in ranges where NSMaxRange(found) > position {
            let range = Self.extended(found, in: ns)
            // 紧接着上一段遮住的部分，不再重复加圆点。
            guard range.location >= position else { position = max(position, NSMaxRange(range)); continue }
            result += ns.substring(with: NSRange(location: position, length: range.location - position)) + "••••••••"
            position = NSMaxRange(range)
        }
        redacted = result + ns.substring(from: position)
    }

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    /// 整段匹配即为秘密。
    private static let tokens = [
        regex("\\b(sk|pk|rk)[-_](live|test|ant|proj|or|svcacct)?[-_A-Za-z0-9]{20,}"),
        regex("\\b(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|glpat-[A-Za-z0-9_-]{18,})"),
        regex("\\b(AKIA|ASIA)[A-Z0-9]{16}\\b"),
        regex("\\bAIza[A-Za-z0-9_-]{35}"),
        regex("\\b(LTAI|AKID)[A-Za-z0-9]{12,40}\\b"),
        regex("\\bxox[abeprs]-[A-Za-z0-9-]{10,}"),
        regex("\\b(npm_|hf_|dop_v1_|shpat_|r8_)[A-Za-z0-9]{20,}"),
        regex("\\b[0-9]{8,10}:[A-Za-z0-9_-]{35}\\b"),
    ]

    private static let privateKey = regex("-----BEGIN [A-Z ]{0,40}PRIVATE KEY-----")

    /// 多段令牌（JWT、SendGrid）。后半段写成可选、匹配到第 1 组才算数：
    /// 这样每次都会吃掉整段，不会在重复的开头上反复重试。
    private static let segmented = [
        regex("(?<![A-Za-z0-9_])eyJ[A-Za-z0-9_-]{8,}+(\\.eyJ[A-Za-z0-9_-]{8,}+\\.[A-Za-z0-9_-]*+)?+"),
        regex("(?<![A-Za-z0-9_])SG\\.[A-Za-z0-9_-]{16,}+(\\.[A-Za-z0-9_-]{16,}+)?+"),
    ]

    /// 第 1 个捕获组是秘密，前面的是说明文字。
    private static let labelled = [
        // 英文代码里 `password: string` 之类很常见，所以要求值里含数字。
        regex("(?:password|passwd|pwd|passphrase|secret|token|api[_-]?key|access[_-]?key|private[_-]?key)[\"']?\\s*(?:[:=：]|\\bis\\b)\\s*[\"']?((?=[^\\s\"'(){}<>,;]{0,256}[0-9]|[^\\s\"'(){}<>,;]{256})[^\\s\"'(){}<>,;]{6,})", .caseInsensitive),
        regex("(?:密码|口令|密钥|秘钥|验证码)\\s*(?:[:=：]|是|为)\\s*[\"'“]?([\\x21-\\x7e]{4,})"),
        regex("\\bbearer\\s+([A-Za-z0-9._~+/-]{20,}=*)", .caseInsensitive),
        regex("\\b[a-z][a-z0-9+.-]{0,30}://[^\\s/:@]*+:(@?[^\\s/@]++)@", .caseInsensitive),
    ]

    private static let digitRuns = regex("(?<![\\dA-Za-z.])\\d(?:[ -]?\\d){12,18}[Xx]?(?![\\dA-Za-z])")

    private static func ranges(in text: String) -> [NSRange] {
        let ns = text as NSString, all = NSRange(location: 0, length: ns.length)
        var found: [NSRange] = []
        // 匹配引擎遇到极端文本会中途放弃，此时不能当作“没有机密”，整段都按机密处理。
        var aborted = false
        func search(_ regex: NSRegularExpression, group: Int = 0, wholeMatch: Bool = false) -> [NSRange] {
            var ranges: [NSRange] = []
            regex.enumerateMatches(in: text, options: .reportCompletion, range: all) { match, flags, _ in
                if let match, match.range(at: group).location != NSNotFound {
                    ranges.append(wholeMatch ? match.range : match.range(at: group))
                }
                if flags.contains(.internalError) { aborted = true }
            }
            return ranges
        }
        found += tokens.flatMap { search($0) }
        found += segmented.flatMap { search($0, group: 1, wholeMatch: true) }
        found += labelled.flatMap { search($0, group: 1) }
        found += privateKeys(search(privateKey), in: ns)
        found += search(digitRuns).filter {
            let digits = ns.substring(with: $0).filter { $0 != " " && $0 != "-" }
            return isBankCard(digits) || isChineseID(digits)
        }
        if aborted { return [all] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if found.isEmpty, looksLikePassword(trimmed) || looksLikeRandomKey(trimmed) || looksLikeSeedPhrase(trimmed) {
            return [all]
        }
        return merged(found)
    }

    private static let closingQuotes = ["\"": "\"", "'": "'", "“": "”"]

    /// 从私钥开头到它的结尾标记；没有结尾标记就到全文末尾。
    private static func privateKeys(_ headers: [NSRange], in text: NSString) -> [NSRange] {
        var keys: [NSRange] = []
        for header in headers where header.location >= keys.last.map(NSMaxRange) ?? 0 {
            let start = NSMaxRange(header)
            let footer = text.range(of: "-----END [A-Z ]{0,60}-----\\r?\\n?", options: .regularExpression,
                                    range: NSRange(location: start, length: text.length - start))
            let end = footer.location == NSNotFound ? text.length : NSMaxRange(footer)
            keys.append(NSRange(location: header.location, length: end - header.location))
        }
        return keys
    }

    /// 值里可能有识别规则没覆盖的字符，只遮一半等于泄露。带引号的遮到配对引号
    /// （没有配对就遮到行尾），否则遮到空白。已遮住的部分不会再查，所以总耗时与文本长度成正比。
    private static func extended(_ range: NSRange, in text: NSString) -> NSRange {
        let end = NSMaxRange(range), limit = text.length
        if end == limit || text.character(at: end - 1) == 10 { return range }
        func upTo(_ position: Int) -> NSRange { NSRange(location: range.location, length: position - range.location) }

        if range.location > 0,
           let quote = closingQuotes[text.substring(with: NSRange(location: range.location - 1, length: 1))]?.utf16.first {
            var i = range.location
            while i < limit, text.character(at: i) != 10 {
                let c = text.character(at: i)
                if c == quote, i >= end { return upTo(i) }
                i += c == 92 ? 2 : 1   // 反斜杠后的字符（如 \"）属于值本身
            }
            return upTo(max(end, min(i, limit)))
        }
        let space = text.rangeOfCharacter(from: .whitespacesAndNewlines, range: NSRange(location: end, length: limit - end)).location
        return upTo(space == NSNotFound ? limit : space)
    }

    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
        ranges.sorted { $0.location < $1.location }.reduce(into: []) { merged, range in
            if let last = merged.last, NSMaxRange(last) > range.location {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else { merged.append(range) }
        }
    }

    static func isBankCard(_ s: String) -> Bool {
        guard (15...19).contains(s.count), let first = s.first, "23456".contains(first), s.allSatisfy(\.isNumber),
              Set(s).count > 1 else { return false }
        let sum = s.reversed().enumerated().reduce(0) { sum, item in
            let digit = item.element.wholeNumberValue! * (item.offset % 2 == 1 ? 2 : 1)
            return sum + (digit > 9 ? digit - 9 : digit)
        }
        return sum % 10 == 0
    }

    static func isChineseID(_ s: String) -> Bool {
        let body = s.prefix(17).compactMap(\.wholeNumberValue)
        guard s.count == 18, body.count == 17, let month = Int(s.dropFirst(10).prefix(2)), (1...12).contains(month) else { return false }
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        return Array("10X98765432")[zip(body, weights).map(*).reduce(0, +) % 11] == Character(s.suffix(1).uppercased())
    }

    private static func has(_ s: String, _ range: ClosedRange<Character>) -> Int { s.filter(range.contains).count }

    /// 单独复制的一串字符，大小写、数字、符号俱全。
    static func looksLikePassword(_ s: String) -> Bool {
        (8...64).contains(s.count) && s.allSatisfy { ("!"..."~").contains($0) } && !s.contains("://")
            && !s.contains { "()[]{}<>;,'\"`/\\".contains($0) }
            && has(s, "a"..."z") > 0 && has(s, "A"..."Z") > 0 && has(s, "0"..."9") > 0
            && s.contains { "!@#$%^&*+=?~|".contains($0) }
            && s.range(of: "^[^@]+@[^@]+\\.[A-Za-z]{2,}$", options: .regularExpression) == nil
    }

    /// 没有固定前缀的随机密钥。纯小写十六进制不算，避免误伤 git 提交号和 UUID。
    static func looksLikeRandomKey(_ s: String) -> Bool {
        guard (24...200).contains(s.count), s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-+=".contains($0)) }),
              has(s, "a"..."z") >= 3, has(s, "A"..."Z") >= 3, has(s, "0"..."9") >= 3 else { return false }
        func group(_ c: Character) -> Int { c.isNumber ? 0 : c.isUppercase ? 1 : c.isLowercase ? 2 : 3 }
        let switches = zip(s, s.dropFirst()).filter { group($0) != group($1) }.count
        return Double(switches) / Double(s.count) > 0.4
    }

    /// 钱包助记词：恰好 12 或 24 个小写英文单词。
    static func looksLikeSeedPhrase(_ s: String) -> Bool {
        let words = s.split(separator: " ")
        return (words.count == 12 || words.count == 24)
            && words.allSatisfy { (3...8).contains($0.count) && $0.allSatisfy { ("a"..."z").contains($0) } }
    }

    /// 这些文件不做备份，免得原文件删了我们还留着一份。
    static func isSensitiveFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasPrefix(".env") || name.hasPrefix("id_rsa") || name.hasPrefix("id_ed25519") || name.hasPrefix("id_ecdsa")
            || [".npmrc", ".netrc", ".pgpass", "credentials", "credentials.json"].contains(name)
            || ["pem", "key", "p8", "p12", "pfx", "jks", "keystore", "kdbx", "keychain", "keychain-db", "ovpn", "mobileprovision"]
                .contains(url.pathExtension.lowercased())
    }
}
