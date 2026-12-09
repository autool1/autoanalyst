import Foundation

/// One-line plain-text previews of markdown (notes, briefs) for lists and cards.
public enum MarkdownPreview {
    public static func plain(_ markdown: String, limit: Int = 140) -> String {
        var lines: [String] = []
        for raw in markdown.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            // Headings, quotes and list markers at the start of a line.
            while let first = line.first, "#>".contains(first) { line.removeFirst() }
            for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) { line.removeFirst(marker.count) }
            if let r = line.range(of: #"^\d+[.)] "#, options: .regularExpression) { line.removeSubrange(r) }
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { lines.append(line) }
        }
        var text = lines.joined(separator: " · ")
        // [text](url) → text; drop emphasis and code markers.
        text = text.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        for token in ["**", "__", "`"] { text = text.replacingOccurrences(of: token, with: "") }
        text = text.replacingOccurrences(of: #"(?<![A-Za-z0-9])[*_]([^*_]+)[*_](?![A-Za-z0-9])"#, with: "$1", options: .regularExpression)
        guard text.count > limit else { return text }
        return String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
