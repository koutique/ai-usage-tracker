import AppKit
import Combine
import SwiftUI
import UsageCore

@main
@MainActor
struct Application {
    static func main() {
        if let result = UpdateInstaller.finishUpdateIfRequested() { exit(result) }
        let app = NSApplication.shared
        let delegate = TrackerDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class TrackerDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var store: TrackerStore!
    private var updates: UpdateController!
    private let popover = NSPopover()
    private var subscriptions = Set<AnyCancellable>()
    private var refreshTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = TrackerStore()
        updates = UpdateController(store: store)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.imagePosition = .imageOnly
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: TrackerView(store: store, updates: updates))
        store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.redraw() }
        }.store(in: &subscriptions)
        redraw()
        store.refreshAll()
        updates.start()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.store.refreshAll() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshAfterWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store?.refreshLoginStatus()
    }

    @objc private func refreshAfterWake() { store.refreshAll() }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        store.refreshLoginStatus()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func redraw() {
        guard let button = statusItem.button else { return }
        let items = store.accounts.flatMap { account in
            account.pinnedMetrics.map { metric in
                let expired = metric.resetsAt.map { $0 <= Date() } ?? false
                let imported = account.isImported(metric)
                let stale = imported || store.errors[account.id] != nil || expired
                    || (account.usage.map { Date().timeIntervalSince($0.fetchedAt) > 660 } ?? false)
                return (label: "\(account.menuLabel) \(metric.abbreviation)", value: metric.value,
                        accessible: "\(account.name), \(metric.name), \(metric.usageLabel)\(imported ? " (imported)" : "")",
                        stale: stale)
            }
        }
        guard !items.isEmpty else {
            button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: "AI Usage")
            button.toolTip = "AI Usage"
            button.setAccessibilityLabel("AI Usage")
            return
        }
        let top = NSFont.systemFont(ofSize: 8, weight: .semibold)
        let bottom = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        var columns: [(NSAttributedString, NSAttributedString, CGFloat)] = []
        var width: CGFloat = 0
        for item in items {
            let label = NSAttributedString(string: item.label, attributes: [.font: top, .foregroundColor: NSColor.black.withAlphaComponent(0.68)])
            let value = NSAttributedString(string: item.stale ? "\(item.value)*" : item.value,
                                           attributes: [.font: bottom, .foregroundColor: NSColor.black.withAlphaComponent(item.stale ? 0.6 : 1)])
            let cell = ceil(max(label.size().width, value.size().width)) + 11
            if width + cell > 470 { break }
            columns.append((label, value, cell))
            width += cell
        }
        if columns.count < items.count {
            let text = NSAttributedString(string: "+\(items.count - columns.count)", attributes: [.font: bottom, .foregroundColor: NSColor.black])
            let cell = ceil(text.size().width) + 10
            columns.append((NSAttributedString(), text, cell))
            width += cell
        }
        let image = NSImage(size: NSSize(width: width, height: 19.5), flipped: false) { _ in
            var x: CGFloat = 0
            for (label, value, cell) in columns {
                label.draw(at: NSPoint(x: x + (cell - label.size().width) / 2, y: 10))
                value.draw(at: NSPoint(x: x + (cell - value.size().width) / 2, y: 0))
                x += cell
            }
            return true
        }
        image.isTemplate = true
        button.image = image
        let description = items.map { $0.accessible + ($0.stale ? " (last known)" : "") }.joined(separator: "\n")
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }
}
