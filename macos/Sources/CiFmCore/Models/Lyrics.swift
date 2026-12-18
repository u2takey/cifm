import Foundation

public struct LyricLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let timeSec: Double
    public let text: String

    public init(id: Int, timeSec: Double, text: String) {
        self.id = id
        self.timeSec = timeSec
        self.text = text
    }
}

public enum LyricsParser {
    private static let timeRegex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#)
    private static let inlineTagRegex = try! NSRegularExpression(pattern: #"[\[<]\d{1,3}:\d{2}(?:[\.:]\d{1,3})?[\]>]"#)

    public static func parse(_ raw: String) -> [LyricLine] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var entries: [(Double, String)] = []

        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let matches = timeRegex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }

            // Collect leading consecutive timestamps (standard multi-timestamp LRC, e.g. [00:05.00][00:10.00]Chorus)
            var leadingMatches: [NSTextCheckingResult] = []
            var cursor = 0
            for m in matches {
                let gap = ns.substring(with: NSRange(location: cursor, length: max(0, m.range.location - cursor)))
                if gap.trimmingCharacters(in: .whitespaces).isEmpty {
                    leadingMatches.append(m)
                    cursor = m.range.location + m.range.length
                } else {
                    break
                }
            }

            if !leadingMatches.isEmpty && leadingMatches.count == matches.count {
                // Standard LRC line: one or more leading timestamps followed by plain text
                let rawText = ns.substring(from: cursor)
                let cleaned = stripInlineTags(rawText).trimmingCharacters(in: .whitespaces)
                guard !cleaned.isEmpty else { continue }
                for m in leadingMatches {
                    entries.append((parseTimestamp(ns, m), cleaned))
                }
            } else {
                // Verbatim / word-by-word LRC line (e.g. [01:04.12]怎[01:04.40]么[01:06.10]):
                // use the first timestamp as line start and strip all inline/trailing time tags.
                let startSec = parseTimestamp(ns, matches[0])
                let cleaned = stripInlineTags(trimmed).trimmingCharacters(in: .whitespaces)
                guard !cleaned.isEmpty else { continue }
                entries.append((startSec, cleaned))
            }
        }

        entries.sort { $0.0 < $1.0 }
        return entries.enumerated().map { idx, item in
            LyricLine(id: idx, timeSec: item.0, text: item.1)
        }
    }

    private static func parseTimestamp(_ ns: NSString, _ match: NSTextCheckingResult) -> Double {
        let minStr = ns.substring(with: match.range(at: 1))
        let secStr = ns.substring(with: match.range(at: 2))
        var frac = 0.0
        if match.range(at: 3).location != NSNotFound {
            let fracStr = ns.substring(with: match.range(at: 3))
            if let val = Double(fracStr) {
                frac = fracStr.count == 3 ? val / 1000.0 : (fracStr.count == 2 ? val / 100.0 : val / 10.0)
            }
        }
        return (Double(minStr) ?? 0) * 60.0 + (Double(secStr) ?? 0) + frac
    }

    private static func stripInlineTags(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return inlineTagRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    public static func activeIndex(in lines: [LyricLine], at timeSec: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var best: Int? = nil
        for (idx, line) in lines.enumerated() {
            if line.timeSec <= timeSec + 0.15 {
                best = idx
            } else {
                break
            }
        }
        return best
    }
}
