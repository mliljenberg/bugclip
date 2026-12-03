import AppKit
import CoreGraphics
import Foundation

public struct SelectedFrame: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let index: Int
    public let timestamp: Double
    public let score: Double
    public let fileURL: URL

    public init(id: UUID = UUID(), index: Int, timestamp: Double, score: Double, fileURL: URL) {
        self.id = id
        self.index = index
        self.timestamp = timestamp
        self.score = score
        self.fileURL = fileURL
    }

    public var timestampLabel: String {
        String(format: "t=%.2fs", timestamp)
    }
}

public enum ClipboardHelper {
    /// Copies the selected image files to NSPasteboard as file URLs (same format as Finder Cmd+C).
    /// Electron / T3 Code receives all of them in `clipboardData.files` on Cmd+V.
    @MainActor
    @discardableResult
    public static func copyFrameFiles(_ frames: [SelectedFrame]) -> Bool {
        let urls = frames.map { $0.fileURL as NSURL }
        guard !urls.isEmpty else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        return pb.writeObjects(urls)
    }

    /// Renders a single labeled contact sheet PNG of the selected frames and puts it on the clipboard
    /// as a raw image (for apps that only accept a single bitmap image on paste).
    @MainActor
    @discardableResult
    public static func copyAsContactStrip(_ frames: [SelectedFrame]) -> Bool {
        guard !frames.isEmpty else { return false }
        let images: [(SelectedFrame, NSImage)] = frames.compactMap { frame in
            guard let img = NSImage(contentsOf: frame.fileURL) else { return nil }
            return (frame, img)
        }
        guard !images.isEmpty else { return false }

        let cols = min(3, images.count)
        let rows = Int(ceil(Double(images.count) / Double(cols)))
        let tileW: CGFloat = 640
        let aspect = images[0].1.size.height / max(1, images[0].1.size.width)
        let tileH: CGFloat = round(tileW * aspect)
        let pad: CGFloat = 12
        let headerH: CGFloat = 28

        let totalW = CGFloat(cols) * tileW + CGFloat(cols + 1) * pad
        let totalH = CGFloat(rows) * (tileH + headerH) + CGFloat(rows + 1) * pad

        let outSize = NSSize(width: totalW, height: totalH)
        let strip = NSImage(size: outSize)
        strip.lockFocus()

        NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).setFill()
        NSRect(origin: .zero, size: outSize).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]

        for (i, (frame, img)) in images.enumerated() {
            let col = i % cols
            let row = i / cols
            let x = pad + CGFloat(col) * (tileW + pad)
            // Flip y so row 0 is at the top
            let topY = totalH - pad - CGFloat(row) * (tileH + headerH + pad)
            let imgRect = NSRect(x: x, y: topY - headerH - tileH, width: tileW, height: tileH)
            let labelRect = NSRect(x: x + 6, y: topY - headerH + 4, width: tileW - 12, height: headerH - 4)

            img.draw(in: imgRect, from: .zero, operation: .copy, fraction: 1.0)
            let label = String(format: "#%d  t=%.2fs", i + 1, frame.timestamp)
            (label as NSString).draw(in: labelRect, withAttributes: attrs)
        }

        strip.unlockFocus()

        guard let tiff = strip.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return false
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        return true
    }
}
