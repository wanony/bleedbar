import AppKit

// Minimal Milestone 2 popover; upgraded in Milestone 3 with full Settings & visual polish.
final class PopoverViewController: NSViewController {
    private let controller: QuotaController
    private var selectedProvider: ProviderId = .codex
    private var showSettings = false
    private let rootStack = NSStackView()

    init(controller: QuotaController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let fx = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 320, height: 220))
        fx.material = .popover
        fx.blendingMode = .behindWindow
        fx.state = .active

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: fx.topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            fx.widthAnchor.constraint(equalToConstant: 320),
        ])

        view = fx
        rebuild()
    }

    func show(provider: ProviderId, settings: Bool) {
        selectedProvider = provider
        showSettings = settings
        if isViewLoaded {
            rebuild()
        }
    }

    func rebuild() {
        guard isViewLoaded else { return }
        for v in rootStack.arrangedSubviews {
            rootStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let header = NSTextField(labelWithString: showSettings ? "BleedBar Settings" : selectedProvider.displayName)
        header.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        rootStack.addArrangedSubview(header)

        if let disp = controller.evaluated[selectedProvider] {
            if disp.windows.isEmpty {
                let lbl = NSTextField(labelWithString: "Status: \(disp.status.rawValue) (\(disp.reason.isEmpty ? "no data" : disp.reason))")
                lbl.textColor = .secondaryLabelColor
                rootStack.addArrangedSubview(lbl)
            } else {
                for w in disp.windows {
                    let row = NSTextField(labelWithString: "\(w.label): \(w.remaining_percent)% remaining — \(w.countdown)")
                    row.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                    rootStack.addArrangedSubview(row)
                }
            }
            let sync = NSTextField(labelWithString: "Synced \(disp.last_sync_age)")
            sync.font = NSFont.systemFont(ofSize: 11)
            sync.textColor = .secondaryLabelColor
            rootStack.addArrangedSubview(sync)
        }
        view.layoutSubtreeIfNeeded()
    }
}
