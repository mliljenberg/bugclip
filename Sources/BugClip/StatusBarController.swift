import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let state: AppState
    private var spinnerTimer: Timer?
    private var spinnerFrame = 0
    private let spinnerChars = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    init(state: AppState) {
        self.state = state

        // Place BugClip near the right side of the menu bar (next to Wi-Fi / Battery)
        // so macOS doesn't push it behind the MacBook notch when the menu bar is full.
        let posKey = "NSStatusItem Preferred Position BugClip"
        if UserDefaults.standard.object(forKey: posKey) == nil {
            UserDefaults.standard.set(60, forKey: posKey)
        }
        UserDefaults.standard.set(true, forKey: "NSStatusItem Visible BugClip")

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem.autosaveName = "BugClip"
        self.statusItem.isVisible = true
        self.popover = NSPopover()

        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: PopoverView(state: state))

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusButtonClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }

        state.onPhaseChange = { [weak self] in
            self?.updateStatusItem()
        }
        state.onShowPopover = { [weak self] in
            self?.showPopover()
        }
        state.onClosePopover = { [weak self] in
            self?.closePopover()
        }

        updateStatusItem()
    }

    @objc private func statusButtonClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            state.handleStatusBarClick()
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.option) {
            showContextMenu()
        } else {
            state.handleStatusBarClick()
        }
    }

    func updateStatusItem() {
        guard let button = statusItem.button else { return }

        stopSpinner()

        switch state.phase {
        case .idle:
            button.title = ""
            button.image = symbol("record.circle", tint: nil)
            button.toolTip = "BugClip — Click to record, right-click for options"

        case .recording:
            let mins = state.elapsedSeconds / 60
            let secs = state.elapsedSeconds % 60
            button.image = symbol("record.circle.fill", tint: .systemRed)
            button.attributedTitle = NSAttributedString(
                string: String(format: " %d:%02d", mins, secs),
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.systemRed,
                ]
            )
            button.toolTip = "Recording — Click to stop"

        case .prompt:
            button.image = symbol("text.bubble.fill", tint: .controlAccentColor)
            button.title = " Describe..."
            button.toolTip = "Describe the bug to find frames"

        case .analyzing:
            button.image = nil
            startSpinner()
            button.toolTip = "Analyzing recording..."

        case .done:
            button.image = symbol("checkmark.circle.fill", tint: .systemGreen)
            button.attributedTitle = NSAttributedString(
                string: " Done",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.systemGreen,
                ]
            )
            button.toolTip = "Done — Click to view or copy frames"

        case .error:
            button.image = symbol("exclamationmark.triangle.fill", tint: .systemOrange)
            button.title = " Error"
            button.toolTip = "BugClip error — Click for details"
        }
    }

    private func startSpinner() {
        spinnerFrame = 0
        updateSpinnerTitle()
        spinnerTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateSpinnerTitle()
            }
        }
    }

    private func updateSpinnerTitle() {
        guard let button = statusItem.button else { return }
        let ch = spinnerChars[spinnerFrame % spinnerChars.count]
        spinnerFrame += 1
        button.attributedTitle = NSAttributedString(
            string: "\(ch) Loading...",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]
        )
    }

    private func stopSpinner() {
        spinnerTimer?.invalidate()
        spinnerTimer = nil
    }

    private func symbol(_ name: String, tint: NSColor?) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: "BugClip")?
            .withSymbolConfiguration(cfg) else { return nil }
        if let tint {
            let tinted = img.copy() as! NSImage
            tinted.isTemplate = false
            return tinted.withSymbolConfiguration(
                NSImage.SymbolConfiguration(paletteColors: [tint])
            ) ?? tinted
        }
        img.isTemplate = true
        return img
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        // Keep popover open while typing prompt or loading so accidental stray clicks don't dismiss prompt.
        switch state.phase {
        case .prompt:
            popover.behavior = .applicationDefined
        default:
            popover.behavior = .transient
        }
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()

        if case .recording = state.phase {
            let stopItem = NSMenuItem(title: "Stop Recording", action: #selector(menuStop), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)
        } else {
            let recItem = NSMenuItem(title: "Record Active Display", action: #selector(menuRecordActive), keyEquivalent: "")
            recItem.target = self
            menu.addItem(recItem)

            let areaItem = NSMenuItem(title: "Record Selected Area...", action: #selector(menuRecordArea), keyEquivalent: "")
            areaItem.target = self
            menu.addItem(areaItem)

            // List individual monitors if more than one is attached.
            let screens = NSScreen.screens
            if screens.count > 1 {
                menu.addItem(.separator())
                for (i, screen) in screens.enumerated() {
                    if let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                        let title = "Record \(screen.localizedName) (\(i + 1))"
                        let item = NSMenuItem(title: title, action: #selector(menuRecordDisplay(_:)), keyEquivalent: "")
                        item.target = self
                        item.tag = Int(displayID)
                        menu.addItem(item)
                    }
                }
            }
        }

        if !state.selectedFrames.isEmpty {
            menu.addItem(.separator())
            let copyItem = NSMenuItem(
                title: "Copy Last \(state.selectedFrames.count) Frames",
                action: #selector(menuCopyLast),
                keyEquivalent: ""
            )
            copyItem.target = self
            menu.addItem(copyItem)

            let showItem = NSMenuItem(title: "Show Last Result", action: #selector(menuShowPopover), keyEquivalent: "")
            showItem.target = self
            menu.addItem(showItem)
        }

        menu.addItem(.separator())

        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(menuToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)

        let quitItem = NSMenuItem(title: "Quit BugClip", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRecordActive() {
        state.startRecording(displayID: nil, interactiveRegion: false)
    }

    @objc private func menuRecordArea() {
        state.startRecording(displayID: nil, interactiveRegion: true)
    }

    @objc private func menuRecordDisplay(_ sender: NSMenuItem) {
        let displayID = CGDirectDisplayID(sender.tag)
        state.startRecording(displayID: displayID, interactiveRegion: false)
    }

    @objc private func menuStop() {
        state.stopRecordingAndPrompt()
    }

    @objc private func menuCopyLast() {
        state.copyFramesAndReset()
    }

    @objc private func menuShowPopover() {
        showPopover()
    }

    @objc private func menuToggleLaunchAtLogin() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled {
                try svc.unregister()
            } else {
                try svc.register()
            }
        } catch {
            // Silently ignore if running outside /Applications bundle during dev.
        }
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
