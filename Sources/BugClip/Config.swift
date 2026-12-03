import Foundation

public struct BugClipConfig: Sendable {
    public let baseURL: URL
    public let apiKey: String
    public let model: String
    public let ffmpegPath: String
    public let ffprobePath: String
    public let runsDirectory: URL

    public static let defaultBaseURL = "https://api.openai.com/v1"
    public static let defaultModel = "gpt-6-luna"

    public static func load() throws -> BugClipConfig {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser

        var fileBaseURL: String?
        var fileAPIKey: String?
        var fileModel: String?

        // Optional user config at ~/.config/bugclip/config.json
        let configFile = home.appendingPathComponent(".config/bugclip/config.json")
        if let data = try? Data(contentsOf: configFile),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            fileBaseURL = json["base_url"] as? String
            fileAPIKey = json["api_key"] as? String
            fileModel = json["model"] as? String
        }

        let baseURLStr = env["BUGCLIP_BASE_URL"]
            ?? fileBaseURL
            ?? env["OPENAI_BASE_URL"]
            ?? defaultBaseURL

        guard let baseURL = URL(string: baseURLStr) else {
            throw BugClipError.config("Invalid API base URL: \(baseURLStr)")
        }

        let apiKey = env["BUGCLIP_API_KEY"]
            ?? fileAPIKey
            ?? env["OPENAI_API_KEY"]
            ?? env["LITE_LLM_API_KEY"]

        guard let resolvedKey = apiKey, !resolvedKey.isEmpty else {
            throw BugClipError.config(
                "No API key found. Create ~/.config/bugclip/config.json with {\"base_url\": \"...\", \"api_key\": \"...\"} or set BUGCLIP_API_KEY / OPENAI_API_KEY."
            )
        }

        let model = env["BUGCLIP_MODEL"] ?? fileModel ?? defaultModel

        guard let ffmpeg = findBinary("ffmpeg") else {
            throw BugClipError.config("ffmpeg not found. Install with: brew install ffmpeg")
        }
        guard let ffprobe = findBinary("ffprobe") else {
            throw BugClipError.config("ffprobe not found. Install with: brew install ffmpeg")
        }

        let runsDir = home
            .appendingPathComponent("Library/Caches/BugClip/runs", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)

        return BugClipConfig(
            baseURL: baseURL,
            apiKey: resolvedKey,
            model: model,
            ffmpegPath: ffmpeg,
            ffprobePath: ffprobe,
            runsDirectory: runsDir
        )
    }

    public static func makeRunDirectory(under base: URL) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let shortID = UUID().uuidString.prefix(4).lowercased()
        let dir = base.appendingPathComponent("\(stamp)-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pruneOldRuns(under: base, maxAgeDays: 7)
        return dir
    }

    private static func pruneOldRuns(under base: URL, maxAgeDays: Int) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-Double(maxAgeDays) * 86400)
        for item in items {
            if let vals = try? item.resourceValues(forKeys: [.contentModificationDateKey]),
               let mod = vals.contentModificationDate,
               mod < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }

    private static func findBinary(_ name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)",
        ]
        let fm = FileManager.default
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let full = "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: full) {
                    return full
                }
            }
        }
        return nil
    }
}

public enum BugClipError: LocalizedError, Sendable {
    case config(String)
    case permissionDenied
    case recording(String)
    case ffmpeg(String)
    case api(String)

    public var errorDescription: String? {
        switch self {
        case .config(let msg): return msg
        case .permissionDenied:
            return "Screen Recording permission is required. Enable BugClip in System Settings -> Privacy & Security -> Screen & System Audio Recording."
        case .recording(let msg): return "Recording error: \(msg)"
        case .ffmpeg(let msg): return "Video processing error: \(msg)"
        case .api(let msg): return "Decisions API error: \(msg)"
        }
    }
}
