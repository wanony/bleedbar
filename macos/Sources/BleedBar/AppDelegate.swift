import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let startupStartTime: CFAbsoluteTime
    private let benchmarkLogPath: String?
    private let exitAfterFirstRender: Bool

    private let statusBar = StatusBarCoordinator()
    private let popoverRouter = PopoverToggleRouter()
    private let popover = NSPopover()
    private var controller: QuotaController!
    private var popoverVC: PopoverViewController!
    private var suppressCloseRecord = false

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
        popoverVC.onModeChange = { [weak self] showingSettings in
            guard let self = self else { return }
            let active = self.popoverRouter.openProvider ?? self.controller.enabledProviders().first?.provider ?? .codex
            self.popoverRouter.markOpened(provider: active, settings: showingSettings)
            self.controller.setPopoverMode(visible: self.popover.isShown, showingSettings: showingSettings)
        }
        popover.contentViewController = popoverVC
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        statusBar.onProviderAction = { [weak self] provider, button, isRightClick in
            self?.handleProviderAction(provider: provider, button: button, isRightClick: isRightClick)
        }

        controller.onUpdate = { [weak self] state in
            self?.refreshUI(state: state, force: false)
        }

        refreshUI(state: controller.uiState, force: true)
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusBar.cleanup()
        controller?.stop()
    }

    func popoverDidClose(_ notification: Notification) {
        if !suppressCloseRecord {
            popoverRouter.recordDidClose(at: CFAbsoluteTimeGetCurrent())
            controller?.setPopoverMode(visible: false, showingSettings: false)
        }
    }

    private func refreshUI(state: UIStateSnapshot, force: Bool) {
        statusBar.reconcile(state: state, force: force)
        guard popover.isShown else { return }
        if !popoverRouter.openSettings,
           let openProvider = popoverRouter.openProvider,
           !state.enabledProviders().contains(where: { $0.provider == openProvider }) {
            popover.performClose(nil)
            return
        }
        popoverVC.apply(state: state, force: false)
    }

    private func handleProviderAction(provider: ProviderId?, button: NSStatusBarButton, isRightClick: Bool) {
        if isRightClick, let event = NSApp.currentEvent {
            presentContextMenu(provider: provider, event: event, anchor: button)
            return
        }

        guard let targetProvider = provider else {
            // Fallback button shown only when all providers are hidden.
            openPopover(provider: .codex, settings: true, anchorButton: button)
            return
        }

        let decision = popoverRouter.decideClick(
            target: targetProvider,
            settings: false,
            isCurrentlyShown: popover.isShown,
            at: CFAbsoluteTimeGetCurrent()
        )
        switch decision {
        case .close:
            if popover.isShown {
                popover.performClose(nil)
            }
        case .open(let p, let settings):
            openPopover(provider: p, settings: settings, anchorButton: button)
        }
    }

    private func openPopover(provider: ProviderId, settings: Bool, anchorButton: NSStatusBarButton) {
        if popover.isShown {
            suppressCloseRecord = true
            popover.performClose(nil)
            suppressCloseRecord = false
        }
        popoverRouter.markOpened(provider: provider, settings: settings)
        popoverVC.show(provider: provider, settings: settings, state: controller.uiState)
        controller.setPopoverMode(visible: true, showingSettings: settings)
        popover.show(relativeTo: anchorButton.bounds, of: anchorButton, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func presentContextMenu(provider: ProviderId?, event: NSEvent, anchor: NSView) {
        let menu = NSMenu()
        if let provider = provider {
            let item = NSMenuItem(
                title: "Refresh \(provider.displayName)",
                action: #selector(handleRefreshSingle(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = provider.rawValue
            menu.addItem(item)
        }

        let refreshAllItem = NSMenuItem(title: "Refresh All", action: #selector(handleRefreshNow), keyEquivalent: "r")
        refreshAllItem.target = self
        menu.addItem(refreshAllItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.representedObject = provider?.rawValue
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit BleedBar", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        NSMenu.popUpContextMenu(menu, with: event, for: anchor)
    }

    @objc private func handleRefreshSingle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = ProviderId(rawValue: raw)
        else { return }
        controller.refreshProvider(provider)
    }

    @objc private func handleRefreshNow() {
        controller.refreshAll(force: true)
    }

    @objc private func handleOpenSettings(_ sender: NSMenuItem) {
        let requested = (sender.representedObject as? String).flatMap(ProviderId.init(rawValue:))
        let targetProvider = requested ?? controller.enabledProviders().first?.provider ?? .codex
        let anchorButton = statusBar.button(for: targetProvider)
            ?? controller.enabledProviders().first.flatMap { statusBar.button(for: $0.provider) }
            ?? statusBar.fallbackButton
        guard let button = anchorButton else { return }
        openPopover(provider: targetProvider, settings: true, anchorButton: button)
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
