import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

public struct DisplayOption: Identifiable, Sendable, Equatable {
    public let id: CGDirectDisplayID
    public let name: String
    public let width: Int
    public let height: Int
}

@MainActor
public final class ScreenRecorder: NSObject {
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var finishContinuation: CheckedContinuation<URL, Error>?
    private var activeVideoURL: URL?

    // Optional fallback process for interactive region recording (`screencapture -v -i`).
    private var regionProcess: Process?

    public var isRecording: Bool {
        stream != nil || regionProcess != nil
    }

    public static func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func requestPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    public static func availableDisplays() async throws -> [DisplayOption] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return content.displays.enumerated().map { idx, d in
            let screenName = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == d.displayID
            })?.localizedName ?? "Display \(idx + 1)"
            return DisplayOption(id: d.displayID, name: screenName, width: d.width, height: d.height)
        }
    }

    /// Starts native ScreenCaptureKit recording of the specified display (or whichever display the mouse is currently on).
    public func startDisplayRecording(to outputURL: URL, displayID: CGDirectDisplayID? = nil) async throws {
        guard !isRecording else {
            throw BugClipError.recording("Already recording.")
        }

        if !Self.hasPermission() {
            Self.requestPermission()
            throw BugClipError.permissionDenied
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw BugClipError.permissionDenied
        }

        guard !content.displays.isEmpty else {
            throw BugClipError.recording("No displays available to record.")
        }

        let targetDisplay: SCDisplay
        if let requestedID = displayID,
           let match = content.displays.first(where: { $0.displayID == requestedID }) {
            targetDisplay = match
        } else {
            // Pick the display where the cursor currently is (matches whichever menu bar the user clicked!).
            let mouseLoc = NSEvent.mouseLocation
            let activeScreenID = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })?
                .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            targetDisplay = content.displays.first(where: { $0.displayID == activeScreenID })
                ?? content.displays[0]
        }

        let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])

        let streamConfig = SCStreamConfiguration()
        // Cap width around 1920 to keep files lightweight while preserving sharp UI text.
        let maxW = 1920
        if targetDisplay.width > maxW {
            let scale = Double(maxW) / Double(targetDisplay.width)
            streamConfig.width = maxW
            streamConfig.height = Int((Double(targetDisplay.height) * scale).rounded()) & ~1
        } else {
            streamConfig.width = targetDisplay.width & ~1
            streamConfig.height = targetDisplay.height & ~1
        }
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        streamConfig.showsCursor = true
        streamConfig.capturesAudio = false
        streamConfig.queueDepth = 6

        let recConfig = SCRecordingOutputConfiguration()
        recConfig.outputURL = outputURL
        recConfig.outputFileType = .mp4
        recConfig.videoCodecType = .h264

        let recOutput = SCRecordingOutput(configuration: recConfig, delegate: self)
        let scStream = SCStream(filter: filter, configuration: streamConfig, delegate: nil)
        try scStream.addRecordingOutput(recOutput)
        try await scStream.startCapture()

        self.stream = scStream
        self.recordingOutput = recOutput
        self.activeVideoURL = outputURL
    }

    /// Starts macOS's interactive region video capture (`screencapture -v -i -x`).
    public func startInteractiveRegionRecording(to outputURL: URL) throws {
        guard !isRecording else {
            throw BugClipError.recording("Already recording.")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-v", "-i", "-x", "-k", outputURL.path]
        try proc.run()
        self.regionProcess = proc
        self.activeVideoURL = outputURL
    }

    /// Stops the active recording and waits until the MP4 file is fully flushed on disk.
    public func stopRecording() async throws -> URL {
        if let proc = regionProcess {
            let url = activeVideoURL
            regionProcess = nil
            activeVideoURL = nil
            if proc.isRunning {
                kill(proc.processIdentifier, SIGINT)
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        proc.waitUntilExit()
                        cont.resume()
                    }
                }
            }
            guard let url, FileManager.default.fileExists(atPath: url.path) else {
                throw BugClipError.recording("Region recording was cancelled or produced no file.")
            }
            return url
        }

        guard let scStream = stream, activeVideoURL != nil else {
            throw BugClipError.recording("No active recording.")
        }

        let finishedURL: URL = try await withCheckedThrowingContinuation { cont in
            self.finishContinuation = cont
            Task {
                do {
                    try await scStream.stopCapture()
                } catch {
                    await MainActor.run {
                        self.resolveFinish(with: .failure(error))
                    }
                }
            }
        }

        self.stream = nil
        self.recordingOutput = nil
        self.activeVideoURL = nil
        return finishedURL
    }

    public func cancelRecording() async {
        _ = try? await stopRecording()
    }

    private func resolveFinish(with result: Result<URL, Error>) {
        guard let cont = finishContinuation else { return }
        finishContinuation = nil
        cont.resume(with: result)
    }
}

extension ScreenRecorder: SCRecordingOutputDelegate {
    nonisolated public func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            if let url = self.activeVideoURL {
                self.resolveFinish(with: .success(url))
            } else {
                self.resolveFinish(with: .failure(BugClipError.recording("Missing output URL.")))
            }
        }
    }

    nonisolated public func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            self.resolveFinish(with: .failure(error))
        }
    }
}
