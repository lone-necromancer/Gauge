# Gauge

A menu bar activity monitor for macOS that shows **which apps use your CPU and GPU**, and lets you act on them.

[![CI](https://github.com/lone-necromancer/Gauge/actions/workflows/ci.yml/badge.svg)](https://github.com/lone-necromancer/Gauge/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/lone-necromancer/Gauge)](https://github.com/lone-necromancer/Gauge/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-lightgrey)

## Install

Gauge needs **macOS 13 Ventura or later**, on Apple Silicon or Intel.

### Download (easiest)

1. Download **Gauge.zip** from the [latest release](https://github.com/lone-necromancer/Gauge/releases/latest).
2. Unzip it and drag **Gauge.app** into **Applications**.
3. Gauge isn't notarized by Apple yet, so the first time, **right-click Gauge.app › Open › Open**. If macOS still refuses, run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Gauge.app
   ```

Or in one line from Terminal:

```bash
curl -fsSL -o /tmp/Gauge.zip https://github.com/lone-necromancer/Gauge/releases/latest/download/Gauge.zip && ditto -x -k /tmp/Gauge.zip /Applications && xattr -dr com.apple.quarantine /Applications/Gauge.app && open /Applications/Gauge.app
```

Every CI run also attaches a fresh **Gauge-app** build to its workflow run page (Actions tab).

### Build from source

You need Xcode 14 or later installed (the Command Line Tools alone can't build SwiftUI apps).

```bash
git clone https://github.com/lone-necromancer/Gauge.git
cd Gauge
scripts/build_app.sh
open build/Gauge.app
```

## How to use it

- Gauge lives in the **menu bar** (no Dock icon) and shows live CPU and GPU there. Click it for the top apps; click an app or **Dashboard** for everything.
- In the dashboard, **select an app** to see its processes, history and controls. Right-click a row for quick actions.
- **Optimize** (dashboard or menu bar) suggests stale processes to end. You tick what to end and confirm; nothing happens before that.
- **Float** keeps the dashboard above other apps; **HUD** shows a small always-on-top stats panel.
- The first time you load a browser's tabs, macOS asks whether Gauge may control that browser. The first memory limit asks to send notifications.

## What it shows

- **Per-app CPU and GPU**, with every helper process folded into its app (Chrome's 90 helpers count as one "Google Chrome" row)
- **Process count, memory footprint, threads, disk I/O and estimated power** per app
- **Process roles** inside browsers and Electron apps: tab renderer, extension, GPU, network, utility (audio, video capture, …)
- **System overview**: CPU (user/system), per-core load, GPU utilization and GPU memory, memory used/compressed/swap with pressure status, network up/down, thermal state, battery, load average
- **Charts**: about 3 minutes of history for everything, a stacked "who is using the CPU" chart of the top 5 apps, and per-app CPU/GPU/memory history. Hover any chart for exact values.

## What it can change

| Action | How |
|---|---|
| Quit / Force Quit an app | `NSRunningApplication.terminate`, else SIGTERM / SIGKILL |
| End / force-kill a single process | SIGTERM / SIGKILL (for example one Chrome renderer) |
| Suspend / resume an app or process | SIGSTOP / SIGCONT. It uses no CPU or GPU while frozen. Its memory stays allocated: macOS compresses it first when memory runs low, but only quitting or ending processes frees it |
| **Limit CPU** to a percentage | duty-cycles the app with SIGSTOP/SIGCONT every 100 ms. GPU work drops too, since a stopped process can't submit any |
| **Memory limit** per app | macOS can't hard-cap another app's memory, so Gauge checks every refresh and, when the app goes over, notifies you, ends its largest helper process (e.g. the heaviest tab), suspends it or quits it. Rules are saved per app |
| End largest process | frees memory now: ends the helper using the most memory, while the app keeps running |
| **Optimize** | finds leftover helpers of apps that quit or crashed, runaway processes, idle heavy tabs, suspended processes and idle apps with no windows. You review and confirm before anything is ended |
| **Background priority** | Darwin background policy (`taskpolicy -b`): efficiency cores, throttled disk and network I/O |
| **Close browser tabs/windows** | Apple Events for Chrome, Brave, Edge, Arc, Vivaldi, Opera and Safari. Lists tabs by title and URL, then focuses or closes the one you pick |

Gauge only changes processes owned by your user. System daemons are read-only, and WindowServer, launchd, loginwindow and similar processes are protected.

> **Tabs and processes:** Chromium doesn't expose which renderer process hosts which tab. The process list ranks renderers by CPU, GPU and memory, and ending one crashes the tabs it hosts ("Aw, Snap!"). To close a specific tab by name, use the Tabs list.

## Calm numbers, low overhead

- Lists show smoothed values (exponential moving average); charts show the raw samples.
- Rows change position at most every 5 seconds, and never while the pointer is over the list.
- Gauge itself uses about 1% CPU with only the menu bar visible and about 4% with the dashboard open. Measure it with `scripts/profile.sh`. It refreshes more slowly when none of its windows are on screen.

## Development

```bash
swift build                              # debug build
swift test                               # unit tests
scripts/build_app.sh                     # build/Gauge.app
UNIVERSAL=1 ZIP=1 scripts/build_app.sh   # Apple Silicon + Intel, plus build/Gauge.zip
scripts/profile.sh                       # Gauge's own CPU use per view
```

`Gauge --snapshot <dir>` renders the dashboard, app detail, popover and HUD to PNGs in light and dark mode, then exits.

The unit tests cover process-role parsing, app grouping, the list ordering and smoothing helpers, the Optimize rules, memory limits, the CPU limiter, and signals sent to real throwaway processes (`sleep`, `yes`).

**CI** (`.github/workflows/ci.yml`) builds and tests every pull request when it's opened or updated, and on every push to `main`. It posts a test report on the PR (totals, per-suite breakdown, failures with messages, slowest tests) as a single comment that's updated on each run, and shows the same report on the run's summary page. `scripts/test_report.py build/test.log` produces it locally.

**Releases** (`.github/workflows/release.yml`) come only from `main`: every push to `main` (every merged PR) tests, builds a universal `Gauge.zip`, tags the commit and publishes it on the Releases page. Nothing else (tags, other branches, pull requests, manual runs) triggers a release.

| In the merge commit message | Next version (from v0.1.3) |
|---|---|
| nothing | v0.1.4 |
| `[minor]` | v0.2.0 |
| `[major]` | v1.0.0 |
| `[skip release]` | no release |

`scripts/next_version.sh` prints what the next version would be.

### Contributing

Contributions are welcome! See [CONTRIBUTING.md](CONTRIBUTING.md). In short: open a pull request against `main`; it's merged once a maintainer approves it and CI (build and all unit tests) passes. Report security issues privately ([SECURITY.md](SECURITY.md)).

## How the data is read

| Metric | Source |
|---|---|
| Per-process CPU, memory, disk, energy | `proc_pid_rusage` (`RUSAGE_INFO_V6`) |
| Per-process GPU | IORegistry: `accumulatedGPUTime` for each `AGXDeviceUserClient` under `IOAccelerator`, the same counter Activity Monitor uses |
| GPU utilization | `IOAccelerator` › `PerformanceStatistics` › `Device Utilization %` |
| App grouping | `responsibility_get_pid_responsible_for_pid` plus the enclosing `.app` bundle |
| Process role | the helper's `--type=` command-line flag (`KERN_PROCARGS2`) |
| System CPU, memory, network | `host_processor_info`, `host_statistics64`, `NET_RT_IFLIST2` |

## Layout

```
Sources/Gauge/
  App/        entry point, menu bar label, app delegate, snapshot and profile modes
  Sampling/   process, GPU and system samplers; Collector groups processes into apps
  Control/    signals and priority, CPU limiter, memory limits, Optimize, browser tabs
  Store/      Monitor: the observable state and history the UI reads
  UI/         dashboard, app detail, Optimize sheet, menu bar popover, HUD, charts
Sources/CLibproc/   C shim that exposes libproc to Swift
Tests/GaugeTests/   unit tests
```

## License

[MIT](LICENSE). Free to use, change and share. Provided as is, with no warranty: the authors aren't liable for anything that happens from using it, including processes you end with it.
