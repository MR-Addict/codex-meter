import SwiftUI
import AppKit
import MeterCore
import Combine

/// Owns the macOS menu bar `NSStatusItem`, popover lifecycle, and outside-click / Escape dismissal.
@MainActor final class StatusController: NSObject, NSPopoverDelegate {
    private let model = MeterModel()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var subscription: AnyCancellable?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var iconCache: [String: NSImage] = [:]
    private var slotDividerOffset: CGFloat = 0

    override init() {
        super.init()
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self
        let content = NSHostingController(rootView: MeterView(model: model))
        content.sizingOptions = [.preferredContentSize]
        popover.contentViewController = content
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            button.target = self
            button.action = #selector(togglePopover)
            button.setAccessibilityLabel("AI Meter usage")
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.dismissIfAllowed() }
        })
        installEventMonitors()
        update()
        subscription = model.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
    }

    // MARK: - Menu bar

    private func update() {
        guard let button = item.button else { return }
        let slotIDs = model.resolvedMenuBarServiceIDs

        switch slotIDs.count {
        case 0:
            button.image = icon(for: nil)
            button.title = " —"
            if let id = model.menuBarConfig.fixedServiceIDs.first, let state = model.state(for: id) {
                button.image = icon(for: id)
                button.setAccessibilityLabel("\(state.descriptor.name) unavailable")
                button.toolTip = "\(state.descriptor.name) unavailable. Check Settings or rescan."
            } else if !model.detectedServices.isEmpty {
                button.setAccessibilityLabel("AI Meter: all services disabled")
                button.toolTip = "AI Meter — All services are disabled.\nClick to enable a service in Settings."
            } else {
                button.setAccessibilityLabel("AI Meter: no supported services detected")
                button.toolTip = "AI Meter — No supported AI tools detected.\nClick to locate a CLI or rescan."
            }
            return

        case 1:
            let serviceID = slotIDs[0]
            guard let state = model.state(for: serviceID) else {
                button.image = icon(for: serviceID)
                button.title = " —"
                button.setAccessibilityLabel("AI Meter usage")
                button.toolTip = "AI Meter — Usage unavailable."
                return
            }
            let descriptor = state.descriptor
            button.image = icon(for: serviceID)
            button.title = " " + state.menuBarValue + (state.isStale ? " ·" : "")
            button.setAccessibilityLabel("\(descriptor.name) usage: \(state.quotaDescription)")
            let switchHint = model.enabledServices.count > 1 ? "\nClick to view details or switch services." : ""
            button.toolTip = slotTooltipLine(for: serviceID, includeSwitchHint: true, switchHint: switchHint)

        default:
            let slots = Array(slotIDs.prefix(2))
            button.image = makeDualSlotTemplateImage(slots: slots)
            button.title = ""
            let labels = slots.map { serviceID -> String in
                guard let state = model.state(for: serviceID) else {
                    return "\(serviceID.rawValue) usage: unavailable"
                }
                return "\(state.descriptor.name) usage: \(state.quotaDescription)"
            }
            button.setAccessibilityLabel(labels.joined(separator: "; "))

            let lines = slots.map {
                slotTooltipLine(for: $0, includeSwitchHint: false, switchHint: "")
            }
            let hint = "\nClick to view details or switch services."
            button.toolTip = lines.joined(separator: "\n") + hint
        }
    }

    private func slotTooltipLine(
        for serviceID: ServiceID,
        includeSwitchHint: Bool,
        switchHint: String
    ) -> String {
        guard let state = model.state(for: serviceID) else {
            return "AI Meter — Usage unavailable."
        }
        let descriptor = state.descriptor
        let planSuffix = state.snapshot?.planName.map { " (\($0))" } ?? ""
        var quota = state.quotaDescription
        if let weekly = state.exhaustedWeekly, weekly.id != state.effectiveHeadline?.itemID,
           let reset = weekly.resetPolicy.compactText() {
            quota += " (Weekly reset: \(reset))"
        }
        if let error = state.error, state.snapshot != nil {
            return "\(descriptor.name)\(planSuffix): \(quota), showing last known usage.\n\(error)\((includeSwitchHint ? switchHint : ""))"
        } else if let reset = state.effectiveHeadline?.detailText(now: Date()) {
            return "\(descriptor.name)\(planSuffix): \(quota)\n\(reset)\(includeSwitchHint ? switchHint : "")"
        } else if let error = state.error {
            return "\(descriptor.name) usage unavailable.\n\(error)\(includeSwitchHint ? switchHint : "")"
        } else if state.snapshot != nil {
            return "\(descriptor.name)\(planSuffix): \(quota)\(includeSwitchHint ? switchHint : "")"
        } else {
            return state.refreshing ? "\(descriptor.name): connecting…" : "\(descriptor.name) usage"
        }
    }

    private func makeDualSlotTemplateImage(slots: [ServiceID]) -> NSImage {
        let iconSize: CGFloat = 16
        let iconInset: CGFloat = 0.5
        let iconTextGap: CGFloat = 4
        let slotGap: CGFloat = 10
        let canvasHeight: CGFloat = 18

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black,
        ]
        let values = slots.map { serviceID -> String in
            guard let state = model.state(for: serviceID) else { return "—" }
            return state.menuBarValue + (state.isStale ? " ·" : "")
        }
        let textSizes = values.map { ($0 as NSString).size(withAttributes: attributes) }
        var canvasWidth: CGFloat = 0
        for index in 0..<slots.count {
            if index > 0 { canvasWidth += slotGap }
            canvasWidth += iconSize + iconTextGap + textSizes[index].width
        }
        canvasWidth = ceil(canvasWidth)
        slotDividerOffset = (textSizes[0].width - textSizes[1].width) / 2

        let image = NSImage(size: NSSize(width: canvasWidth, height: canvasHeight), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            NSColor.black.setStroke()
            NSColor.black.setFill()

            var x: CGFloat = 0
            for (index, serviceID) in slots.enumerated() {
                if index > 0 { x += slotGap }
                let appearance = ServiceAppearance.resolve(serviceID)
                let iconRect = CGRect(
                    x: x + iconInset,
                    y: (canvasHeight - iconSize) / 2 + iconInset,
                    width: iconSize - iconInset * 2,
                    height: iconSize - iconInset * 2
                )
                appearance.drawInContext(ctx, rect: iconRect)
                x += iconSize + iconTextGap

                let size = textSizes[index]
                let textY = (canvasHeight - size.height) / 2
                (values[index] as NSString).draw(
                    at: CGPoint(x: x, y: textY),
                    withAttributes: attributes
                )
                x += size.width
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func togglePopover() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            var slot = 0
            if model.resolvedMenuBarServiceIDs.count == 2,
               let event = NSApp.currentEvent, event.type == .leftMouseUp,
               button.convert(event.locationInWindow, from: nil).x > button.bounds.midX + slotDividerOffset {
                slot = 1
            }
            model.popoverDidShow(slot: slot)
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func stop() {
        removeEventMonitors()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        model.stop()
    }

    // MARK: - Popover dismissal

    private func installEventMonitors() {
        let mouseMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouseMask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closeForOutsideClick() }
        }) {
            monitors.append(global)
        }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event } // Escape
            var handled = false
            MainActor.assumeIsolated {
                guard let self, PanelDismissalPolicy.escape(
                    isShown: self.popover.isShown,
                    isPanelWindow: event.window != nil && event.window === self.popover.contentViewController?.view.window
                ) else { return }
                if self.model.showingSettings {
                    self.model.showingSettings = false
                } else {
                    self.popover.performClose(nil)
                }
                handled = true
            }
            return handled ? nil : event
        }) {
            monitors.append(keys)
        }
    }

    private func closeForOutsideClick() {
        guard popover.isShown else { return }
        // The menu bar can report our own button press to the global monitor.
        if let button = item.button, let window = button.window,
           window.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation) {
            return
        }
        dismissIfAllowed()
    }

    private func dismissIfAllowed() {
        guard PanelDismissalPolicy.outsideClick(
            isShown: popover.isShown,
            isPresentingPanel: model.isPresentingPanel
        ) else { return }
        popover.performClose(nil)
    }

    private func removeEventMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) { model.popoverDidClose() }

    // MARK: - Template Menu Bar Icons

    private func icon(for serviceID: ServiceID?) -> NSImage {
        let key = serviceID?.rawValue ?? "__generic__"
        if let cached = iconCache[key] { return cached }
        let created = ServiceAppearance.resolve(serviceID).makeMenuBarTemplateImage()
        iconCache[key] = created
        return created
    }
}
