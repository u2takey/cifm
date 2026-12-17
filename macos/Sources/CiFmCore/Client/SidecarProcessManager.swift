import Foundation

/// Launches and manages the local Go `cifm-sidecar` binary when not already running.
public final class SidecarProcessManager: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?

    public init() {}

    deinit {
        stop()
    }

    public func ensureRunning(client: SidecarClient, sidecarURL: String) async -> Bool {
        if await client.health() {
            return true
        }
        guard let binaryURL = locateSidecarBinary() else {
            return false
        }

        let hostPort = extractHostPort(from: sidecarURL) ?? "127.0.0.1:18321"
        let dataDir = defaultDataDirectory()

        let started = startProcess(binaryURL: binaryURL, addr: hostPort, dataDir: dataDir)
        guard started else { return false }

        // Poll /health for up to 5 seconds
        for _ in 0..<25 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if await client.health() {
                return true
            }
        }
        return false
    }

    public func stop() {
        lock.lock()
        let proc = process
        process = nil
        lock.unlock()

        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func startProcess(binaryURL: URL, addr: String, dataDir: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if let existing = process, existing.isRunning {
            return true
        }

        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = binaryURL
        proc.arguments = ["-addr", addr, "-data", dataDir.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            self.process = proc
            return true
        } catch {
            return false
        }
    }

    private func locateSidecarBinary() -> URL? {
        let fm = FileManager.default
        // 1. Inside .app/Contents/Resources/cifm-sidecar
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("cifm-sidecar"),
           fm.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        // 2. Relative to current working directory (dev mode: macos/ -> ../sidecar/bin/cifm-sidecar)
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        let candidates = [
            cwd.appendingPathComponent("sidecar/bin/cifm-sidecar"),
            cwd.appendingPathComponent("../sidecar/bin/cifm-sidecar").standardizedFileURL,
            URL(fileURLWithPath: Bundle.main.executablePath ?? "")
                .deletingLastPathComponent()
                .appendingPathComponent("../../../../sidecar/bin/cifm-sidecar")
                .standardizedFileURL
        ]
        for c in candidates where fm.isExecutableFile(atPath: c.path) {
            return c
        }
        return nil
    }

    private func defaultDataDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("CiFm/sidecar-data", isDirectory: true)
    }

    private func extractHostPort(from urlString: String) -> String? {
        guard let url = URL(string: urlString), let host = url.host else { return nil }
        let port = url.port ?? 18321
        return "\(host):\(port)"
    }
}
