import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let startupStartTime: CFAbsoluteTime
    private let benchmarkLogPath: String?
    private let exitAfterFirstRender: Bool

    private var statusItem: NSStatusItem!
    private let clusterView = StatusBarClusterView(frame: NSRect(x: 0, y: 0, width: 140, height: 22))
    private let popover = NSPopover()
    private var controller: QuotaController!
    private var popoverVC: PopoverViewController!

    init(startupStartTime: CFAbsoluteTime, benchmarkLogPath: String?, exitAfterFirstRender: Bool) {
        self.startupStartTime = startupStartTime
        self.benchmarkLogPath = benchmarkLogPath
        self.exitAfterFirstRender = exitAfterFirstRender
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let didLaunchMs = (CFAbsoluteTimeGetCurrent() - startupStartTime) * 1000.0
        controller = QuotaController(onFirstLiveRender: { [weak self] in
            guard let self = self else { return }
            let liveMs = (CFAbsoluteTimeGetCurrent() - self.startupStartTime) * 1000.0
            if let path = self.benchmarkLogPath {
                let line = String(format: "ready_ms=%.1f first_live_ms=%.1f\n", didLaunchMs, liveMs)
                try? line.data(using: .utf8)?.write(to: URL(fileURLWithPath: path), options: .atomic)
            }
            if self.exitAfterFirstRender {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    NSApp.terminate(nil)
                }
            }
        })

        popoverVC = PopoverViewController(controller: controller)
        popover.contentViewController = popoverVC
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = ""
            button.image = nil
            button.addSubview(clusterView)
            clusterView.frame = button.bounds
            clusterView.autoresizingMask = [.width, .height]
        }

        clusterView.onProviderClick = { [weak self] provider, anchor in
            self?.togglePopover(provider: provider, settings: false, anchor: anchor)
        }
        clusterView.onContextMenu = { [weak self] event, anchor in
            self?.presentContextMenu(event: event, anchor: anchor)
        }

        controller.onUpdate = { [weak self] in
            self?.refreshUI()
        }

        refreshUI()
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()
    }

    func popoverDidClose(_ notification: Notification) {
        controller?.setPopoverVisible(false)
    }

    private func refreshUI() {
        let width = clusterView.update(controller: controller)
        statusItem?.length = width
        if popover.isShown {
            popoverVC.rebuild()
        }
    }

    private func togglePopover(provider: ProviderId, settings: Bool, anchor: NSView) {
        if popover.isShown && !settings {
            popover.performClose(nil)
            return
        }
        popoverVC.show(provider: provider, settings: settings)
        let targetRect = anchor.bounds
        controller.setPopoverVisible(true)
        popover.show(relativeTo: targetRect, of: anchor, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func presentContextMenu(event: NSEvent, anchor: NSView) {
        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(handleRefreshNow), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit BleedBar", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        NSMenu.popUpContextMenu(menu, with: event, for: anchor)
    }

    @objc private func handleRefreshNow() {
        controller.refreshAll(force: true)
    }

    @objc private func handleOpenSettings() {
        guard let anchor = statusItem.button else { return }
        let targetProvider = controller.enabledProviders().first?.provider ?? .codex
        togglePopover(provider: targetProvider, settings: true, anchor: anchor)
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
