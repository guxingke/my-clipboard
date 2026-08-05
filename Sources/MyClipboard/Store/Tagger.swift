import Foundation

// 捕获时对纯文本内容做模式识别，命中即贴对应标签。
// 规则表驱动：加规则 = 在 rules 里加一行
enum Tagger {
    private static let rules: [(tag: String, pattern: String, options: NSRegularExpression.Options)] = [
        // JWT：三段 base64url，头两段均为 eyJ 开头（{"typ"/{"alg）
        ("JWT", #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+\b"#, []),
        // 常见 API key 形态
        ("Token", #"\b(?:sk-[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16})\b"#, []),
        // ssh/scp/sftp user@host 命令行
        ("SSH", #"(?m)^\s*(?:ssh|scp|sftp)\s+\S+@\S+"#, []),
        // 数据库/缓存 DSN
        ("连接串", #"\b(?:mysql|redis|postgres(?:ql)?|mongodb(?:\+srv)?)://\S+"#, [.caseInsensitive]),
        ("URL", #"\bhttps?://\S+"#, [.caseInsensitive]),
        ("邮箱", #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#, []),
        ("IP", #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, []),
        ("UUID", #"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, [.caseInsensitive]),
        // #RRGGBB / #RGB
        ("颜色", #"(?<![\w#])#(?:[0-9a-f]{6}|[0-9a-f]{3})\b"#, [.caseInsensitive]),
    ]

    private static let compiled: [(tag: String, re: NSRegularExpression)] = rules.map {
        (tag: $0.tag, re: try! NSRegularExpression(pattern: $0.pattern, options: $0.options))
    }

    // 返回命中的标签名（按规则表顺序，去重由表本身保证）
    static func infer(_ text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return compiled.compactMap { $0.re.firstMatch(in: text, range: range) != nil ? $0.tag : nil }
    }
}
