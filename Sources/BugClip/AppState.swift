import AppKit
import Foundation
import Observation

public enum AppPhase: Equatable {
    case idle
    case recording(startedAt: Date)
    case prompt
    case analyzing(status: String)
    case done
    case error(message: String, needsPermission: Bool)
}

@MainActor
@Observable
public final class AppState {
    public var phase: AppPhase = .idle
    public var elapsedSeconds: Int = 0
    public var promptText: String = ""
    public var selectedFrames: [SelectedFrame] = []
    public var lastVideoURL: URL?
    public var lastRunDir: URL?
    public var lastDurationSeconds: Double?
    public var lastCostUSD: Double?
    public var lastAnalysisSeconds: Double?
    public var copiedNotice: String?
    public var preferredDisplayID: CGDirectDisplayID?

    private let recorder = ScreenRecorder()
    private var timer: Timer?
    private var analysisTask: Task<Void, Never>?

    public var onPhaseChange: (() -> Void)?
    public var onShowPopover: (() -> Void)?
    public var onClosePopover: (() -> Void)?

    public init() {}

    public func handleStatusBarClick() {
        switch phase {
        case .idle:
            startRecording()
        case .recording:
            stopRecordingAndPrompt()
        case .prompt, .analyzing, .done, .error:
            onShowPopover?()
        }
    }

    public func startRecording(displayID: CGDirectDisplayID? = nil, interactiveRegion: Bool = false) {
        analysisTask?.cancel()
        copiedNotice = nil
        selectedFrames = []

        Task {
            do {
                let config = try BugClipConfig.load()
                let runDir = try BugClipConfig.makeRunDirectory(under: config.runsDirectory)
                let videoURL = runDir.appendingPathComponent("recording.mp4")

                if interactiveRegion {
                    try recorder.startInteractiveRegionRecording(to: videoURL)
                } else {
                    try await recorder.startDisplayRecording(
                        to: videoURL,
                        displayID: displayID ?? preferredDisplayID
                    )
                }

                self.lastRunDir = runDir
                self.lastVideoURL = videoURL
                self.elapsedSeconds = 0
                self.phase = .recording(startedAt: Date())
                self.startTimer()
                self.onClosePopover?()
                self.onPhaseChange?()
            } catch let err as BugClipError {
                if case .permissionDenied = err {
                    self.phase = .error(message: err.localizedDescription, needsPermission: true)
                } else {
                    self.phase = .error(message: err.localizedDescription, needsPermission: false)
                }
                self.onPhaseChange?()
                self.onShowPopover?()
            } catch {
                self.phase = .error(message: error.localizedDescription, needsPermission: false)
                self.onPhaseChange?()
                self.onShowPopover?()
            }
        }
    }

    public func stopRecordingAndPrompt() {
        stopTimer()
        Task {
            do {
                let url = try await recorder.stopRecording()
                self.lastVideoURL = url
                if let config = try? BugClipConfig.load() {
                    let extractor = FrameExtractor(ffmpegPath: config.ffmpegPath, ffprobePath: config.ffprobePath)
                    self.lastDurationSeconds = try? extractor.duration(of: url)
                }
                self.promptText = ""
                self.phase = .prompt
                self.onPhaseChange?()
                self.onShowPopover?()
            } catch {
                self.phase = .error(message: error.localizedDescription, needsPermission: false)
                self.onPhaseChange?()
                self.onShowPopover?()
            }
        }
    }

    public func submitPrompt() {
        guard let videoURL = lastVideoURL, let runDir = lastRunDir else {
            phase = .error(message: "No recording found.", needsPermission: false)
            onPhaseChange?()
            return
        }

        let prompt = promptText
        phase = .analyzing(status: "Extracting frames...")
        copiedNotice = nil
        onPhaseChange?()

        analysisTask?.cancel()
        analysisTask = Task {
            do {
                let config = try BugClipConfig.load()
                let client = DecisionsClient(config: config)
                let result = try await client.selectRelevantFrames(
                    videoURL: videoURL,
                    runDir: runDir,
                    userPrompt: prompt,
                    targetCount: 6
                ) { status in
                    Task { @MainActor in
                        if case .analyzing = self.phase {
                            self.phase = .analyzing(status: status)
                            self.onPhaseChange?()
                        }
                    }
                }

                guard !Task.isCancelled else { return }

                self.selectedFrames = result.frames
                self.lastCostUSD = result.estimatedCostUSD
                self.lastAnalysisSeconds = result.elapsedSeconds
                self.phase = .done

                // Auto-copy immediately so Cmd+V pastes straight into T3 as soon as it says Done.
                if ClipboardHelper.copyFrameFiles(result.frames) {
                    self.copiedNotice = "Copied \(result.frames.count) images — ready to ⌘V in T3"
                }
                NSSound(named: "Glass")?.play()
                self.onPhaseChange?()
                self.onShowPopover?()
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .error(message: error.localizedDescription, needsPermission: false)
                self.onPhaseChange?()
                self.onShowPopover?()
            }
        }
    }

    public func copyFramesAndReset() {
        guard !selectedFrames.isEmpty else { return }
        if ClipboardHelper.copyFrameFiles(selectedFrames) {
            copiedNotice = "Copied \(selectedFrames.count) images!"
            onClosePopover?()
            phase = .idle
            onPhaseChange?()
        }
    }

    public func copyContactStripAndReset() {
        guard !selectedFrames.isEmpty else { return }
        if ClipboardHelper.copyAsContactStrip(selectedFrames) {
            copiedNotice = "Copied strip image!"
            onClosePopover?()
            phase = .idle
            onPhaseChange?()
        }
    }

    public func removeFrame(_ frame: SelectedFrame) {
        selectedFrames.removeAll { $0.id == frame.id }
        if !selectedFrames.isEmpty {
            _ = ClipboardHelper.copyFrameFiles(selectedFrames)
            copiedNotice = "Updated clipboard (\(selectedFrames.count) images)"
        }
    }

    public func repromptSameVideo() {
        guard lastVideoURL != nil else { return }
        phase = .prompt
        onPhaseChange?()
        onShowPopover?()
    }

    public func cancelAndReset() {
        analysisTask?.cancel()
        stopTimer()
        if recorder.isRecording {
            Task { await recorder.cancelRecording() }
        }
        phase = .idle
        copiedNotice = nil
        onPhaseChange?()
        onClosePopover?()
    }

    public func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func revealSelectedInFinder() {
        let urls = selectedFrames.map { $0.fileURL }
        if !urls.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        } else if let dir = lastRunDir {
            NSWorkspace.shared.open(dir)
        }
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .recording(let startedAt) = self.phase {
                    self.elapsedSeconds = max(0, Int(Date().timeIntervalSince(startedAt)))
                    self.onPhaseChange?()
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
