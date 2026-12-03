import AppKit
import SwiftUI

@main
@MainActor
enum GatewayQuoter {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let popover = NSPopover()
    private var window: NSWindow?
    private var edgeTab: NSPanel?
    private var polling: Task<Void, Never>?
    private var tracker: Tracker?

    private var tabOnLeft: Bool { UserDefaults.standard.bool(forKey: "edgeTabOnLeft") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let support = URL.applicationSupportDirectory
            .appending(path: "Gateway Quoter", directoryHint: .isDirectory)
        let tracker = Tracker(storage: support.appending(path: "tracker.json"))
        self.tracker = tracker

        popover.behavior = .transient
        installEdgeTab()
        installAppMenu()
        showTracker()

        polling = Task {
            while !Task.isCancelled {
                await tracker.refresh()
                do {
                    try await Task.sleep(for: .seconds(Catalog.refreshInterval))
                } catch {
                    break
                }
            }
        }
    }

    private func installEdgeTab() {
        let size = NSSize(width: 46, height: 52)
        let tab = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        tab.title = "Model Ticker Edge Tab"
        tab.isOpaque = false
        tab.backgroundColor = .clear
        tab.hasShadow = false
        tab.isFloatingPanel = true
        tab.level = .floating
        tab.hidesOnDeactivate = false
        tab.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        tab.isReleasedWhenClosed = false
        let button = EdgeTabButton(frame: NSRect(origin: .zero, size: size))
        button.target = self
        button.action = #selector(toggleSidebar)
        button.drag = { [weak self] origin in
            guard let self else { return }
            if popover.isShown { popover.close() }
            edgeTab?.setFrameOrigin(origin)
        }
        button.dock = { [weak self] in self?.dockEdgeTab() }
        tab.contentView = button
        edgeTab = tab
    }

    private func showEdgeTab(on preferredScreen: NSScreen? = nil) {
        guard let tab = edgeTab,
              let screen = preferredScreen ?? tab.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame.insetBy(dx: 10, dy: 8)
        let preference = UserDefaults.standard.object(forKey: "edgeTabHeight") as? Double ?? 0.5
        let travel = max(0, area.height - tab.frame.height)
        tab.setFrameOrigin(NSPoint(
            x: tabOnLeft ? area.minX : area.maxX - tab.frame.width,
            y: area.minY + travel * max(0, min(1, preference))
        ))
        tab.orderFrontRegardless()
    }

    private func dockEdgeTab() {
        guard let tab = edgeTab,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? tab.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 10, dy: 8)
        let travel = max(1, area.height - tab.frame.height)
        let preference = (tab.frame.minY - area.minY) / travel
        UserDefaults.standard.set(tab.frame.midX < area.midX, forKey: "edgeTabOnLeft")
        UserDefaults.standard.set(max(0, min(1, preference)), forKey: "edgeTabHeight")
        showEdgeTab(on: screen)
    }

    @objc private func resetEdgeTab() {
        popover.close()
        UserDefaults.standard.removeObject(forKey: "edgeTabOnLeft")
        UserDefaults.standard.removeObject(forKey: "edgeTabHeight")
        showEdgeTab(on: window?.screen ?? NSScreen.main)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        popover.close()
        showEdgeTab()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if edgeTab?.isVisible == false {
            showEdgeTab(on: window?.screen)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        popover.close()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showTracker()
        return false
    }

    @objc private func showTracker() {
        guard let tracker else { return }
        popover.close()
        if window == nil {
            let controller = NSHostingController(rootView: TrackerView(
                tracker: tracker, onRevealTab: { [weak self] in self?.resetEdgeTab() }
            ))
            let window = NSWindow(contentViewController: controller)
            window.title = "Model Ticker"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.setContentSize(NSSize(width: 460, height: 610))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        if window?.isMiniaturized == true {
            window?.deminiaturize(nil)
        }
        window?.makeKeyAndOrderFront(nil)
        showEdgeTab(on: window?.screen)
        NSApp.activate()
    }

    private func installAppMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu(title: "Model Ticker")
        appItem.submenu = appMenu
        let show = NSMenuItem(title: "Show Model Ticker", action: #selector(showTracker), keyEquivalent: "0")
        show.target = self
        appMenu.addItem(show)
        let sidebar = NSMenuItem(title: "Toggle Sidebar", action: #selector(toggleSidebar), keyEquivalent: "0")
        sidebar.keyEquivalentModifierMask = [.command, .shift]
        sidebar.target = self
        appMenu.addItem(sidebar)
        let resetTab = NSMenuItem(title: "Reset Edge Tab Position", action: #selector(resetEdgeTab), keyEquivalent: "")
        resetTab.target = self
        appMenu.addItem(resetTab)
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Model Ticker", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editItem.submenu = editMenu
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }

    @objc private func toggleSidebar() {
        if popover.isShown {
            popover.close()
        } else if let tab = edgeTab, let anchor = tab.contentView, let tracker {
            if !tab.isVisible { showEdgeTab(on: window?.screen) }
            let height = min(610, (tab.screen?.visibleFrame.height ?? 650) - 24)
            if popover.contentViewController == nil || popover.contentSize.height != height {
                popover.contentViewController = NSHostingController(rootView: TrackerView(
                    tracker: tracker, height: height, onCollapse: { [weak self] in self?.popover.close() }
                ))
                popover.contentSize = NSSize(width: 460, height: height)
            }
            NSApp.activate()
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: tabOnLeft ? .maxX : .minX)
            popover.contentViewController?.view.window?.makeKey()
            let needsRefresh = Gateway.allCases.contains {
                guard let last = tracker.saved.snapshots[$0]?.fetchedAt else { return true }
                return Date.now.timeIntervalSince(last) >= Catalog.refreshInterval
            }
            if needsRefresh {
                Task { await tracker.refresh() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        polling?.cancel()
    }
}
