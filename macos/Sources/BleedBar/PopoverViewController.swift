import AppKit
import UniformTypeIdentifiers

private final class QuotaBarView: NSView {
    private let fraction: CGFloat
    private let fillColor: NSColor

    init(percent: UInt32, isExhausted: Bool) {
        self.fraction = CGFloat(min(100, percent)) / 100.0
        if isExhausted || percent < 15 {
            self.fillColor = .systemRed
        } else if percent <= 40 {
            self.fillColor = .systemOrange
        } else {
            self.fillColor = .systemGreen
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 6))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 6).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let trackPath = NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3)
        NSColor.quaternaryLabelColor.setFill()
        trackPath.fill()

        guard fraction > 0 else { return }
        let fillW = max(6, bounds.width * fraction)
        let fillRect = NSRect(x: 0, y: 0, width: min(bounds.width, fillW), height: bounds.height)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 3, yRadius: 3)
        fillColor.setFill()
        fillPath.fill()
    }
}

private final class StatusPillView: NSView {
    init(text: String, tint: NSColor) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.backgroundColor = tint.withAlphaComponent(0.16).cgColor
        translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        label.textColor = tint
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

final class PopoverViewController: NSViewController {
    private let controller: QuotaController
    private var selectedProvider: ProviderId = .codex
    private var showSettings = false
    private var lastRenderFingerprint: String = ""
    private var renderedState: UIStateSnapshot
    private(set) var rebuildCount: UInt64 = 0
    var onModeChange: ((Bool) -> Void)?

    private let rootStack = NSStackView()
    private let popoverWidth: CGFloat = 356

    private lazy var sameDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = .current
        f.dateFormat = "'Today' HH:mm"
        return f
    }()

    private lazy var fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = .current
        f.dateFormat = "EEE d MMM, HH:mm"
        return f
    }()

    init(controller: QuotaController) {
        self.controller = controller
        self.renderedState = controller.uiState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let fx = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: 220))
        fx.material = .popover
        fx.blendingMode = .behindWindow
        fx.state = .active

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: fx.topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            fx.widthAnchor.constraint(equalToConstant: popoverWidth),
        ])

        view = fx
        apply(state: controller.uiState, force: true)
    }

    func show(provider: ProviderId, settings: Bool, state: UIStateSnapshot? = nil) {
        selectedProvider = provider
        showSettings = settings
        if isViewLoaded {
            apply(state: state ?? controller.uiState, force: true)
        }
    }

    func apply(state: UIStateSnapshot, force: Bool = false) {
        guard isViewLoaded else { return }
        let fp = renderFingerprint(state: state)
        if !force && fp == lastRenderFingerprint {
            return
        }
        lastRenderFingerprint = fp
        renderedState = state
        rebuildCount &+= 1
        rebuild(state: state)
    }

    private func renderFingerprint(state: UIStateSnapshot) -> String {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if showSettings {
            let packs = IconAssets.shared.availableChibiPacks().map { $0.rawValue }.joined(separator: ",")
            let customFlags = ProviderId.allCases.map {
                "\($0.rawValue):\(IconAssets.shared.hasCustomAvatar(for: $0) ? 1 : 0)"
            }.joined(separator: ",")
            // Intentionally excludes evaluated/last_sync_age/nowEpoch so timer ticks never tear down Settings controls.
            return "settings|\(isDark ? "D" : "L")|\(state.preferences)|\(state.customAvatarRevision)|\(packs)|\(customFlags)"
        }
        let enabled = state.enabledProviders()
        let activeProvider = enabled.contains(where: { $0.provider == selectedProvider }) ? selectedProvider : (enabled.first?.provider ?? selectedProvider)
        let d = state.evaluated[activeProvider]
        let loading = state.inFlight.contains(activeProvider) ? "1" : "0"
        let cfg = state.config(for: activeProvider)
        let forecast = state.forecasts[activeProvider]
        return "detail|\(isDark ? "D" : "L")|\(activeProvider.rawValue)|\(enabled.map { $0.provider.rawValue })|\(cfg)|\(state.preferences.chibi_pack.rawValue)|\(state.preferences.show_weekly_pace_chart)|\(state.customAvatarRevision)|\(loading)|\(String(describing: d))|\(String(describing: forecast))"
    }

    private func rebuild(state: UIStateSnapshot) {
        for v in rootStack.arrangedSubviews {
            rootStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        if showSettings {
            buildSettingsView(state: state)
        } else {
            buildDetailView(state: state)
        }

        view.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: popoverWidth, height: max(120, ceil(view.fittingSize.height)))
    }

    // MARK: - Detail Mode

    private func buildDetailView(state: UIStateSnapshot) {
        let enabled = state.enabledProviders()
        if !enabled.isEmpty && !enabled.contains(where: { $0.provider == selectedProvider }) {
            selectedProvider = enabled[0].provider
        }

        if enabled.count > 1 {
            let switcher = NSSegmentedControl(
                labels: enabled.map { $0.provider.displayName },
                trackingMode: .selectOne,
                target: self,
                action: #selector(handleProviderTabChanged(_:))
            )
            switcher.selectedSegment = enabled.firstIndex(where: { $0.provider == selectedProvider }) ?? 0
            switcher.controlSize = .small
            switcher.segmentDistribution = .fillEqually
            addFullWidth(switcher)
        }

        let cfg = state.config(for: selectedProvider)
        let disp = state.evaluated[selectedProvider]
        let loading = state.inFlight.contains(selectedProvider)

        // Header row
        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8

        let iconView = NSImageView()
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        iconView.image = IconAssets.shared.icon(
            for: selectedProvider,
            style: cfg.icon_style,
            pack: state.preferences.chibi_pack,
            size: 28,
            isDark: isDark
        )
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),
        ])
        header.addArrangedSubview(iconView)

        let title = NSTextField(labelWithString: selectedProvider.displayName)
        title.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.addArrangedSubview(title)

        if let disp = disp {
            let (badgeText, badgeColor) = statusBadge(for: disp, loading: loading)
            header.addArrangedSubview(StatusPillView(text: badgeText, tint: badgeColor))
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.fittingSizeCompression, for: .horizontal)
        header.addArrangedSubview(spacer)

        let refreshBtn = makeSymbolButton(symbol: "arrow.clockwise", fallback: "↻", toolTip: "Refresh", action: #selector(handleRefreshProvider))
        refreshBtn.isEnabled = !loading
        header.addArrangedSubview(refreshBtn)

        let settingsBtn = makeSymbolButton(symbol: "gearshape", fallback: "⚙", toolTip: "Settings", action: #selector(handleToggleSettings))
        header.addArrangedSubview(settingsBtn)

        addFullWidth(header)
        addFullWidth(makeSeparator())

        if enabled.isEmpty {
            addFullWidth(makeBanner(
                text: "No providers enabled. Open Settings to re-add Codex or Antigravity.",
                tint: .secondaryLabelColor
            ))
        } else if let disp = disp {
            if let banner = bannerMessage(for: disp, provider: selectedProvider, loading: loading) {
                addFullWidth(makeBanner(text: banner.0, tint: banner.1))
            }

            for w in disp.windows {
                addFullWidth(makeWindowCard(window: w, isExhausted: disp.is_exhausted && !disp.is_stale))
            }

            if state.preferences.show_weekly_pace_chart,
               let forecast = state.forecasts[selectedProvider] {
                addFullWidth(makePaceChartSection(forecast: forecast, nowEpoch: state.nowEpoch))
            }
        }

        addFullWidth(makeSeparator())

        // Footer
        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8

        let syncText: String
        if loading {
            syncText = "Refreshing…"
        } else if let disp = disp {
            syncText = "Synced \(disp.last_sync_age)"
        } else {
            syncText = "Not synced yet"
        }
        let syncLabel = NSTextField(labelWithString: syncText)
        syncLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        syncLabel.textColor = .secondaryLabelColor
        syncLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(syncLabel)

        let settingsLink = makeTextButton("Settings…", action: #selector(handleToggleSettings))
        footer.addArrangedSubview(settingsLink)

        let quitBtn = makeTextButton("Quit", action: #selector(handleQuit))
        footer.addArrangedSubview(quitBtn)

        addFullWidth(footer)
    }

    private func makeWindowCard(window: EvaluatedWindow, isExhausted: Bool) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.alignment = .firstBaseline

        let titleText = windowTitle(window.label) + (window.is_limiting ? " · limiting" : "")
        let nameLbl = NSTextField(labelWithString: titleText)
        nameLbl.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        nameLbl.textColor = .labelColor
        nameLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topRow.addArrangedSubview(nameLbl)

        let pctString = window.remaining_percent == 0 ? "0% · Exhausted" : "\(window.remaining_percent)% left"
        let pctLbl = NSTextField(labelWithString: pctString)
        pctLbl.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        pctLbl.textColor = window.remaining_percent == 0 ? .systemRed : .labelColor
        topRow.addArrangedSubview(pctLbl)
        addFullWidth(topRow, to: stack, inset: 20)

        let bar = QuotaBarView(percent: window.remaining_percent, isExhausted: isExhausted || window.remaining_percent == 0)
        addFullWidth(bar, to: stack, inset: 20)

        let bottomRow = NSStackView()
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY

        let cdText: String
        if window.reset_epoch == nil {
            cdText = "Reset time unknown"
        } else if window.reset_due {
            cdText = "Reset due — refreshing"
        } else {
            cdText = "Resets in \(window.countdown)"
        }
        let cdLbl = NSTextField(labelWithString: cdText)
        cdLbl.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        cdLbl.textColor = .secondaryLabelColor
        cdLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bottomRow.addArrangedSubview(cdLbl)

        if let epoch = window.reset_epoch {
            let localTime = formatLocalReset(epoch: epoch)
            let timeLbl = NSTextField(labelWithString: localTime)
            timeLbl.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            timeLbl.textColor = .tertiaryLabelColor
            bottomRow.addArrangedSubview(timeLbl)
        }

        addFullWidth(bottomRow, to: stack, inset: 20)
        return card
    }

    // MARK: - Settings Mode

    private func buildSettingsView(state: UIStateSnapshot) {
        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8

        let backBtn = makeTextButton("‹ Back", action: #selector(handleBackToDetail))
        header.addArrangedSubview(backBtn)

        let title = NSTextField(labelWithString: "Settings")
        title.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.addArrangedSubview(title)

        addFullWidth(header)
        addFullWidth(makeSeparator())

        let sectionLbl = NSTextField(labelWithString: "PROVIDERS & DISPLAY")
        sectionLbl.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        sectionLbl.textColor = .secondaryLabelColor
        addFullWidth(sectionLbl)

        let availablePacks = IconAssets.shared.availableChibiPacks()

        for (index, cfg) in state.preferences.providers.enumerated() {
            addFullWidth(makeProviderSettingsCard(
                cfg: cfg,
                index: index,
                total: state.preferences.providers.count,
                chibiAvailable: !availablePacks.isEmpty
            ))
        }

        if !availablePacks.isEmpty {
            let packRow = NSStackView()
            packRow.orientation = .horizontal
            packRow.alignment = .centerY
            packRow.spacing = 8

            let packLbl = NSTextField(labelWithString: "T3 Chibi Pack")
            packLbl.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            packLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
            packRow.addArrangedSubview(packLbl)

            let packs = ChibiPack.allCases
            let seg = NSSegmentedControl(
                labels: packs.map { $0.displayName },
                trackingMode: .selectOne,
                target: self,
                action: #selector(handleChibiPackChanged(_:))
            )
            seg.controlSize = .small
            for (i, pack) in packs.enumerated() {
                seg.setEnabled(availablePacks.contains(pack), forSegment: i)
            }
            seg.selectedSegment = packs.firstIndex(of: state.preferences.chibi_pack) ?? 0
            packRow.addArrangedSubview(seg)
            addFullWidth(packRow)
        } else {
            let note = NSTextField(labelWithString: "Optional T3 chibi sprites not found on this Mac — use Logo or Choose Image…")
            note.font = NSFont.systemFont(ofSize: 10)
            note.textColor = .tertiaryLabelColor
            note.lineBreakMode = .byWordWrapping
            addFullWidth(note)
        }

        let refreshRow = NSStackView()
        refreshRow.orientation = .horizontal
        refreshRow.alignment = .centerY
        refreshRow.spacing = 8

        let refreshLbl = NSTextField(labelWithString: "Refresh Every")
        refreshLbl.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        refreshLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        refreshRow.addArrangedSubview(refreshLbl)

        let intervals: [UInt64] = [60, 120, 300]
        let intSeg = NSSegmentedControl(
            labels: ["1m", "2m", "5m"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleRefreshIntervalChanged(_:))
        )
        intSeg.controlSize = .small
        intSeg.selectedSegment = intervals.firstIndex(of: state.preferences.refresh_interval_secs) ?? 1
        refreshRow.addArrangedSubview(intSeg)
        addFullWidth(refreshRow)

        let chartToggle = NSButton(
            checkboxWithTitle: "Show weekly pace chart in popover",
            target: self,
            action: #selector(handleToggleWeeklyPaceChart(_:))
        )
        chartToggle.controlSize = .small
        chartToggle.font = NSFont.systemFont(ofSize: 11)
        chartToggle.state = state.preferences.show_weekly_pace_chart ? .on : .off
        addFullWidth(chartToggle)

        addFullWidth(makeSeparator())

        let foot = NSStackView()
        foot.orientation = .horizontal
        foot.alignment = .centerY

        let ver = NSTextField(labelWithString: "Codex + AG only · Local read-only")
        ver.font = NSFont.systemFont(ofSize: 10)
        ver.textColor = .tertiaryLabelColor
        ver.setContentHuggingPriority(.defaultLow, for: .horizontal)
        foot.addArrangedSubview(ver)

        foot.addArrangedSubview(makeTextButton("Quit", action: #selector(handleQuit)))
        addFullWidth(foot)
    }

    private func makeProviderSettingsCard(cfg: ProviderConfig, index: Int, total: Int, chibiAvailable: Bool) -> NSView {
        let tag = providerTag(cfg.provider)
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.edgeInsets = NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])

        // Top row: checkbox + reorder arrows
        let top = NSStackView()
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 6

        let toggle = NSButton(checkboxWithTitle: cfg.provider.displayName, target: self, action: #selector(handleToggleProvider(_:)))
        toggle.tag = tag
        toggle.state = cfg.enabled ? .on : .off
        toggle.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        toggle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        top.addArrangedSubview(toggle)

        let upBtn = NSButton(title: "↑", target: self, action: #selector(handleMoveUp(_:)))
        upBtn.bezelStyle = .rounded
        upBtn.controlSize = .small
        upBtn.tag = tag
        upBtn.isEnabled = index > 0
        upBtn.setAccessibilityLabel("Move \(cfg.provider.displayName) left")
        top.addArrangedSubview(upBtn)

        let downBtn = NSButton(title: "↓", target: self, action: #selector(handleMoveDown(_:)))
        downBtn.bezelStyle = .rounded
        downBtn.controlSize = .small
        downBtn.tag = tag
        downBtn.isEnabled = index < total - 1
        downBtn.setAccessibilityLabel("Move \(cfg.provider.displayName) right")
        top.addArrangedSubview(downBtn)

        addFullWidth(top, to: stack, inset: 20)
        let modeRow = NSStackView()
        modeRow.orientation = .horizontal
        modeRow.alignment = .centerY
        let modeLbl = NSTextField(labelWithString: "View")
        modeLbl.font = NSFont.systemFont(ofSize: 11)
        modeLbl.textColor = .secondaryLabelColor
        modeLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        modeRow.addArrangedSubview(modeLbl)

        let modeSeg = NSSegmentedControl(
            labels: ["Compact", "Both", "Custom"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleDisplayModeChanged(_:))
        )
        modeSeg.controlSize = .small
        modeSeg.tag = tag
        switch cfg.display_mode {
        case .compact: modeSeg.selectedSegment = 0
        case .bothWindows: modeSeg.selectedSegment = 1
        case .custom: modeSeg.selectedSegment = 2
        }
        modeRow.addArrangedSubview(modeSeg)
        addFullWidth(modeRow, to: stack, inset: 20)

        if cfg.display_mode == .custom {
            let fields = NSStackView()
            fields.orientation = .horizontal
            fields.spacing = 8

            let cb5h = makeFieldCheckbox("5h", on: cfg.show_short_window, tag: tag, action: #selector(handleToggleShortWindow(_:)))
            let cbWk = makeFieldCheckbox("Weekly", on: cfg.show_weekly_window, tag: tag, action: #selector(handleToggleWeeklyWindow(_:)))
            let cbPct = makeFieldCheckbox("%", on: cfg.show_percent, tag: tag, action: #selector(handleTogglePercent(_:)))
            let cbCd = makeFieldCheckbox("Reset", on: cfg.show_countdown, tag: tag, action: #selector(handleToggleCountdown(_:)))
            fields.addArrangedSubview(cb5h)
            fields.addArrangedSubview(cbWk)
            fields.addArrangedSubview(cbPct)
            fields.addArrangedSubview(cbCd)
            stack.addArrangedSubview(fields)
        }

        // Icon style row
        let iconRow = NSStackView()
        iconRow.orientation = .horizontal
        iconRow.alignment = .centerY
        iconRow.spacing = 6

        let iconLbl = NSTextField(labelWithString: "Icon")
        iconLbl.font = NSFont.systemFont(ofSize: 11)
        iconLbl.textColor = .secondaryLabelColor
        iconLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        iconRow.addArrangedSubview(iconLbl)

        let iconSeg = NSSegmentedControl(
            labels: ["Logo", "Chibi", "Custom"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleIconStyleChanged(_:))
        )
        iconSeg.controlSize = .small
        iconSeg.tag = tag
        iconSeg.setEnabled(chibiAvailable, forSegment: 1)
        iconSeg.setEnabled(IconAssets.shared.hasCustomAvatar(for: cfg.provider), forSegment: 2)
        switch cfg.icon_style {
        case .logo: iconSeg.selectedSegment = 0
        case .chibi: iconSeg.selectedSegment = chibiAvailable ? 1 : 0
        case .custom: iconSeg.selectedSegment = IconAssets.shared.hasCustomAvatar(for: cfg.provider) ? 2 : 0
        }
        iconRow.addArrangedSubview(iconSeg)

        let chooseBtn = NSButton(title: "Image…", target: self, action: #selector(handleChooseCustomImage(_:)))
        chooseBtn.bezelStyle = .rounded
        chooseBtn.controlSize = .small
        chooseBtn.tag = tag
        iconRow.addArrangedSubview(chooseBtn)

        addFullWidth(iconRow, to: stack, inset: 20)
        return card
    }

    // MARK: - Actions

    @objc private func handleProviderTabChanged(_ sender: NSSegmentedControl) {
        let enabled = renderedState.enabledProviders()
        guard sender.selectedSegment >= 0 && sender.selectedSegment < enabled.count else { return }
        selectedProvider = enabled[sender.selectedSegment].provider
        apply(state: controller.uiState, force: true)
    }

    @objc private func handleRefreshProvider() {
        controller.refreshProvider(selectedProvider)
        apply(state: controller.uiState, force: false)
    }

    @objc private func handleToggleSettings() {
        showSettings = true
        onModeChange?(true)
        apply(state: controller.uiState, force: true)
    }

    @objc private func handleBackToDetail() {
        showSettings = false
        onModeChange?(false)
        apply(state: controller.uiState, force: true)
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }

    @objc private func handleToggleProvider(_ sender: NSButton) {
        controller.setProviderEnabled(providerFromTag(sender.tag), enabled: sender.state == .on)
        apply(state: controller.uiState, force: false)
    }

    @objc private func handleMoveUp(_ sender: NSButton) {
        controller.moveProvider(providerFromTag(sender.tag), delta: -1)
        apply(state: controller.uiState, force: false)
    }

    @objc private func handleMoveDown(_ sender: NSButton) {
        controller.moveProvider(providerFromTag(sender.tag), delta: 1)
        apply(state: controller.uiState, force: false)
    }

    @objc private func handleDisplayModeChanged(_ sender: NSSegmentedControl) {
        let mode: DisplayMode
        switch sender.selectedSegment {
        case 1: mode = .bothWindows
        case 2: mode = .custom
        default: mode = .compact
        }
        controller.updateProviderConfig(providerFromTag(sender.tag)) { $0.display_mode = mode }
        apply(state: controller.uiState, force: false)
    }

    @objc private func handleToggleShortWindow(_ sender: NSButton) {
        controller.updateProviderConfig(providerFromTag(sender.tag)) { $0.show_short_window = sender.state == .on }
    }

    @objc private func handleToggleWeeklyWindow(_ sender: NSButton) {
        controller.updateProviderConfig(providerFromTag(sender.tag)) { $0.show_weekly_window = sender.state == .on }
    }

    @objc private func handleTogglePercent(_ sender: NSButton) {
        controller.updateProviderConfig(providerFromTag(sender.tag)) { $0.show_percent = sender.state == .on }
    }

    @objc private func handleToggleCountdown(_ sender: NSButton) {
        controller.updateProviderConfig(providerFromTag(sender.tag)) { $0.show_countdown = sender.state == .on }
    }

    @objc private func handleIconStyleChanged(_ sender: NSSegmentedControl) {
        let style: IconStyle
        switch sender.selectedSegment {
        case 1: style = .chibi
        case 2: style = .custom
        default: style = .logo
        }
        controller.updateProviderConfig(providerFromTag(sender.tag)) { $0.icon_style = style }
        apply(state: controller.uiState, force: false)
    }

    @objc private func handleChooseCustomImage(_ sender: NSButton) {
        let provider = providerFromTag(sender.tag)
        let panel = NSOpenPanel()
        panel.title = "Choose avatar for \(provider.displayName)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .heic]

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            if IconAssets.shared.importCustomAvatar(from: url, for: provider) {
                controller.updateProviderConfig(provider) { $0.icon_style = .custom }
                apply(state: controller.uiState, force: false)
            }
        }
    }

    @objc private func handleChibiPackChanged(_ sender: NSSegmentedControl) {
        let packs = ChibiPack.allCases
        guard sender.selectedSegment >= 0 && sender.selectedSegment < packs.count else { return }
        var next = controller.preferences
        next.chibi_pack = packs[sender.selectedSegment]
        controller.updatePreferences(next)
        apply(state: controller.uiState, force: false)
    }

    @objc private func handleRefreshIntervalChanged(_ sender: NSSegmentedControl) {
        let intervals: [UInt64] = [60, 120, 300]
        guard sender.selectedSegment >= 0 && sender.selectedSegment < intervals.count else { return }
        var next = controller.preferences
        next.refresh_interval_secs = intervals[sender.selectedSegment]
        controller.updatePreferences(next)
    }

    @objc private func handleToggleWeeklyPaceChart(_ sender: NSButton) {
        var next = controller.preferences
        next.show_weekly_pace_chart = sender.state == .on
        controller.updatePreferences(next)
    }

    private func makePaceChartSection(forecast: WeeklyPaceForecast, nowEpoch: Int64) -> NSView {
        let wrap = NSStackView()
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 4

        let header = NSTextField(labelWithString: "Weekly Pace (local history)")
        header.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        addFullWidth(header, to: wrap, inset: 0)

        let chart = WeeklyPaceChartView(forecast: forecast, nowEpoch: nowEpoch)
        addFullWidth(chart, to: wrap, inset: 0)

        let ratePct = Double(forecast.burn_bps_per_hour) / 100.0
        let captionText: String
        switch forecast.kind {
        case .collecting:
            captionText = "Collecting usage history (\(forecast.sample_count)/4 samples, need ≥30m span)."
        case .noDecline:
            captionText = "No measurable weekly burn in recent samples."
        case .safeUntilReset:
            captionText = String(format: "On pace through reset (~%.1f%%/h recent rate).", ratePct)
        case .projectedHit:
            if let hit = forecast.projected_hit_epoch {
                captionText = String(format: "Est. hit %@ at recent rate (~%.1f%%/h) — estimate only, not task-level.", formatLocalReset(epoch: hit), ratePct)
            } else {
                captionText = "Projected exhaustion before reset — estimate only."
            }
        case .exhausted:
            captionText = "Weekly limit exhausted."
        }
        let caption = NSTextField(wrappingLabelWithString: captionText)
        caption.font = NSFont.systemFont(ofSize: 10)
        caption.textColor = forecast.kind == .projectedHit ? .systemOrange : .tertiaryLabelColor
        addFullWidth(caption, to: wrap, inset: 0)
        return wrap
    }

    private func addFullWidth(_ child: NSView, to stack: NSStackView? = nil, inset: CGFloat = 28) {
        let target = stack ?? rootStack
        child.translatesAutoresizingMaskIntoConstraints = false
        target.addArrangedSubview(child)
        child.widthAnchor.constraint(equalTo: target.widthAnchor, constant: -inset).isActive = true
    }

    // MARK: - Helpers

    private func providerTag(_ provider: ProviderId) -> Int {
        provider == .codex ? 0 : 1
    }

    private func providerFromTag(_ tag: Int) -> ProviderId {
        tag == 0 ? .codex : .ag
    }

    private func statusBadge(for disp: EvaluatedDisplay, loading: Bool) -> (String, NSColor) {
        if loading && disp.windows.isEmpty {
            return ("Loading", .secondaryLabelColor)
        }
        switch disp.status {
        case .fresh: return ("Fresh", .systemGreen)
        case .exhausted: return ("Exhausted", .systemRed)
        case .stale: return ("Stale", .systemOrange)
        case .resetPending: return ("Resetting", .systemOrange)
        case .authRequired: return ("Sign in", .systemOrange)
        case .offline: return ("Offline", .systemGray)
        case .unavailable: return ("Unavailable", .systemGray)
        }
    }

    private func bannerMessage(for disp: EvaluatedDisplay, provider: ProviderId, loading: Bool) -> (String, NSColor)? {
        if loading && disp.windows.isEmpty {
            return ("Reading live quota from \(provider == .codex ? "codex app-server" : "agy usage")…", .secondaryLabelColor)
        }
        switch disp.status {
        case .authRequired:
            let cmd = provider == .codex ? "codex login" : "agy"
            return ("Sign in required. Run `\(cmd)` in Terminal, then click Refresh.", .systemOrange)
        case .offline:
            if disp.windows.isEmpty {
                return ("Offline or timed out — retrying automatically with backoff.", .systemGray)
            }
            return ("Offline — showing last synced snapshot (\(disp.last_sync_age)).", .systemOrange)
        case .unavailable:
            let reason = disp.reason.isEmpty ? "no data" : disp.reason
            if reason == "cli_missing" {
                let cli = provider == .codex ? "codex" : "agy"
                return ("`\(cli)` CLI not found in ~/.local/bin, Homebrew, or PATH.", .systemOrange)
            }
            return ("Quota unavailable (\(reason)).", .secondaryLabelColor)
        case .stale:
            return ("Data is stale (last synced \(disp.last_sync_age)) — refreshing automatically.", .systemOrange)
        case .resetPending:
            return ("A reset window just passed — refreshing quota.", .systemOrange)
        case .fresh, .exhausted:
            return nil
        }
    }

    private func windowTitle(_ label: String) -> String {
        switch label {
        case "5h": return "5-hour window"
        case "weekly": return "Weekly window"
        case "monthly": return "Monthly window"
        default: return "\(label) window"
        }
    }

    private func formatLocalReset(epoch: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(epoch))
        if Calendar.current.isDateInToday(date) {
            return sameDayFormatter.string(from: date)
        }
        return fullDateFormatter.string(from: date)
    }

    private func makeSeparator() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        return line
    }

    private func makeBanner(text: String, tint: NSColor) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 6
        box.layer?.backgroundColor = tint.withAlphaComponent(0.12).cgColor
        let lbl = NSTextField(wrappingLabelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 11)
        lbl.textColor = .labelColor
        lbl.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            lbl.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            lbl.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            lbl.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
        ])
        return box
    }

    private func makeSymbolButton(symbol: String, fallback: String, toolTip: String, action: Selector) -> NSButton {
        let btn: NSButton
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip) {
            btn = NSButton(image: img, target: self, action: action)
        } else {
            btn = NSButton(title: fallback, target: self, action: action)
        }
        btn.isBordered = false
        btn.bezelStyle = .inline
        btn.controlSize = .small
        btn.toolTip = toolTip
        btn.setAccessibilityLabel(toolTip)
        return btn
    }

    private func makeTextButton(_ title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .inline
        btn.isBordered = false
        btn.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        btn.contentTintColor = .secondaryLabelColor
        return btn
    }

    private func makeFieldCheckbox(_ title: String, on: Bool, tag: Int, action: Selector) -> NSButton {
        let cb = NSButton(checkboxWithTitle: title, target: self, action: action)
        cb.state = on ? .on : .off
        cb.controlSize = .small
        cb.font = NSFont.systemFont(ofSize: 11)
        cb.tag = tag
        return cb
    }
}
