import AppKit
import SwiftUI

struct PopoverView: View {
    @Bindable var state: AppState
    @FocusState private var promptFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state.phase {
            case .idle:
                idleView
            case .recording:
                recordingView
            case .prompt:
                promptView
            case .analyzing(let status):
                analyzingView(status: status)
            case .done:
                doneView
            case .error(let message, let needsPermission):
                errorView(message: message, needsPermission: needsPermission)
            }
        }
        .padding(14)
        .frame(width: 400)
    }

    private var idleView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("BugClip", systemImage: "record.circle")
                    .font(.headline)
                Spacer()
                Button("Record") {
                    state.startRecording()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            Text("Click the menu bar icon anytime to start or stop recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !state.selectedFrames.isEmpty {
                Divider()
                HStack {
                    Text("Last clip: \(state.selectedFrames.count) frames")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy again") {
                        state.copyFramesAndReset()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var recordingView: some View {
        HStack {
            Circle()
                .fill(.red)
                .frame(width: 10, height: 10)
            Text("Recording \(formatTime(state.elapsedSeconds))")
                .font(.headline.monospacedDigit())
            Spacer()
            Button("Stop") {
                state.stopRecordingAndPrompt()
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
    }

    private var promptView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("What went wrong?")
                    .font(.headline)
                Spacer()
                if let dur = state.lastDurationSeconds {
                    Text(String(format: "%.1fs clip", dur))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            TextField("e.g. error when scrolling (or press Enter to auto-detect)", text: $state.promptText)
                .textFieldStyle(.roundedBorder)
                .focused($promptFocused)
                .onSubmit {
                    state.submitPrompt()
                }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        promptFocused = true
                    }
                }

            HStack {
                Button("Cancel") {
                    state.cancelAndReset()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)

                Spacer()

                Button("Find Frames") {
                    state.submitPrompt()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private func analyzingView(status: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Finding relevant frames...")
                    .font(.headline)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") {
                state.cancelAndReset()
            }
            .controlSize(.small)
        }
    }

    private var doneView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Done — \(state.selectedFrames.count) frames")
                    .font(.headline)
                Spacer()
                if let sec = state.lastAnalysisSeconds {
                    Text(String(format: "%.1fs", sec))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let notice = state.copiedNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 8) {
                    ForEach(state.selectedFrames) { frame in
                        FrameThumbnailView(frame: frame) {
                            state.removeFrame(frame)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 104)

            HStack(spacing: 8) {
                Button {
                    state.copyFramesAndReset()
                } label: {
                    Label("Copy \(state.selectedFrames.count) Images", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

                Button("Strip") {
                    state.copyContactStripAndReset()
                }
                .help("Copy all frames stitched into a single image")
            }

            HStack {
                Button("Re-prompt") {
                    state.repromptSameVideo()
                }
                .buttonStyle(.link)
                .font(.caption)

                Button("Finder") {
                    state.revealSelectedInFinder()
                }
                .buttonStyle(.link)
                .font(.caption)

                Spacer()

                Button("New Recording") {
                    state.startRecording()
                }
                .buttonStyle(.link)
                .font(.caption)

                Button("Dismiss") {
                    state.cancelAndReset()
                }
                .buttonStyle(.link)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func errorView(message: String, needsPermission: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Something went wrong", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                if needsPermission {
                    Button("Open Screen Recording Settings") {
                        state.openScreenRecordingSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Spacer()
                if state.lastVideoURL != nil && !needsPermission {
                    Button("Retry") {
                        state.repromptSameVideo()
                    }
                    .controlSize(.small)
                }
                Button("Dismiss") {
                    state.cancelAndReset()
                }
                .controlSize(.small)
            }
        }
    }

    private func formatTime(_ total: Int) -> String {
        String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct FrameThumbnailView: View {
    let frame: SelectedFrame
    let onRemove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 3) {
                if let img = NSImage(contentsOf: frame.fileURL) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 132, height: 76)
                        .clipped()
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                        .onTapGesture {
                            NSWorkspace.shared.open(frame.fileURL)
                        }
                }
                Text(frame.timestampLabel)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white, .black.opacity(0.7))
            }
            .buttonStyle(.plain)
            .offset(x: -3, y: 3)
            .help("Remove frame")
        }
    }
}
