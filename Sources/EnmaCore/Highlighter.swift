import Foundation

/// Small and language-agnostic: enough colour to read code in a preview.
public enum Highlighter {
    public enum Token: Sendable { case comment, string, number, keyword }
    private static let hashLanguages: Set<String> = ["py", "sh", "bash", "zsh", "rb", "yml", "yaml", "toml", "pl", "r", "conf", "env"]
    private static let words = "func|function|def|class|struct|enum|protocol|interface|type|extension|import|from|export|package|module|const|let|var|val|return|if|else|elif|for|while|do|switch|case|default|break|continue|guard|in|of|is|as|new|try|catch|throw|throws|except|finally|raise|with|async|await|yield|public|private|protected|static|final|override|void|int|bool|string|true|false|nil|null|None|True|False|self|this|super|fn|impl|pub|use|mut|match|where|select|insert|update|delete|and|or|not|then|fi|done|echo"

    public static func tokens(_ s: String, ext: String = "") -> [(NSRange, Token)] {
        let hash = hashLanguages.contains(ext.lowercased()) ? "|#[^\\n]*" : ""
        let pattern = "(//[^\\n]*|/\\*[\\s\\S]*?\\*/\(hash))|(\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*'|`(?:\\\\.|[^`\\\\])*`)|(\\b\\d[\\w.]*\\b)|(\\b(?:\(words))\\b)"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)).map { m in
            let kind: Token = m.range(at: 1).location != NSNotFound ? .comment : m.range(at: 2).location != NSNotFound ? .string
                : m.range(at: 3).location != NSNotFound ? .number : .keyword
            return (m.range, kind)
        }
    }
}
