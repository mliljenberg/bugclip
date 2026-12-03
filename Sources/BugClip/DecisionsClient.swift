import Foundation

public struct PipelineResult: Sendable {
    public let frames: [SelectedFrame]
    public let totalTokens: Int
    public let estimatedCostUSD: Double
    public let elapsedSeconds: Double
    public let peakWindow: ClosedRange<Double>?
}

public struct DecisionsClient: Sendable {
    public let config: BugClipConfig
    private let extractor: FrameExtractor

    public init(config: BugClipConfig) {
        self.config = config
        self.extractor = FrameExtractor(
            ffmpegPath: config.ffmpegPath,
            ffprobePath: config.ffprobePath
        )
    }

    public func selectRelevantFrames(
        videoURL: URL,
        runDir: URL,
        userPrompt: String,
        targetCount: Int = 6,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> PipelineResult {
        let started = Date()
        let cleanedPrompt = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePrompt = cleanedPrompt.isEmpty
            ? "any visible UI bug, error message, broken layout, animation glitch, flicker, or unexpected scroll jump"
            : cleanedPrompt

        let videoDuration = try extractor.duration(of: videoURL)
        var totalTokens = 0
        var peakWindow: ClosedRange<Double>?

        let pass2Frames: [ExtractedFrame]
        let pass2Scores: [Int: Double]

        if videoDuration <= 4.5 {
            // Short clip: skip Pass 1 and directly score at 6 fps high detail.
            onProgress("Extracting frames at 6 fps...")
            let frames = try extractor.extractFrames(
                from: videoURL,
                into: runDir.appendingPathComponent("pass2", isDirectory: true),
                fps: 6.0,
                width: 1280,
                jpegQuality: 2,
                maxFrames: 30
            )
            onProgress("Analyzing \(frames.count) frames...")
            let (scores, tokens) = try await scoreTimeline(
                frames: frames,
                bugPrompt: effectivePrompt,
                detail: "high",
                mode: .score
            )
            totalTokens += tokens
            pass2Frames = frames
            pass2Scores = scores
            peakWindow = 0...videoDuration
        } else {
            // Pass 1: Coarse scan across full recording at 4 fps (dedup if >25s so <=124 frames).
            let coarseFPS: Double = videoDuration > 60 ? 2.0 : 4.0
            let useDedup = videoDuration > 25.0
            onProgress("Extracting overview frames...")
            let p1Frames = try extractor.extractFrames(
                from: videoURL,
                into: runDir.appendingPathComponent("pass1", isDirectory: true),
                fps: coarseFPS,
                width: 864,
                jpegQuality: 5,
                deduplicateStatic: useDedup,
                maxFrames: 120
            )

            onProgress("Scanning \(p1Frames.count) frames...")
            let (p1Probs, p1Tokens) = try await scoreTimeline(
                frames: p1Frames,
                bugPrompt: effectivePrompt,
                detail: "low",
                mode: .strictPredicate
            )
            totalTokens += p1Tokens

            // Locate the peak window from Pass 1 probabilities.
            let rankedP1 = p1Frames
                .map { (frame: $0, score: p1Probs[$0.index] ?? 0.0) }
                .sorted { $0.score > $1.score }

            let best = rankedP1[0]
            let thresh = max(0.25, best.score * 0.5)
            let peakTimes = rankedP1
                .filter { $0.score >= thresh && abs($0.frame.timestamp - best.frame.timestamp) <= 2.5 }
                .map { $0.frame.timestamp }

            let clusterMin = peakTimes.min() ?? best.frame.timestamp
            let clusterMax = peakTimes.max() ?? best.frame.timestamp

            var winStart = max(0.0, clusterMin - 1.0)
            var winEnd = min(videoDuration, clusterMax + 1.0)
            if winEnd - winStart > 4.2 {
                winStart = max(0.0, best.frame.timestamp - 2.1)
                winEnd = min(videoDuration, best.frame.timestamp + 2.1)
            }
            let winDur = max(1.5, winEnd - winStart)
            peakWindow = winStart...winEnd

            onProgress(String(format: "Zooming in on %.1fs–%.1fs...", winStart, winEnd))
            let fineFrames = try extractor.extractFrames(
                from: videoURL,
                into: runDir.appendingPathComponent("pass2", isDirectory: true),
                fps: 6.0,
                width: 1280,
                startSeconds: winStart,
                durationSeconds: winDur,
                jpegQuality: 2,
                maxFrames: 30
            )

            onProgress("Picking best frames from \(fineFrames.count) candidates...")
            let (fineScores, fineTokens) = try await scoreTimeline(
                frames: fineFrames,
                bugPrompt: effectivePrompt,
                detail: "high",
                mode: .score
            )
            totalTokens += fineTokens
            pass2Frames = fineFrames
            pass2Scores = fineScores
        }

        // Select diverse top frames + 1 before + 1 after context frame.
        let chosen = pickFinalFrames(
            candidates: pass2Frames,
            scores: pass2Scores,
            targetCount: targetCount
        )

        // Copy chosen frames into <runDir>/selected/ with clean timestamped filenames
        // so pasting them into T3 preserves chronological order and timestamps.
        let selectedDir = runDir.appendingPathComponent("selected", isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: selectedDir.path) {
            try? fm.removeItem(at: selectedDir)
        }
        try fm.createDirectory(at: selectedDir, withIntermediateDirectories: true)

        var outputFrames: [SelectedFrame] = []
        for (pos, item) in chosen.enumerated() {
            let name = String(format: "%02d_t%.2fs.jpg", pos + 1, item.frame.timestamp)
            let dest = selectedDir.appendingPathComponent(name)
            try fm.copyItem(at: item.frame.fileURL, to: dest)
            outputFrames.append(
                SelectedFrame(
                    index: pos,
                    timestamp: item.frame.timestamp,
                    score: (item.score * 1000).rounded() / 1000,
                    fileURL: dest
                )
            )
        }

        let elapsed = Date().timeIntervalSince(started)
        let cost = Double(totalTokens) * 0.10 / 1_000_000.0
        return PipelineResult(
            frames: outputFrames,
            totalTokens: totalTokens,
            estimatedCostUSD: cost,
            elapsedSeconds: elapsed,
            peakWindow: peakWindow
        )
    }

    private func pickFinalFrames(
        candidates: [ExtractedFrame],
        scores: [Int: Double],
        targetCount: Int
    ) -> [(frame: ExtractedFrame, score: Double)] {
        guard !candidates.isEmpty else { return [] }
        let k = min(targetCount, candidates.count)
        let ranked = candidates
            .map { (frame: $0, score: scores[$0.index] ?? 0.0) }
            .sorted { $0.score > $1.score }

        let coreSlots = max(1, k - 2)
        var picked: [(frame: ExtractedFrame, score: Double)] = []

        // First pass: pick highest scoring frames with >= 0.25s temporal separation.
        for item in ranked {
            if picked.count >= coreSlots { break }
            if picked.allSatisfy({ abs($0.frame.timestamp - item.frame.timestamp) >= 0.25 }) {
                picked.append(item)
            }
        }
        // Fill remaining core slots if spacing skipped too many.
        for item in ranked {
            if picked.count >= coreSlots { break }
            if !picked.contains(where: { $0.frame.index == item.frame.index }) {
                picked.append(item)
            }
        }

        let pickedIndices = picked.map { $0.frame.index }
        if let minIdx = pickedIndices.min(), minIdx >= 2, picked.count < k {
            let before = candidates[minIdx - 2]
            picked.append((frame: before, score: scores[before.index] ?? 0.0))
        }
        if let maxIdx = pickedIndices.max(), maxIdx + 2 < candidates.count, picked.count < k {
            let after = candidates[maxIdx + 2]
            picked.append((frame: after, score: scores[after.index] ?? 0.0))
        }

        // Fill any remaining slot if before/after was out of bounds.
        for item in ranked {
            if picked.count >= k { break }
            if !picked.contains(where: { $0.frame.index == item.frame.index }) {
                picked.append(item)
            }
        }

        return picked.sorted { $0.frame.timestamp < $1.frame.timestamp }
    }

    private enum QuestionMode {
        case strictPredicate
        case score
    }

    private func scoreTimeline(
        frames: [ExtractedFrame],
        bugPrompt: String,
        detail: String,
        mode: QuestionMode
    ) async throws -> ([Int: Double], Int) {
        var contentParts: [[String: Any]] = [
            [
                "type": "input_text",
                "text": """
                Below are \(frames.count) sequential frames from a screen recording of a macOS app or website, in chronological order.
                The user reported: "\(bugPrompt)"
                Most frames are normal UI usage. Inspect both visual glitches on individual frames AND abnormal jumps, flickers, or transitions between consecutive frames.
                """,
            ]
        ]

        for f in frames {
            contentParts.append([
                "type": "input_text",
                "text": String(format: "Frame %03d (t=%.2fs):", f.index, f.timestamp),
            ])
            contentParts.append([
                "type": "input_image",
                "image_url": "data:image/jpeg;base64,\(f.base64JPEG)",
                "detail": detail,
            ])
        }

        let levels: [[String: String]] = [
            ["label": "irrelevant", "description": "Normal UI state unrelated to the reported bug."],
            ["label": "context", "description": "Immediately before or after the bug (useful transition context)."],
            ["label": "partial", "description": "Shows a subtle sign, start, or end of the bug or abnormal transition."],
            ["label": "bug_clear", "description": "Directly shows the reported error, broken layout, glitch, or anomalous jump."],
        ]

        var questions: [[String: Any]] = []
        questions.reserveCapacity(frames.count)
        for f in frames {
            let name = String(format: "f_%03d", f.index)
            let label = String(format: "Frame %03d (t=%.2fs)", f.index, f.timestamp)
            switch mode {
            case .strictPredicate:
                questions.append([
                    "type": "predicate",
                    "name": name,
                    "instructions": "Does \(label) directly show the reported bug (\"\(bugPrompt)\") or the exact frame where an abnormal jump/flicker/error occurs? Answer yes ONLY for frames showing the bug or anomaly, NOT ordinary normal usage.",
                ])
            case .score:
                questions.append([
                    "type": "score",
                    "name": name,
                    "instructions": "Rate how useful \(label) is for diagnosing the reported bug (\"\(bugPrompt)\"). Consider both visual errors on this frame AND abnormal jumps, flickers, or transitions compared to its immediate neighbors.",
                    "levels": levels,
                ])
            }
        }

        let body: [String: Any] = [
            "model": config.model,
            "input": [
                [
                    "role": "user",
                    "content": contentParts,
                ]
            ],
            "questions": questions,
        ]

        let endpoint = config.baseURL.appendingPathComponent("decisions")
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw BugClipError.api("No HTTP response from \(endpoint.absoluteString)")
        }
        guard (200..<300).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "(empty)"
            throw BugClipError.api("HTTP \(http.statusCode): \(errText.prefix(400))")
        }

        let decoded = try JSONDecoder().decode(DecisionsResponse.self, from: data)
        var map: [Int: Double] = [:]
        for ans in decoded.answers {
            if let numStr = ans.name.split(separator: "_").last, let idx = Int(numStr) {
                if let score = ans.score {
                    map[idx] = score
                } else if let prob = ans.probability {
                    map[idx] = prob
                }
            }
        }
        return (map, decoded.usage?.input_tokens ?? 0)
    }
}

private struct DecisionsResponse: Decodable {
    struct Answer: Decodable {
        let name: String
        let type: String
        let probability: Double?
        let score: Double?
    }
    struct Usage: Decodable {
        let input_tokens: Int?
    }
    let answers: [Answer]
    let usage: Usage?
}
