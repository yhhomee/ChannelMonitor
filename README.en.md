<div align="center">

<img src="docs/images/icon.png" width="96" height="96" alt="ChannelMonitor App Icon" />

# ChannelMonitor

**A lightweight, read-only, local-first macOS utility for monitoring network configuration changes and residual proxy/VPN state.**

[![Release](https://img.shields.io/github/v/release/yhhomee/ChannelMonitor)](https://github.com/yhhomee/ChannelMonitor/releases)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-007AFF?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Dependencies](https://img.shields.io/badge/dependencies-zero-2EA44F)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[简体中文](README.md) · **English**

</div>

> [!NOTE]
> **AI Development Disclosure**
> ChannelMonitor is a **personal experimental open-source project developed entirely with AI coding tools**—covering architecture design, implementation, testing, and documentation end-to-end.
> Models used across the development lifecycle: **GLM5.3** and **GLM5.3 (Claude Code)** in the earlier stages, followed by **GPT-6.3 Astra** and **Gemini 4 Neon (Orca)** in the later stages.

---

## Overview

**ChannelMonitor** is a native macOS 14+ menu bar app and CLI built with Swift, SwiftUI, and AppKit, featuring **zero third-party dependencies**. It performs read-only local inspection of system proxies, PAC settings, virtual network interfaces, routing tables, DNS configuration, and locally listening proxy ports. By comparing live state against a clean **network baseline**, it helps you quickly verify:

- Whether residual system proxy or PAC settings remain enabled after turning off a proxy or VPN;
- Whether background processes are still listening on configured local proxy ports;
- Whether unexpected virtual interfaces or virtual tunnel default routes are still active.

> [!IMPORTANT]
> **Scope & Disclaimer**: ChannelMonitor performs strictly local, read-only observation. It makes **zero outbound network requests**, never alters system network configuration, never intercepts or blocks traffic, and never inspects payloads or decrypts TLS. Findings represent technical configuration states relative to your baseline (capped at **Attention** severity) and do not constitute compliance or legal determinations.

---

## Screenshots

> All screenshots below are rendered in an isolated test harness using synthetic fixtures (RFC 5737 documentation subnet `192.0.2.x` and loopback `127.0.0.1`), containing no real host or network information. Note that the application UI is currently localized in Simplified Chinese.

| Attention Alert & Evidence | Healthy Status & Baseline Overview |
| :---: | :---: |
| ![Attention state with proxy evidence](docs/images/attention.png) | ![Healthy status and baseline summary](docs/images/status.png) |
| **Network Configuration & Baseline Diff** | **Event Timeline & Filtering** |
| ![Network configuration breakdown](docs/images/configuration.png) | ![Event timeline and filters](docs/images/timeline.png) |

---

## Key Features

- **Five-Dimensional Read-Only Collection**: Monitors proxies/PAC, interfaces, routes, DNS servers, and local listening ports via `SCDynamicStore` push notifications combined with per-collector fallback polling, using change-driven snapshot persistence to avoid redundant writes when configuration is unchanged.
- **Automatic Baseline & Diffing**: Automatically learns a clean baseline on the first healthy capture (recording pre-existing system `utun` interfaces to prevent false positives) and highlights subsequent deviations with concrete evidence and remediation guidance.
- **Native Menu Bar & Four-Tab Main Window**:
  - Five-state menu bar indicator: `Normal`, `Attention`, `Insufficient Data`, `Paused`, and `Not Monitoring`.
  - Four main views with keyboard shortcuts: **Status (`⌘1`)**, **Network Configuration (`⌘2`)**, **Event Timeline (`⌘3`)**, and **Settings (`⌘4` / `⌘,`)**.
  - Switchable sidebar vs. top navigation layout, Light / Dark / System appearance, optional Dock icon visibility toggle, selectable text copy (`⌘C`), and automatic view teardown on window close without interrupting background monitoring.
- **Event Lifecycle Controls**: Supports **Ignore Event** and **Mark as Handled** on active events to silence recurring alerts while preserving objective records; re-occurrences after recovery are logged as new events.
- **Privacy-First Local Storage**: Local SQLite database with four retention policies (`24 Hours`, `7 Days` default, `30 Days`, `Don't Keep History`), one-click history purge, and complete in-app **Factory Reset**.
- **Companion CLI (`channelmon`)**: Full-featured command-line interface for one-shot JSON snapshots, pipeline evaluation, continuous change-driven watching, and history cleanup.

---

## Installation & Build

### Option 1: Download from GitHub Releases (Recommended)

Requires **macOS 14.0 (Sonoma) or later** only—no Swift toolchain or developer tools needed:

1. Open the [GitHub Releases](https://github.com/yhhomee/ChannelMonitor/releases) page and download the latest `ChannelMonitor-<version>-<arch>.dmg` (ensure the build architecture matches your Mac; otherwise, build from source below).
2. Recommended: verify the download against the SHA-256 checksum published on the release page:
   ```bash
   shasum -a 256 ~/Downloads/ChannelMonitor-*.dmg
   ```
3. Mount the `.dmg` and drag `ChannelMonitor.app` into **Applications**.

> [!WARNING]
> **Code Signing & macOS Gatekeeper Notice**
> Release builds use **ad-hoc signing** (`codesign --sign -`) and are neither Developer ID–signed nor notarized by Apple.
> - On first launch of a downloaded `.dmg`, macOS may warn about an "unverified developer". After verifying the source and checksum, open **System Settings → Privacy & Security** and click **Open Anyway**, or consult [Apple's guide on safely opening apps](https://support.apple.com/en-us/102445).
> - Source builds compiled locally on your own Mac can be launched directly.

### Option 2: Build from Source

- **Build Requirements**: macOS 14.0+, Swift 5.9+, and macOS Command Line Tools (`xcode-select --install`); full Xcode is not required
- **External Dependencies**: None (pure Swift Package Manager + macOS system frameworks & system `sqlite3`)

Run all commands from the repository root:

```bash
# Build Release binary, assemble build/ChannelMonitor.app, and launch immediately
./Scripts/bundle-app.sh --launch
```

To build a distributable `.dmg` installer image yourself:

```bash
# Produce build/ChannelMonitor-<version>-<arch>.dmg and print its SHA-256 checksum
./Scripts/bundle-dmg.sh
```

Mount the generated `.dmg` and drag `ChannelMonitor.app` into **Applications**.

---

## Usage

### First Launch & Monitoring Controls

1. **Explicit Opt-In**: On first launch, an onboarding screen is shown. Even if an existing database is present, history reading and data collection do not begin until you explicitly click **Start Monitoring** (*开始监测*).
2. **Menu Bar & Dock**: Both the menu bar icon and Dock icon are enabled by default; the Dock icon can be hidden in **Settings**. Closing the main window does not quit the app—reopen it from the menu bar, Dock, or by launching the app again.
3. **Pause vs. Monitoring Toggle**:
   - **Pause** in the menu bar applies to the current session only; resuming records an observation gap and compares against the pre-pause snapshot.
   - **Enable Monitoring** in **Settings** persists across restarts; when turned off, collection stops while existing history remains readable and manageable.
   - Sleep/wake lifecycle wiring is implemented in code, though long-term hardware verification across macOS sleep states is still pending.

### Command-Line Interface (`channelmon`)

> The CLI currently requires building from source; the `.dmg` installer published on [GitHub Releases](https://github.com/yhhomee/ChannelMonitor/releases) includes the GUI app only.

| Command | Description |
| :--- | :--- |
| `channelmon snapshot [--pretty]` | Capture a single read-only JSON snapshot (interfaces, routes, proxies, PAC, DNS, listening ports, attribution) |
| `channelmon evaluate [--db <path>]` | Run the full pipeline (baseline → diff → event lifecycle → rules → SQLite persistence) and print a summary |
| `channelmon watch [--db <path>] [--interval <s>]` | Continuously monitor via `SCDynamicStore` push + fallback polling (change-driven snapshot persistence; `--interval 5` default; `Ctrl-C` to stop) |
| `channelmon wipe [--db <path>] [--yes]` | Purge all events, alerts, snapshots, and collection errors and run `VACUUM`, preserving the baseline |

Use `-h` or `--help` for usage. Both `--db path` and `--db=path` work. Wiping the default database requires typing `yes` in a terminal or passing `--yes` for unattended use. An explicitly selected separate database is cleared without prompting.

Try the CLI safely using an isolated temporary database:

```bash
swift run -c release channelmon snapshot --pretty
swift run -c release channelmon evaluate --db "$(mktemp -d)/events.sqlite"
```

---

## Baseline & Detection Rules

### Baseline Establishment

A baseline is established automatically on the first capture that satisfies all three conditions (incorporating any virtual interfaces already present at that time):

1. All core collectors succeed without errors;
2. A default route exists and egresses via a non-virtual interface;
3. No system proxy or PAC configuration is enabled.

Once established, newly appearing virtual interfaces block automatic baseline refresh so anomalous states cannot overwrite a clean baseline.

### Rule Table (`RuleEngine.swift`)

All alerts are capped at **Attention (`attention`)** severity:

| Rule ID | Name | Trigger Condition | Affects Overall Status |
| :--- | :--- | :--- | :---: |
| `R-P0-101` | System Proxy Enabled | Global/service proxy or PAC enabled while baseline is off | Yes |
| `R-P0-102` | Residual Proxy Configuration | Explicit local proxy endpoint configured, but no process is listening on that port | Yes |
| `R-P0-103` | Proxy Service Still Running | Explicit local proxy endpoint configured and a listener is active (owner may be unknown) | Yes |
| `R-P0-104` | Default Route via Virtual Interface | Default route egresses through a virtual interface differing from baseline | Yes |
| `R-P0-105` | New Virtual Interface | Active virtual interface not present in baseline | Yes |
| `R-P0-106` | PAC Configuration Enabled | PAC URL or auto-discovery (WPAD) enabled | Yes |
| `R-P0-107` | DNS Configuration Changed | Current DNS server set differs from baseline (informational) | **No** |

> Port listening checks match strictly against explicit loopback/local endpoints by address, address family, and port. Remote proxy hosts or unconfirmed hostnames are displayed as configuration only—ChannelMonitor **never performs DNS resolution or active probing**.

---

## Privacy, Storage & Uninstallation

### Privacy Design

- **100% Local Execution**: All collection, evaluation, and storage happen strictly on-device; the codebase makes zero outbound network requests.
- **Data Minimization**: Never reads traffic payloads, file contents, or Keychain credentials, and does not actively collect network interface MAC addresses; listening port attribution uses `lsof`, `netstat`, and `proc_pidpath` to read process name, PID, and executable path only—never command-line arguments or environment variables.
- **PAC URLs** retain the scheme, host, port and path. User information, queries and fragments are removed and marked `[redacted]` before new snapshots are stored. Check paths for secrets before sharing. Existing history is not rewritten.
- **Hardened Permissions**: Local database directory uses `0700` permissions and database files use `0600`.

### Storage & Retention

- **Default Database Path**: `~/Library/Application Support/ChannelMonitor/events.sqlite`
- **Overrides**: `--db <path>` for CLI commands; `CHANNELMON_DB_PATH` environment variable for isolated app testing/debugging.
- **Retention Policies**:

| Policy | Cleanup Behavior |
| :--- | :--- |
| **24 Hours** / **7 Days (Default)** / **30 Days** | Prunes ended events and resolved alerts by end/recovery timestamp; retains up to 500 snapshots by capture time; active events and unresolved alerts are never expired by age. |
| **Don't Keep History** | Keeps only the latest snapshot, active events, unresolved alerts, and the network baseline (still backed by local SQLite). |

> Maintenance runs at launch, hourly, and on write cycles. Shortening retention or deleting all history requires explicit confirmation. Standalone CLI runs default to the 7-day policy; pass `--db` if you want to isolate CLI runs from the app's retention settings.

### Complete Removal & Uninstallation

Deleting `ChannelMonitor.app` alone preserves local history and preferences. To remove all local data cleanly:

1. Quit any running `channelmon` CLI processes or other app instances;
2. Open **Settings → Local History → Data Management** (*设置 → 本地历史 → 数据管理*), verify the active database path, and choose **Factory Reset** (*恢复出厂设置*)—this irreversibly deletes the database, network baseline, and app preferences;
3. Quit the app and move `ChannelMonitor.app` to Trash.

---

## Architecture & Testing

### Layered Architecture

```mermaid
flowchart LR
    UI["ChannelMonitorApp<br/>(Menu Bar + SwiftUI Window)"] --> Session["MonitorSession & Pipeline<br/>(SCDynamicStore + Cadence Scheduler)"]
    CLI["channelmon<br/>(CLI Tool)"] --> Session
    Session --> Engine["ChannelMonitorCore / Engine<br/>(Baseline · Diff · Event · Rule)"]
    Engine --> Collectors["Collectors & Parsers<br/>(Proxy · Interface · Route · DNS · Port)"]
    Engine --> Store["SQLiteEventStore<br/>(System sqlite3 · Serialized · Retention)"]
```

### Repository Structure

```text
ChannelMonitor/
├── Package.swift                      # SwiftPM manifest (macOS 14+, Swift 5.9+, zero dependencies)
├── Assets/
│   └── ChannelMonitor.icns            # macOS application icon bundle
├── Sources/
│   ├── ChannelMonitorCore/            # UI-free core library (Collectors / Engine / Store / Support)
│   ├── ChannelMonitorApp/             # Menu bar, AppModel, and AppKit-hosted SwiftUI main window
│   └── channelmon/                    # CLI executable target
├── Tests/
│   ├── ChannelMonitorTests/           # Core parser, engine, store, and presentation assertions
│   ├── AppLifecycleTests.swift        # App lifecycle and state management tests
│   ├── WindowReview.swift             # Mock-data window preview renderer & open/close benchmark
│   └── CheckLaunch.swift              # Isolated launch, Dock policy, and window probe
├── Scripts/
│   ├── bundle-app.sh                  # Release build, .app bundle assembly, and ad-hoc signing
│   ├── bundle-dmg.sh                  # Build and verify .dmg installer image
│   ├── verify.sh                      # One-command isolated regression suite
│   ├── test-cli.sh                    # CLI arguments and isolated wipe tests
│   ├── test-app-model.sh              # App model tests, preview generation, and perf benchmark
│   ├── smoke-app.sh                   # Isolated temporary app/DB smoke test
│   └── render-icon.swift              # Programmatic renderer for all 10 macOS icon sizes
└── docs/images/                       # Sanitized screenshots and icon assets for README
```

- **Non-Sandboxed**: App Sandbox is intentionally disabled because collecting local network state requires invoking system utilities (`lsof`, `netstat`) and reading system configuration.

### Running Tests & Verification

```bash
# 1. Run core assertion suite
swift run channelmon-tests

# 2. Run app model and window tests (uses isolated preference domain & temp DB)
./Scripts/test-app-model.sh

# 3. Run full isolated regression suite (core assertions + app model + previews + 30s smoke sample)
# Requires a macOS GUI session and python3; leaves system proxy/routes and any live app untouched
./Scripts/verify.sh

# 4. Generate mock-data UI previews (output to build/preview/)
./Scripts/test-app-model.sh --preview

# 5. Run isolated Release window performance benchmark (desktop must be unlocked; 32 active events, 20 open/close cycles)
./Scripts/test-app-model.sh --performance
```

Regenerating the application icon:

```bash
swift Scripts/render-icon.swift build/ChannelMonitor.iconset
iconutil -c icns -o Assets/ChannelMonitor.icns build/ChannelMonitor.iconset
./Scripts/bundle-app.sh
```

---

## Known Limitations

1. **Router-Level Proxies / VPNs**: Transparent proxies or VPNs deployed on a router appear as ordinary LAN routing to macOS and cannot be detected locally.
2. **No Packet or Protocol Inspection**: Because ChannelMonitor never captures packets or decrypts TLS, it cannot distinguish protocol intent or inspect destinations inside an encrypted tunnel.
3. **Process Ownership Boundaries**: Without root privileges, `lsof` cannot inspect listening sockets owned by other users; such listeners are honestly reported as having unconfirmed ownership.
4. **Degraded Collection Transparency**: If macOS permissions, OS differences, or system API issues cause repeated core collector failures, overall status degrades to **Insufficient Data** rather than falsely reporting **Normal**.
5. **Not a Legal or Compliance Verdict Tool**: Local configuration telemetry cannot establish service licensing, organizational authorization, or legal responsibility, and the tool never probes external websites to test reachability.

---

## License

Released under the [MIT License](LICENSE).
