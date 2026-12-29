# BleedBar

**Experimental `v0.1.1`** — a tiny, fast, native macOS menu bar quota monitor for **Codex** and **Antigravity (AG)** only.

- No Electron, no WebView, no background helper daemons, no telemetry, no credential extraction.
- Strictly **Codex** and **Antigravity Gemini** (`3p-*` buckets are ignored; no Claude/Anthropic support).
- Default compact menu bar: provider icon + lowest remaining window + live UTC reset countdown, side by side.
- Click a provider to inspect exact short/weekly windows and local reset times, reorder or remove/re-add providers, switch `Compact` / `Both` / `Custom` fields, choose local custom avatars or optional local T3 chibi sprites, and adjust refresh interval (`1m` / `2m` / `5m`).
- **Opt-in weekly pace chart** (off by default; enable in Settings): records bounded local weekly remaining snapshots (`~/Library/Application Support/BleedBar/history.json`, capped at 512 samples/provider, segmented by reset timestamp, zero account identity or telemetry). Draws observed points with a linear even-pace guide and only shows a dashed exhaustion projection when at least **4 contiguous samples** span **≥30 minutes** (after any >6h gap or reset) with **≥0.5%** observed decline. Otherwise shows *"Collecting usage history"* or *"No measurable weekly burn."* Projections are rough estimates at recent pace — not task-level or token-causal forecasts.

## Install (Homebrew)

Apple Silicon (`arm64`), macOS 15+ (Sequoia):

```sh
brew install --cask wanony/tap/bleedbar
```

> **Gatekeeper note:** `v0.1.1` releases are **ad-hoc signed** (not Apple-notarized). If macOS blocks the first launch, open **System Settings → Privacy & Security → Open Anyway**, or build locally from source below. Do not disable Gatekeeper globally.

## Requirements

- macOS 15+ on Apple Silicon (`arm64`).
- Installed and signed-in official CLIs (read-only observation only):
  - **Codex:** `codex` CLI (`codex app-server --listen stdio://` JSON-RPC `account/rateLimits/read`)
  - **Antigravity:** `agy` CLI (`agy usage --json`)

BleedBar resolves both CLIs in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, and `PATH`. Subprocesses run on demand with strict timeouts and are reaped immediately after each read.

## Icons & Non-Affiliation

BleedBar is an **unofficial** personal utility not affiliated with or endorsed by OpenAI or Google.

- No third-party trademarks, mascot sprites, or personal avatars are bundled in this repository or release archive.
- At runtime, BleedBar loads official app icons dynamically from locally installed `Codex`/`ChatGPT` (`com.openai.codex`) and `Antigravity` (`com.google.antigravity`) bundles via `NSWorkspace` / `Contents/Resources/` when present (matching Dark/Light mode), falling back to minimal monochrome template badges otherwise.
- Optional **Custom** avatars copy and resize a user-selected local image to `~/Library/Application Support/BleedBar/avatars/`.
- Optional **Chibi** avatars load frame 0 at runtime from a local T3 theme directory if present on your Mac.

## Architecture

- **`packages/core` (`bleedbar.core`)**: pure Blood `0.0.24` library (`caps: []`) handling JSON validation (UTF-8, duplicate-key rejection), AG `gemini-*` filtering & alias dedupe, Codex `usedPercent` conversion & PII stripping, UTC reset countdowns, staleness/reset-boundary policy, exponential refresh backoff, and preference sanitization.
- **`packages/cabi` (`bleedbar.cabi`)**: thin C11 `@export` staticlib (`libbleedbar_core.a`).
- **`macos/`**: native Swift + AppKit bridge linking only Apple system frameworks (`AppKit`, `Foundation`, `CoreGraphics`, `UniformTypeIdentifiers`) and `libbleedbar_core.a`. Renders the menu bar strip into a cached 2× Retina `NSImage` with zero child views on `NSStatusBarButton` (avoiding AppKit `_updateReplicants` redraw loops).
- **Why not Blood `pkg/ui`?** Blood `0.0.24` `pkg/ui` provides GPU-rendered windows/panels and does not expose `NSStatusBar`, `NSStatusItem`, or `NSPopover`.

## Measured Footprint (macOS 27.3, arm64)

Measured locally on the same Mac. `BleedBar.app` measurements are from the final `v0.1.0` release build (`880 KB`). `CodexBar.app` numbers are from an earlier idle observation on the same machine (`CodexBar.app` was no longer running during the final BleedBar re-run).

| Metric | BleedBar (`v0.1.0` baseline) | CodexBar (`/Applications`) |
|---|---:|---:|
| App bundle disk size | **880 KB** | 205 MB (210,348 KB) |
| Cold launch to menu bar ready (median of 3) | **92.8 ms** (88.6–111.9 ms) | not measured |
| Cold launch to first live render (median of 3) | **2,400.9 ms** (2,313–2,595 ms)* | not measured |
| Physical footprint (`footprint`) | **14 MB** | 103 MB |
| Process-tree RSS (idle) | 37.0 MB (37,936 KB) | 21.9 MB (22,416 KB)† |
| Idle CPU over 60s window | **0.033%** (0.020 s) | 0.017% (0.010 s) |
| Lingering child/helper processes | **0** | 0 |

\* First live render is dominated by `agy usage --json` (~2.1–2.9 s) and `codex app-server` (~0.6–0.9 s).  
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
./scripts/package_release.sh 0.1.1
```

## Privacy

- All provider reads are local and read-only. Account IDs, credit balances, response text, group names, and banners are dropped at parse time.
- Preferences are saved atomically to `~/Library/Application Support/BleedBar/preferences.json`.
- `--probe-redacted` and `--verify-live-compare` emit only schema/validation status and window durations, never personal quota percentages or account identifiers.

## License

MIT — see [LICENSE](LICENSE).
