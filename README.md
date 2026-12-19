# Stasis

**A smarter battery icon for your MacBook.** Monitor power metrics, manage charge limits, top up on demand, and extend your battery's lifespan from the menu bar.

<p align="center">
  <a href="https://github.com/DanielMoussa07/stasis/releases/latest/download/Stasis.dmg"><img src="assets/images/download-button.svg" alt="Download for Mac" width="300"></a>
</p>

<p align="center">Free. For Macs with an Apple chip (M1 or newer) on macOS 14.8 to 27.<br>Not sure? Open the Apple menu and choose <b>About This Mac</b>.</p>

## Install

1. **Download** Stasis with the button above, open the file, and drag **Stasis** into **Applications**.
2. **Open Stasis** from Applications. macOS shows a warning because the app isn't registered with Apple. Close the warning without moving the app to the Trash.
3. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to Stasis.
4. **Open Stasis again** and enter your Mac password when asked. Stasis needs it once per version to control charging.
5. In Stasis, go to **Settings → Charging** and turn on **Manage charging**.

Stuck? See [installation help](#installation-help).

![Stasis Menu Bar](assets/images/FullApp.jpg)

---

## What this fork adds

> ***A fork of [DinanathDash/Stasis](https://github.com/DinanathDash/Stasis), itself a fork of [srimanachanta/Stasis](https://github.com/srimanachanta/Stasis), with charge control that works on macOS 27.***

macOS 27 removed the SMC charge controls that Stasis and similar apps relied on. This fork drives the charge limit through Apple's own PowerUI charge-limit client instead, so "limit at 80%, top up when I need to" works again.

- **Top Up on macOS 27** (Charge Limit Override): temporarily lifts the firmware limit with Apple's `temporarilyDisableMCL`, then puts the limit back on cancel, unplug, a 12 hour cap, or helper restart.
- **Top Up on Next Plug-in:** while unplugged, ask for the limit to be bypassed the next time you plug in. It starts a couple of seconds after the adapter is detected.
- **Force Discharge on macOS 27:** switch the adapter off while plugged in, so the Mac runs from the battery.
- **Charge limit slider in the menu bar dropdown**, snapping to the firmware steps on macOS 27 (80, 85, 90, 95, 100%).
- **Charge bar with a limit marker** under the battery percentage.
- **Low Power Mode toggle** in the dropdown. The one-time helper approval covers it, so there is no admin prompt each time.
- **Reorderable, hideable menu sections and rows** (Settings → Dashboard).
- **Idle power source hidden** in the power-flow diagram.
- **Toggles reset on unplug:** Top Up, Top-up to Limit and Pause no longer look active after you unplug.
- **Touch ID helper install:** one password or Touch ID prompt installs the helper; no Login Items approval. The helper only accepts the exact app build it was installed for.

See [CHANGELOG.md](CHANGELOG.md) for each version.

## What macOS 27 can and can't do

| Feature | macOS 14.8 – 26 | macOS 27 |
| :--- | :--- | :--- |
| Charge limit | 50–100%, any value | 80, 85, 90, 95, 100% only |
| Top Up / Charge Limit Override | Yes | Yes |
| Top Up on Next Plug-in | Yes | Yes |
| Force Discharge (adapter off) | Yes | Yes |
| Pause Charging at the current level | Yes | **No.** The firmware only holds at the fixed steps. A limit above the level keeps charging, one below it runs the Mac from the battery. |
| Sailing Mode, Automatic Discharge, Calibration | Yes | Limited by the same fixed steps |
| Heat Protection | Yes | Yes |

These limits come from the private Apple API, not from this app.

---

## Highlights

- **Hardware Charge Limit** enforced by the firmware, so it stays active through sleep and power cycles.
- **Sailing Mode** *(macOS 14–26 only)*: let the battery float inside a range instead of micro-charging.
- **Automatic Discharge** *(macOS 14–26 only)*: drain down to your limit while plugged in.
- **Heat Protection:** pause charging above a temperature you choose.
- **Apple Shortcuts & Siri:** App Intents plus a `stasis://` URL scheme.
- **Apps Using Significant Energy**, **Battery Calibration**, **Notch HUD**, **MagSafe LED control**, **multi-port and accessory detection**, a **live power dashboard**, a **power-flow diagram**, and **17 languages**.
- **Helper daemon management:** inspect, reinstall or remove the privileged helper from Settings.

---

## Installation help

### Why macOS shows a warning

This fork is **not signed with an Apple Developer ID or notarized**, so macOS blocks it the first time you open it. The **Open Anyway** button only appears after you have tried to open Stasis once. If you prefer Terminal, this does the same job:

```bash
xattr -cr /Applications/Stasis.app
```

### Why it asks for your password

Stasis installs a small background helper (a root launch daemon) that controls charging. The prompt appears again the first time you open a new version, because the helper only talks to the exact app build it was installed for.

You can use a fingerprint instead if Touch ID for `sudo` is on. To turn it on: `sudo sh -c 'echo "auth       sufficient     pam_tid.so" > /etc/pam.d/sudo_local'`.

### If the helper won't start

Open **Settings → General** and use the helper button to reinstall it, or click **Enable Helper** in the alert Stasis shows when it can't reach the helper.

### Updates

The in-app updater points at this repository and only offers builds signed for this fork. Until a signed update feed exists, download new versions with the button at the top of this page and drag them into Applications again.

### Uninstall

Remove the helper from **Settings → General** (one more prompt), quit the app, and delete `/Applications/Stasis.app`. To remove it by hand: `sudo launchctl bootout system/com.dinanathdash.stasis.charging-helper; sudo rm -rf /Library/LaunchDaemons/com.dinanathdash.stasis.charging-helper.plist /Library/PrivilegedHelperTools/com.dinanathdash.stasis.charging-helper.d`.

---

## Key Features & Automations

### 1. Apple Shortcuts & Siri Integration
Stasis registers native App Intents and Siri Shortcuts (Note: Sailing Mode limits snap to the fixed 5% steps on macOS 27, and battery calibration is not available there):
- **`Get Battery Status`**: Retrieve real-time battery percentage, charging state, wattage, voltage, amperage, temperature, and health metrics.
- **`Set Charge Limit`**: Programmatically change the hardware charge limit (50%–100%). On macOS 27 the value snaps down to 80, 85, 90, 95 or 100 and the confirmation says which one was stored.
- **`Toggle Top-Up to 100%`**: Enable or disable Charge Limit Override to temporarily charge to 100%.
- **`Toggle Sailing Mode`** & **`Set Sailing Mode Limit`**: Enable/disable Sailing Mode and set float thresholds.
- **`Toggle Force Discharge`**: Run your MacBook on battery power while plugged in.
- **`Start / Cancel Battery Calibration`**: Initiate or stop an automated calibration cycle.
- **`Toggle Heat Protection`** & **`Set Heat Protection Temperature`**: Manage thermal limits.
- **`Open Dashboard`**: Open the menu bar dropdown or Settings window programmatically.

### 2. Apps Using Significant Energy
Stasis monitors running macOS applications in real-time to identify high-energy consumers:
- Displayed directly in the menu bar popover dashboard for immediate visibility.
- Toggleable in **Settings → Dashboard → Status** (`Apps using significant energy`).

### 3. Battery Calibration Service
Over time, battery gauge readings can drift. Stasis includes an interactive Battery Calibration Service:
- Guided cycle: **Discharge to 15% → Recharge to 100% → Rest at 100%**.
- Interactive system notifications guide you when to plug in or disconnect power.
- Managed from **Settings → Calibration**.

### 4. Dynamic Island Notch HUD
For MacBooks with a hardware camera notch (or simulated notch):
- Displays elegant, animated status pills for charging state changes, charge limit notifications, and power alerts.
- Uses `TopWindowElevator` to ensure notifications remain visible above full-screen apps, menu bars, and lock screens.

### 5. Multi-Port Detection & Precision Power
- Identifies connected power accessories (MagSafe 3, USB-C Power Delivery, USB Hubs, and external displays) with custom iconography.
- Enable **Two-Decimal Power Precision** in **Settings → Dashboard** for 0.01W / 0.01A accuracy.

### 6. Helper Daemon Management
- Stasis uses a lightweight privileged helper daemon (`com.dinanathdash.stasis.charging-helper`) to communicate securely with the Apple Silicon SMC.
- Inspect daemon status, reinstall, or uninstall the daemon directly from **Settings → General**.

---

## Automation, Shortcuts & CLI (`stasis://`)

Stasis supports universal automation via custom URL schemes (`stasis://...`) and shell commands. This allows reliable integration with **Apple Shortcuts** (via the built-in **Open URL** action), **Terminal scripts**, **Raycast**, and **Alfred**—working across all builds (including GitHub releases) without requiring an Apple Developer Account.

For step-by-step Apple Shortcuts setup, CLI examples, and the full command table (`stasis://charge-limit?value=80`, `stasis://topup`, `stasis://sailing`, etc.), see the **[Stasis Automation & Apple Shortcuts Guide](SHORTCUTS_AND_AUTOMATION.md)** or check the in-app **Settings → Shortcuts & Help** tab.

---

## Documentation & Wiki

See **[SHORTCUTS_AND_AUTOMATION.md](SHORTCUTS_AND_AUTOMATION.md)** for automation, and the [upstream wiki](https://github.com/DinanathDash/Stasis/wiki) for general guides (it describes the upstream build).

---

## Building from Source

```bash
git clone https://github.com/DanielMoussa07/stasis.git
cd stasis
open stasis.xcodeproj
```

- Requires macOS 15.7+ and Xcode with Swift 6+ support.
- Dependencies resolve automatically via Swift Package Manager.
- To test local builds with automatic replacement of `/Applications/Stasis.app`, use our developer build script:
  ```bash
  ./build_and_install.sh
  ```

---

## Contributing

PRs are welcome! Please review our **[Contributing Guide](CONTRIBUTING.md)** and open an issue first for large changes or feature discussions.

---

## Acknowledgments

This fork combines work from several Stasis forks. All are GPL-3.0.

- [DinanathDash/Stasis](https://github.com/DinanathDash/Stasis): the base this fork builds on, including the macOS 27 native charge-limit backend.
- [avcolgate/Stasis](https://github.com/avcolgate/Stasis): the charge bar with a charge-limit marker.
- [Xu-Zhangsheng/Stasis](https://github.com/Xu-Zhangsheng/Stasis): the idea of a customizable, reorderable menu dashboard and a charge-limit slider in the menu.
- [srimanachanta/Stasis](https://github.com/srimanachanta/Stasis): the original project.

Added here: Top Up on macOS 27 through Apple's `temporarilyDisableMCL` API, the menu charge-limit slider for macOS 27's 80-100% range, and hiding the idle adapter in the power-flow diagram.


- [SMCKit](https://github.com/srimanachanta/SMCKit) — SMC access library
- [AsahiLinux](https://asahilinux.org/) — SMC key reverse engineering
- [Battery-Toolkit](https://github.com/mhaeuser/Battery-Toolkit) — SMC key documentation
- [Sparkle](https://sparkle-project.org/) — Secure and reliable software updates
- [Defaults](https://github.com/sindresorhus/Defaults) — Strongly-typed UserDefaults

---

## License

Stasis is free software under the [GNU GPL v3.0](LICENSE). Third-party components and their notices are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This fork is a modified version of [DinanathDash/Stasis](https://github.com/DinanathDash/Stasis), which is itself based on [srimanachanta/Stasis](https://github.com/srimanachanta/Stasis). It was modified from 2026-10-05 onward by Daniel Moussa; the changes are listed with dates in [CHANGELOG.md](CHANGELOG.md) and in the git history. Changes in this fork: Copyright (C) 2026 Daniel Moussa. All earlier code remains copyrighted by its original authors.

The complete corresponding source for every released binary is this repository at the matching version tag (each release also includes a source archive).
