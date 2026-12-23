import Foundation

enum CodeDetector {
    private static let codeDeclarationRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:public|private|internal|fileprivate|open|static|final|export|default|async|abstract|pub)\s+)*(?:func|function|def|fn)\s+[A-Za-z_]\w*\s*[<(]|^(?:(?:public|private|internal|fileprivate|open|final|export|abstract|pub)\s+)*(?:struct|class|enum|protocol|interface|trait|impl)\s+[A-Za-z_]\w*[\s:{<(]|^(?:export\s+)?(?:const|let|var)\s+[A-Za-z_{\[][A-Za-z0-9_\s,}\]:?<>]*=\s*\S|^(?:@testable\s+)?import\s+(?:\{[^}]+\}|[A-Za-z_*][A-Za-z0-9_.*]*)(?:\s+from\s+["'][^"']+["'])?;?$|^#(?:include|define|pragma|ifdef|ifndef|endif)\b|^@(?:MainActor|Observable|State|Published|Binding|Environment|ViewBuilder|available|objc|discardableResult)\b"#
    )

    private static let shellCommandRegex = try! NSRegularExpression(
        pattern: #"^(?:\$\s+[A-Za-z0-9_./~-]+\b|export\s+[A-Za-z_][A-Za-z0-9_]*=|(?:git|swift|npm|npx|yarn|pnpm|bun|cargo|python|python3|pip|pip3|brew|docker|kubectl|curl|wget|ssh|scp|rsync|chmod|chown|mkdir|rm|cp|mv|ls|cat|grep|rg|sed|awk|find|tar|make|cmake|xcodebuild|codesign|plutil|defaults|launchctl|sudo)\s+(?:-[A-Za-z0-9-]+|\+[rwxXst]+|\./|\~/|/|.*(?:\s--?[A-Za-z0-9]|\s\|\s|\s&&\s|\s\|\|\s|>\s*/|\$\()|(?:status|diff|log|commit|checkout|switch|branch|push|pull|fetch|merge|rebase|clone|add|stash|reset|build|test|run|install|uninstall|upgrade|update|exec|compose|ps|images|up|down|init)\b))"#
    )

    private static let sqlStatementRegex = try! NSRegularExpression(
        pattern: #"^(?:SELECT\b.+\bFROM\b|INSERT\s+INTO\b|UPDATE\b.+\bSET\b|DELETE\s+FROM\b|CREATE\s+(?:TABLE|INDEX|VIEW)\b|ALTER\s+TABLE\b)"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    private static let htmlTagRegex = try! NSRegularExpression(
        pattern: #"<(?:/?[A-Za-z][A-Za-z0-9-]*(?:\s+[^<>]*)?/?>|!DOCTYPE\b|\?xml\b)"#
    )

    private static let methodCallRegex = try! NSRegularExpression(
        pattern: #"\b[A-Za-z_]\w*\.[A-Za-z_]\w*\s*\("#
    )

    static func looksLikeCode(_ text: String) -> Bool {
        let sample = String(text.prefix(4_000))
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }

        if trimmed.hasPrefix("#!/") || trimmed.contains("```") {
            return true
        }

        if ((trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")))
            && (trimmed.contains("\":") || trimmed.contains("\" :")) {
            return true
        }

        let trimmedRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if sqlStatementRegex.firstMatch(in: trimmed, range: trimmedRange) != nil {
            return true
        }

        if trimmed.hasPrefix("<"),
           htmlTagRegex.firstMatch(in: trimmed, range: trimmedRange) != nil,
           (trimmed.contains("</") || trimmed.contains("/>") || trimmed.hasPrefix("<!") || trimmed.hasPrefix("<?")) {
            return true
        }

        let rawLines = sample.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let lines = rawLines.prefix(40)
        var score = 0
        var indentedCodeLines = 0
        var semicolonEndingLines = 0
        var braceLines = 0
        var operatorSignals: Set<String> = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else {
                continue
            }
            let lineRange = NSRange(line.startIndex..<line.endIndex, in: line)

            if codeDeclarationRegex.firstMatch(in: line, range: lineRange) != nil {
                score += 3
            } else if shellCommandRegex.firstMatch(in: line, range: lineRange) != nil {
                score += 3
            }

            if line.hasPrefix("//") || line.hasPrefix("/*") || line.hasPrefix("*/") {
                score += 2
            }

            if line == "}" || line == "};" || line == "})" || line == "}," || line.hasSuffix(" {") || line.hasSuffix("{") {
                braceLines += 1
            }

            if line.hasSuffix(";") {
                semicolonEndingLines += 1
            }

            if (rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t"))
                && (line.contains("(") || line.contains("{") || line.contains("}") || line.contains("=") || line.contains(";")) {
                indentedCodeLines += 1
            }

            if methodCallRegex.firstMatch(in: line, range: lineRange) != nil {
                operatorSignals.insert("methodCall")
            }

            for token in ["===", "!==", "=>", "::", "&&", "||", "$("] where line.contains(token) {
                operatorSignals.insert(token)
            }
            if line.contains("-> ") && (line.contains("(") || line.contains("{") || line.contains(":")) {
                operatorSignals.insert("->")
            }

            if score >= 3 {
                return true
            }
        }

        score += min(operatorSignals.count * 2, 4)
        if braceLines >= 2 {
            score += 3
        } else if braceLines == 1 && (indentedCodeLines >= 1 || !operatorSignals.isEmpty) {
            score += 2
        }
        if semicolonEndingLines >= 2 {
            score += 2
        } else if semicolonEndingLines == 1 && !operatorSignals.isEmpty {
            score += 1
        }
        if indentedCodeLines >= 2 {
            score += 2
        }

        return score >= 3
    }
}
