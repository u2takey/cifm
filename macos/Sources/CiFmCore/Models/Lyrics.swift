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
    private static let timeRegex = try! NSRegularExpression(pattern: #"\[(\d{1,2}):(\d{2})(?:[\.:](\d{1,3}))?\]"#)

    public static func parse(_ raw: String) -> [LyricLine] {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var entries: [(Double, String)] = []

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let matches = timeRegex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last!.range.location + matches.last!.range.length
            let text = ns.substring(from: lastEnd).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }

            for m in matches {
                let minStr = ns.substring(with: m.range(at: 1))
                let secStr = ns.substring(with: m.range(at: 2))
                var frac = 0.0
                if m.range(at: 3).location != NSNotFound {
                    let fracStr = ns.substring(with: m.range(at: 3))
                    if let val = Double(fracStr) {
                        frac = fracStr.count == 3 ? val / 1000.0 : (fracStr.count == 2 ? val / 100.0 : val / 10.0)
                    }
                }
                let t = (Double(minStr) ?? 0) * 60.0 + (Double(secStr) ?? 0) + frac
                entries.append((t, text))
            }
        }

        entries.sort { $0.0 < $1.0 }
        return entries.enumerated().map { idx, item in
            LyricLine(id: idx, timeSec: item.0, text: item.1)
        }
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
