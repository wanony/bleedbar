import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let startupStartTime: CFAbsoluteTime
    private let benchmarkLogPath: String?
    private let exitAfterFirstRender: Bool

    private var statusItem: NSStatusItem!
    private let renderer = StatusBarRenderer()
    private let popover = NSPopover()
    private var controller: QuotaController!
    private var popoverVC: PopoverViewController!
    private var appearanceObservation: NSKeyValueObservation?
    private var lastObservedIsDark: Bool?
    private var openPopoverProvider: ProviderId?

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
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.title = ""
            button.target = self
            button.action = #selector(handleStatusBarAction(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("BleedBar")

            lastObservedIsDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] btn, _ in
                guard let self = self else { return }
                let nowDark = btn.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                guard nowDark != self.lastObservedIsDark else { return }
                self.lastObservedIsDark = nowDark
                DispatchQueue.main.async {
                    self.refreshUI(force: false)
                }
            }
        }

        controller.onUpdate = { [weak self] in
            self?.refreshUI(force: false)
        }

        refreshUI(force: true)
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        controller?.stop()
    }

    func popoverDidClose(_ notification: Notification) {
        openPopoverProvider = nil
        controller?.setPopoverVisible(false)
    }

    private func refreshUI(force: Bool) {
        guard let button = statusItem?.button else { return }
        if let output = renderer.renderIfNeeded(controller: controller, appearance: button.effectiveAppearance, force: force) {
            button.image = output.image
            statusItem.length = output.width
            button.setAccessibilityValue(output.accessibilityValue)
            button.toolTip = output.toolTip
        }
        if popover.isShown {
            popoverVC.rebuild()
        }
    }

    @objc private func handleStatusBarAction(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            let fallback = controller.enabledProviders().first?.provider ?? .codex
            togglePopover(provider: fallback, settings: false, anchorButton: sender, anchorRect: sender.bounds)
            return
        }

        if event.type == .rightMouseUp {
            presentContextMenu(event: event, anchor: sender)
            return
        }

        let point = sender.convert(event.locationInWindow, from: nil)
        let hit = renderer.segment(at: point)
        let targetProvider = hit?.provider ?? controller.enabledProviders().first?.provider ?? .codex
        let anchorRect = hit?.rect ?? sender.bounds
        let openSettings = controller.enabledProviders().isEmpty
        togglePopover(provider: targetProvider, settings: openSettings, anchorButton: sender, anchorRect: anchorRect)
    }

    private func togglePopover(provider: ProviderId, settings: Bool, anchorButton: NSStatusBarButton, anchorRect: NSRect) {
        if popover.isShown && !settings && openPopoverProvider == provider {
            popover.performClose(nil)
            return
        }
        openPopoverProvider = provider
        popoverVC.show(provider: provider, settings: settings)
        controller.setPopoverVisible(true)
        popover.show(relativeTo: anchorRect, of: anchorButton, preferredEdge: .minY)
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
        guard let button = statusItem.button else { return }
        let targetProvider = controller.enabledProviders().first?.provider ?? .codex
        togglePopover(provider: targetProvider, settings: true, anchorButton: button, anchorRect: button.bounds)
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
