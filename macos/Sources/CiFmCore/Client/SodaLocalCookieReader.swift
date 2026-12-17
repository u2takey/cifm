import Foundation
import SQLite3

public enum SodaLocalCookieError: Error, LocalizedError {
    case cookiesFileNotFound(String)
    case sqliteOpenFailed
    case noQishuiCookiesFound

    public var errorDescription: String? {
        switch self {
        case .cookiesFileNotFound(let path):
            return "未找到本机汽水音乐 Cookies 文件：\(path)"
        case .sqliteOpenFailed:
            return "无法读取本机汽水音乐 Cookies 数据库"
        case .noQishuiCookiesFound:
            return "本机汽水音乐中未找到有效登录态（请先在官方汽水客户端登录）"
        }
    }
}

/// Reads plaintext `.qishui.com` session cookies from the locally installed macOS SodaMusic client.
public enum SodaLocalCookieReader {
    public static var defaultCookiesURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("SodaMusic/Cookies")
    }

    public static func readCookieHeader(from sourceURL: URL = defaultCookiesURL) throws -> (cookieHeader: String, count: Int) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw SodaLocalCookieError.cookiesFileNotFound(sourceURL.path)
        }

        // Copy to a temporary directory so we never lock or interfere with a running SodaMusic process.
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("cifm-soda-cookies-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let tmpDB = tmpDir.appendingPathComponent("Cookies")
        try fm.copyItem(at: sourceURL, to: tmpDB)
        for suffix in ["-wal", "-shm", "-journal"] {
            let side = URL(fileURLWithPath: sourceURL.path + suffix)
            if fm.fileExists(atPath: side.path) {
                try? fm.copyItem(at: side, to: URL(fileURLWithPath: tmpDB.path + suffix))
            }
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tmpDB.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw SodaLocalCookieError.sqliteOpenFailed
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT name, value
        FROM cookies
        WHERE host_key LIKE '%qishui.com%'
          AND value IS NOT NULL
          AND length(value) > 0
        ORDER BY name ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SodaLocalCookieError.sqliteOpenFailed
        }
        defer { sqlite3_finalize(stmt) }

        var pairs: [String] = []
        var hasSession = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let namePtr = sqlite3_column_text(stmt, 0),
                  let valPtr = sqlite3_column_text(stmt, 1) else { continue }
            let name = String(cString: namePtr).trimmingCharacters(in: .whitespacesAndNewlines)
            let val = String(cString: valPtr).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !val.isEmpty else { continue }
            if name == "sessionid" || name == "sid_tt" || name == "sessionid_ss" {
                hasSession = true
            }
            pairs.append("\(name)=\(val)")
        }

        guard !pairs.isEmpty, hasSession else {
            throw SodaLocalCookieError.noQishuiCookiesFound
        }

        return (pairs.joined(separator: "; "), pairs.count)
    }
}
