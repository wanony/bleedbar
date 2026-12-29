import AppKit

final class ProviderSegmentButton: NSView {
    let provider: ProviderId
    var onPrimaryClick: ((ProviderId, NSView) -> Void)?
    var onSecondaryClick: ((NSEvent) -> Void)?

    private let iconView = NSImageView()
    private let textField = NSTextField(labelWithString: "--")
    private var isHighlighted = false {
        didSet { needsDisplay = true }
    }

    init(provider: ProviderId) {
        self.provider = provider
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 22))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(provider.displayName)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        textField.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        textField.lineBreakMode = .byTruncatingTail
        textField.alignment = .left
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.isEditable = false
        textField.isSelectable = false
        textField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textField)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            textField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(display: EvaluatedDisplay, config: ProviderConfig, chibiPack: ChibiPack, loading: Bool) {
        let iconSize: CGFloat = (config.icon_style == .chibi || config.icon_style == .custom) ? 18 : 15
        iconView.image = IconAssets.shared.icon(for: provider, style: config.icon_style, pack: chibiPack, size: iconSize)
        if let widthConstraint = iconView.constraints.first(where: { $0.firstAttribute == .width }) {
            widthConstraint.constant = iconSize
        }
        if let heightConstraint = iconView.constraints.first(where: { $0.firstAttribute == .height }) {
            heightConstraint.constant = iconSize
        }

        let text = display.menu_text
        textField.stringValue = loading && display.windows.isEmpty ? "…" : text

        if display.is_exhausted && !display.is_stale {
            textField.textColor = .systemRed
        } else if display.status == .authRequired {
            textField.textColor = .systemOrange
        } else if display.is_stale || display.status == .offline || display.status == .unavailable {
            textField.textColor = .secondaryLabelColor
        } else {
            textField.textColor = .labelColor
        }

        setAccessibilityValue(display.accessibility_value)
        toolTip = "\(provider.displayName) — \(display.accessibility_value)"
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let textSize = textField.intrinsicContentSize
        let iconW: CGFloat = iconView.constraints.first(where: { $0.firstAttribute == .width })?.constant ?? 16
        return NSSize(width: ceil(6 + iconW + 4 + textSize.width + 6), height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isHighlighted {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            NSColor.quaternaryLabelColor.setFill()
            path.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        isHighlighted = true
    }

    override func mouseUp(with event: NSEvent) {
        isHighlighted = false
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onPrimaryClick?(provider, self)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onSecondaryClick?(event)
    }

    override func accessibilityPerformPress() -> Bool {
        onPrimaryClick?(provider, self)
        return true
    }
}

final class StatusBarClusterView: NSView {
    var onProviderClick: ((ProviderId, NSView) -> Void)?
    var onContextMenu: ((NSEvent, NSView) -> Void)?

    private var segments: [ProviderId: ProviderSegmentButton] = [:]
    private let stack = NSStackView()
    private let emptyButton = NSButton(title: "BleedBar", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        emptyButton.bezelStyle = .inline
        emptyButton.isBordered = false
        emptyButton.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        emptyButton.target = self
        emptyButton.action = #selector(emptyClicked)
        emptyButton.setAccessibilityLabel("BleedBar settings")

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func emptyClicked() {
        onProviderClick?(.codex, self)
    }

    func update(controller: QuotaController) -> CGFloat {
        let enabled = controller.enabledProviders()
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if enabled.isEmpty {
            stack.addArrangedSubview(emptyButton)
            let w = ceil(emptyButton.intrinsicContentSize.width + 12)
            setFrameSize(NSSize(width: w, height: 22))
            return w
        }

        var totalWidth: CGFloat = 4
        for (idx, cfg) in enabled.enumerated() {
            let seg = segments[cfg.provider] ?? {
                let b = ProviderSegmentButton(provider: cfg.provider)
                b.onPrimaryClick = { [weak self] pid, anchor in
                    self?.onProviderClick?(pid, anchor)
                }
                b.onSecondaryClick = { [weak self] event in
                    guard let self = self else { return }
                    self.onContextMenu?(event, b)
                }
                segments[cfg.provider] = b
                return b
            }()
            if let disp = controller.evaluated[cfg.provider] {
                seg.configure(
                    display: disp,
                    config: cfg,
                    chibiPack: controller.preferences.chibi_pack,
                    loading: controller.inFlight.contains(cfg.provider)
                )
            }
            let segSize = seg.intrinsicContentSize
            seg.translatesAutoresizingMaskIntoConstraints = false
            let existingWidths = seg.constraints.filter { $0.firstAttribute == .width && $0.secondItem == nil }
            if let first = existingWidths.first {
                first.constant = segSize.width
                if existingWidths.count > 1 {
                    NSLayoutConstraint.deactivate(Array(existingWidths.dropFirst()))
                }
            } else {
                seg.widthAnchor.constraint(equalToConstant: segSize.width).isActive = true
            }
            if idx > 0 {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
                sep.heightAnchor.constraint(equalToConstant: 12).isActive = true
                stack.addArrangedSubview(sep)
                totalWidth += 1 + stack.spacing
            }
            stack.addArrangedSubview(seg)
            totalWidth += segSize.width + (idx > 0 ? stack.spacing : 0)
        }

        let clamped = max(28, ceil(totalWidth))
        setFrameSize(NSSize(width: clamped, height: 22))
        return clamped
    }
}
