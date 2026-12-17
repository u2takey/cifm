import Foundation

/// Local disk LRU cache for recently played / liked audio files.
public actor AudioCacheManager {
    private let cacheDir: URL
    private let fm = FileManager.default
    private let session: URLSession
    private var inFlightKeys: Set<String> = []

    public init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.cacheDir = caches.appendingPathComponent("com.u2takey.cifm/audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.cacheDir, withIntermediateDirectories: true)
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: cfg)
    }

    public func cachedFileURL(for key: String) -> URL? {
        let safe = sanitize(key)
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return nil
        }
        for file in files where file.deletingPathExtension().lastPathComponent == safe {
            // Touch mtime for LRU
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return file
        }
        return nil
    }

    public func cacheInBackground(remoteURL: URL, key: String, format: String?, maxMB: Int) async {
        guard maxMB > 0 else { return }
        let safeKey = sanitize(key)
        guard !inFlightKeys.contains(safeKey) else { return }
        if cachedFileURL(for: key) != nil { return }

        inFlightKeys.insert(safeKey)
        defer { inFlightKeys.remove(safeKey) }

        let cleanedExt = (format ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]", with: "", options: .regularExpression)
        let ext = cleanedExt.isEmpty ? "m4a" : cleanedExt
        let target = cacheDir.appendingPathComponent("\(safeKey).\(ext)")
        do {
            let (tmpURL, resp) = try await session.download(from: remoteURL)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                try? fm.removeItem(at: tmpURL)
                return
            }
            if fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
            }
            try fm.moveItem(at: tmpURL, to: target)
            evictIfNeeded(maxBytes: Int64(maxMB) * 1024 * 1024)
        } catch {
            // Non-fatal; playback continues via streaming
        }
    }

    public func usageBytes() -> Int64 {
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for f in files {
            if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(sz)
            }
        }
        return total
    }

    public func fileCount() -> Int {
        (try? fm.contentsOfDirectory(atPath: cacheDir.path).count) ?? 0
    }

    public func clearAll() {
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil) else { return }
        for f in files {
            try? fm.removeItem(at: f)
        }
    }

    private func evictIfNeeded(maxBytes: Int64) {
        guard let files = try? fm.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return }

        var entries: [(URL, Int64, Date)] = []
        var total: Int64 = 0
        for f in files {
            let vals = try? f.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sz = Int64(vals?.fileSize ?? 0)
            let dt = vals?.contentModificationDate ?? .distantPast
            entries.append((f, sz, dt))
            total += sz
        }
        guard total > maxBytes else { return }
        entries.sort { $0.2 < $1.2 } // oldest first
        for (url, sz, _) in entries {
            try? fm.removeItem(at: url)
            total -= sz
            if total <= maxBytes { break }
        }
    }

    private func sanitize(_ key: String) -> String {
        key.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
    }
}
