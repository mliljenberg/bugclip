import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var state: AppState?
    private var statusBar: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let appState = AppState()
        self.state = appState
        self.statusBar = StatusBarController(state: appState)
    }
}

@main
struct BugClipMain {
    @MainActor private static var strongDelegate: AppDelegate?

    @MainActor
    static func main() {
        let args = CommandLine.arguments
        if args.count >= 3 && args[1] == "--analyze" {
            let videoURL = URL(fileURLWithPath: args[2])
            let prompt = args.count >= 4 ? args[3...].joined(separator: " ") : ""
            runCLIAnalyze(videoURL: videoURL, prompt: prompt)
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.strongDelegate = delegate
        app.delegate = delegate
        app.run()
    }

    private static func runCLIAnalyze(videoURL: URL, prompt: String) {
        final class ExitCode: @unchecked Sendable { var code: Int32 = 0 }
        let exitBox = ExitCode()

        Task {
            do {
                let config = try BugClipConfig.load()
                let runDir = try BugClipConfig.makeRunDirectory(under: config.runsDirectory)
                let client = DecisionsClient(config: config)
                let result = try await client.selectRelevantFrames(
                    videoURL: videoURL,
                    runDir: runDir,
                    userPrompt: prompt,
                    targetCount: 6
                ) { status in
                    fputs("[\(status)]\n", stderr)
                }

                let copied = await MainActor.run {
                    ClipboardHelper.copyFrameFiles(result.frames)
                }
                let pbCount = await MainActor.run {
                    (NSPasteboard.general.readObjects(
                        forClasses: [NSURL.self],
                        options: [.urlReadingFileURLsOnly: true]
                    ) as? [URL])?.count ?? 0
                }

                print(String(
                    format: "Selected %d frames in %.2fs (%d tokens, $%.5f) | copied=%@ (clipboard=%d URLs)",
                    result.frames.count,
                    result.elapsedSeconds,
                    result.totalTokens,
                    result.estimatedCostUSD,
                    copied ? "yes" : "no",
                    pbCount
                ))
                for f in result.frames {
                    print(String(format: "  #%d  t=%.2fs  score=%.3f  %@", f.index + 1, f.timestamp, f.score, f.fileURL.path))
                }
            } catch {
                fputs("ERROR: \(error.localizedDescription)\n", stderr)
                exitBox.code = 1
            }
            await MainActor.run {
                CFRunLoopStop(CFRunLoopGetMain())
            }
        }

        CFRunLoopRun()
        exit(exitBox.code)
    }
}
