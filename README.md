# BleedBar

**Experimental `v0.1.3`** — a tiny, fast, native macOS menu bar quota monitor for **Codex** and **Antigravity (AG)** only.

**Project page:** [wanony.github.io/bleedbar](https://wanony.github.io/bleedbar/)

- No Electron, no WebView, no background helper daemons, no telemetry, no credential extraction.
- Strictly **Codex** and **Antigravity Gemini** (`3p-*` buckets are ignored; no Claude/Anthropic support).
- Default compact menu bar: separate native status item per enabled provider (icon + lowest remaining window + live UTC reset countdown), side by side.
- Click Codex to open Codex's own usage/reset detail popover, or click Antigravity to open Antigravity's detail popover. Open Settings from either popover to reorder or remove/re-add providers, switch `Compact` / `Both` / `Custom` fields, choose local custom avatars or optional local T3 chibi sprites, and adjust refresh interval (`1m` / `2m` / `5m`).
- **Opt-in weekly pace chart** (off by default; enable in Settings): records bounded local weekly remaining snapshots (`~/Library/Application Support/BleedBar/history.json`, capped at 512 samples/provider, segmented by reset timestamp, zero account identity or telemetry). Draws observed points with a linear even-pace guide and only shows a dashed exhaustion projection when at least **4 contiguous samples** span **≥30 minutes** (after any >6h gap or reset) with **≥0.5%** observed decline. Otherwise shows *"Collecting usage history"* or *"No measurable weekly burn."* Projections are rough estimates at recent pace — not task-level or token-causal forecasts.

![BleedBar preview showing separate Codex and Antigravity menu bar items and popups (synthetic demo data, built-in fallback marks)](docs/screenshots/bleedbar-preview.png)

*Preview rendered directly from BleedBar's AppKit views using synthetic demo quota values and built-in monochrome fallback marks (no personal quota data or third-party trademarks are committed to this repository).*

## Install (Homebrew)

Apple Silicon (`arm64`), macOS 15+ (Sequoia):

```sh
brew install --cask wanony/tap/bleedbar
```

> **Gatekeeper note:** `v0.1.3` releases are **ad-hoc signed** (not Apple-notarized). If macOS blocks the first launch, open **System Settings → Privacy & Security → Open Anyway**, or build locally from source below. Do not disable Gatekeeper globally.

## Requirements

- macOS 15+ on Apple Silicon (`arm64`).
- Installed and signed-in official CLIs (read-only observation only):
  - **Codex:** `codex` CLI (`codex app-server --listen stdio://` JSON-RPC `account/rateLimits/read`)
  - **Antigravity:** `agy` CLI (`agy usage --json`)

BleedBar resolves both CLIs in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, and `PATH`. Subprocesses run on demand with strict timeouts and are reaped immediately after each read.

## Icons, Custom Import & Non-Affiliation

BleedBar is an **unofficial** utility not affiliated with or endorsed by OpenAI or Google. No third-party trademarks, mascot sprites, or personal avatars are bundled in this repository or release archive.

When **Icon** is set to **Logo**, BleedBar resolves locally on your Mac in this order:
1. Preserved local brand PNGs in `~/Library/Application Support/BleedBar/provider-logos/` (`Brand-ProviderIcon-codex.png`, `Brand-ProviderIcon-antigravity.png`). If CodexBar is installed locally and those files are missing, BleedBar performs a one-time copy of only those two named files into App Support — with **zero ongoing dependency** on CodexBar.
2. Installed official app bundle icons (`com.openai.codex` / `com.google.antigravity`) via `NSWorkspace` when preserved PNGs are absent.
3. Built-in minimal monochrome template badges (`>_` / `AG`), as shown in the screenshot above.

Separately, **Image…** imports any user-selected local image into `~/Library/Application Support/BleedBar/avatars/` (resized to 64×64 RGBA PNG), and **Chibi** loads frame 0 at runtime from a local T3 theme directory if present on your Mac.

## Architecture

- **`packages/core` (`bleedbar.core`)**: pure Blood `0.0.24` library (`caps: []`) handling JSON validation (UTF-8, duplicate-key rejection), AG `gemini-*` filtering & alias dedupe, Codex `usedPercent` conversion & PII stripping, UTC reset countdowns, staleness/reset-boundary policy, exponential refresh backoff, preference sanitization, and deterministic weekly pace history/forecasting.
- **`packages/cabi` (`bleedbar.cabi`)**: thin C11 `@export` staticlib (`libbleedbar_core.a`).
- **`macos/`**: native Swift + AppKit bridge linking only Apple system frameworks (`AppKit`, `Foundation`, `CoreGraphics`, `UniformTypeIdentifiers`) and `libbleedbar_core.a`.
  - One immutable `UIStateSnapshot` drives the status bar, detail popover, and Settings popover.
  - Status bar renders into a cached 2× Retina `NSImage` with zero child views on `NSStatusBarButton` (avoiding AppKit `_updateReplicants` redraw loops).
  - Appearance changes pass through `AppearanceChangeGuard` so repeated same-appearance KVO notifications never trigger redraw loops; Settings stays stable on timer ticks (`30s` coalesced timer while closed or in Settings; `1s` only while Detail is open or a reset is under 60s).
- **Why not Blood `pkg/ui`?** Blood `0.0.24` `pkg/ui` provides GPU-rendered windows/panels and does not expose `NSStatusBar`, `NSStatusItem`, or `NSPopover`.

## Measured Footprint (macOS 27.3, arm64)

Measured locally on the same Mac. `BleedBar.app` performance numbers below are from the `v0.1.0` baseline (`880 KB`; `v0.1.3` bundle is **`1,012 KB`** with separate per-provider status items, weekly pace chart, and local brand-logo discovery). `CodexBar.app` numbers are from an earlier idle observation on the same machine (`CodexBar.app` was not running during the final BleedBar re-run).

| Metric | BleedBar (`v0.1.0` baseline) | CodexBar (`/Applications`) |
|---|---:|---:|
| App bundle disk size | **880 KB** (`v0.1.3`: 1,012 KB) | 205 MB (210,348 KB) |
| Cold launch to menu bar ready (median of 3) | **92.8 ms** (88.6–111.9 ms) | not measured |
| Cold launch to first live render (median of 3) | **2,400.9 ms** (2,313–2,595 ms)* | not measured |
| Physical footprint (`footprint`) | **14 MB** | 103 MB |
| Process-tree RSS (idle) | 37.0 MB (37,936 KB) | 21.9 MB (22,416 KB)† |
| Idle CPU over 60s window | **0.033%** (0.020 s) | 0.017% (0.010 s) |
| Lingering child/helper processes | **0** | 0 |

\* First live render is dominated by `agy usage --json` (~2.0–3.3 s) and `codex app-server` (~0.5–1.3 s).  
† `CodexBar` had been running long-term (aged RSS vs fresh launch).

## Build & Verify From Source

Requires Blood `0.0.24` (`~/.blood/bin/blood`) and Xcode Command Line Tools (`swiftc`).

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood check && blood test && blood lint
./scripts/build_app.sh --release
./dist/BleedBar.app/Contents/MacOS/BleedBar --test-integration
./dist/BleedBar.app/Contents/MacOS/BleedBar --probe-redacted
./dist/BleedBar.app/Contents/MacOS/BleedBar --verify-live-compare
```

To package a release archive with `codesign`, `otool -L`, and binary-string privacy checks:

```sh
./scripts/package_release.sh 0.1.3
```

## Privacy

- All provider reads are local and read-only. Account IDs, credit balances, response text, group names, and banners are dropped at parse time.
- Preferences and weekly pace history are saved atomically in `~/Library/Application Support/BleedBar/`.
- `--probe-redacted` and `--verify-live-compare` emit only schema/validation status and window durations, never personal quota percentages or account identifiers.
- `--render-preview <dir> [--fallback-logos]` uses strictly synthetic demo data and never reads live CLIs or user history.

## License

MIT — see [LICENSE](LICENSE).
