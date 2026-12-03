import Foundation

public struct ExtractedFrame: Sendable {
    public let index: Int
    public let timestamp: Double
    public let fileURL: URL
    public let byteCount: Int
    public let base64JPEG: String
}

public struct FrameExtractor: Sendable {
    public let ffmpegPath: String
    public let ffprobePath: String

    public init(ffmpegPath: String, ffprobePath: String) {
        self.ffmpegPath = ffmpegPath
        self.ffprobePath = ffprobePath
    }

    public func duration(of videoURL: URL) throws -> Double {
        let output = try runProcess(
            executable: ffprobePath,
            arguments: [
                "-v", "error",
                "-show_entries", "format=duration",
                "-of", "default=noprint_wrappers=1:nokey=1",
                videoURL.path,
            ]
        )
        let trimmed = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let seconds = Double(trimmed), seconds > 0 else {
            throw BugClipError.ffmpeg("Could not read video duration from ffprobe output: \(trimmed)")
        }
        return seconds
    }

    /// Extracts JPEG frames uniformly (or from a sub-window) using ffmpeg.
    public func extractFrames(
        from videoURL: URL,
        into outDir: URL,
        fps: Double,
        width: Int,
        startSeconds: Double? = nil,
        durationSeconds: Double? = nil,
        jpegQuality: Int = 4,
        deduplicateStatic: Bool = false,
        maxFrames: Int = 124
    ) throws -> [ExtractedFrame] {
        let fm = FileManager.default
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        if let existing = try? fm.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil) {
            for file in existing where file.pathExtension == "jpg" {
                try? fm.removeItem(at: file)
            }
        }

        var args = ["-y", "-v", "info"]
        let offset = max(0.0, startSeconds ?? 0.0)
        if startSeconds != nil {
            args += ["-ss", String(format: "%.3f", offset)]
        }
        args += ["-i", videoURL.path]
        if let dur = durationSeconds {
            args += ["-t", String(format: "%.3f", dur)]
        }

        var filters = [String(format: "fps=%.3f", fps)]
        if deduplicateStatic {
            filters.append("mpdecimate=hi=768:lo=320:frac=0.33")
        }
        filters.append("scale=\(width):-2")
        if deduplicateStatic {
            filters.append("showinfo")
        }

        args += ["-vf", filters.joined(separator: ",")]
        if deduplicateStatic {
            args += ["-fps_mode", "vfr"]
        }
        args += [
            "-q:v", String(jpegQuality),
            outDir.appendingPathComponent("frame_%04d.jpg").path,
        ]

        let result = try runProcess(executable: ffmpegPath, arguments: args)

        let files = try fm.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("frame_") && $0.pathExtension == "jpg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        guard !files.isEmpty else {
            throw BugClipError.ffmpeg("ffmpeg produced 0 frames. stderr: \(result.stderr.suffix(300))")
        }

        let parsedPTS: [Double] = deduplicateStatic ? parseShowInfoPTS(result.stderr) : []

        // If deduplication or fps still exceeded maxFrames, subsample evenly.
        let strideStep = files.count > maxFrames ? Double(files.count) / Double(maxFrames) : 1.0
        var chosenIndices: [Int] = []
        if files.count > maxFrames {
            for k in 0..<maxFrames {
                chosenIndices.append(min(files.count - 1, Int(Double(k) * strideStep)))
            }
        } else {
            chosenIndices = Array(0..<files.count)
        }

        var frames: [ExtractedFrame] = []
        frames.reserveCapacity(chosenIndices.count)

        for (outIdx, srcIdx) in chosenIndices.enumerated() {
            let fileURL = files[srcIdx]
            let data = try Data(contentsOf: fileURL)
            let timestamp: Double
            if deduplicateStatic, srcIdx < parsedPTS.count {
                timestamp = offset + parsedPTS[srcIdx]
            } else {
                timestamp = offset + Double(srcIdx) / fps
            }
            frames.append(
                ExtractedFrame(
                    index: outIdx,
                    timestamp: (timestamp * 100).rounded() / 100,
                    fileURL: fileURL,
                    byteCount: data.count,
                    base64JPEG: data.base64EncodedString()
                )
            )
        }
        return frames
    }

    private func parseShowInfoPTS(_ stderr: String) -> [Double] {
        var result: [Double] = []
        for line in stderr.components(separatedBy: .newlines) {
            guard let range = line.range(of: "pts_time:") else { continue }
            let after = line[range.upperBound...]
            let token = after.prefix { !$0.isWhitespace }
            if let val = Double(token) {
                result.append(val)
            }
        }
        return result
    }

    private struct ProcessOutput {
        let stdout: String
        let stderr: String
    }

    private func runProcess(executable: String, arguments: [String]) throws -> ProcessOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        // Drain pipes concurrently so ffmpeg verbose stderr never blocks the pipe buffer.
        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        do {
            try proc.run()
        } catch {
            throw BugClipError.ffmpeg("Failed to launch \(executable): \(error.localizedDescription)")
        }

        proc.waitUntilExit()
        group.wait()

        let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
        let stderr = String(data: errBox.data, encoding: .utf8) ?? ""

        if proc.terminationStatus != 0 {
            throw BugClipError.ffmpeg("Exit \(proc.terminationStatus): \(stderr.suffix(500))")
        }
        return ProcessOutput(stdout: stdout, stderr: stderr)
    }
}
