<div align="center">

# OmaLink

**macOS Continuity & Phone Bridge for Omarchy 4.6+ — Android & iPhone**

[![Omarchy 4.6+](https://img.shields.io/badge/Omarchy-4.6%2B-89b4fa?style=flat-square&logo=linux&logoColor=white)](https://omarchy.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-a6e3a1?style=flat-square)](LICENSE)
[![CI](https://img.shields.io/github/actions/workflow/status/standard-librarian/omarchy-omalink/ci.yml?branch=main&style=flat-square&label=CI)](.github/workflows/ci.yml)
[![Android & iPhone](https://img.shields.io/badge/Devices-Android%20%26%20iPhone-cba6f7?style=flat-square)]()

*Drag files straight onto your Omarchy bar to beam them to your phone. Reply to SMS, WhatsApp, and Signal inline. Sync clipboards, ring lost phones, and browse phone storage over SFTP — all native to your theme.*

![OmaLink Preview](assets/preview.png)

</div>

---

## Install

Two commands — zero config files to hand-edit:

```bash
omarchy plugin add https://github.com/standard-librarian/omarchy-omalink.git
omarchy plugin enable standard-librarian.omalink
```

Works with both **Android** and **iPhone / iPad** via **KDE Connect** or **Valent** (plus **LocalSend** fallback for instant drag-and-drop file sharing).

---

## Features

- **Drag-to-Bar File Drop** — Grab any file from your file manager or desktop and drop it directly onto the OmaLink bar icon (or the panel drop zone). The bar chip lights up in your theme's accent color and beams the file immediately.
- **Inline SMS, WhatsApp & Signal Replies** — Read live phone notifications inside the Omarchy popup card and reply inline with a native `TextField` — no phone pickup required.
- **2-Way Clipboard Sync & Active URL Handoff** — Push your Wayland clipboard (`wl-paste`) or active link straight to your phone in one click or via IPC.
- **Find My Phone (Ring)** — Trigger a full-volume ring on your phone even when it's hiding under the couch.
- **1-Click SFTP Storage Browse** — Mount your phone's filesystem over SFTP and open it straight in your default file manager.
- **In-Panel Pairing Drawer** — Discover nearby Android & iPhone devices on your Wi-Fi, pair or accept incoming pairing requests in one click, and switch seamlessly between multiple devices.
- **Theme-Native & Battery-Aware** — Adapts automatically to every Omarchy theme (`Commons.Color.*`, `Style.*`, `BorderSurface`), supports both horizontal and vertical bars, honors `Style.reduceMotion`, tints low battery (`<= 15%`) in your theme's urgent color, and runs event-driven DBus monitoring for near-zero idle CPU.

---

## IPC Commands

Bind any OmaLink action to a Hyprland keybind or call it from the terminal via `omarchy-shell`:

```bash
qs ipc call standard-librarian.omalink refresh
qs ipc call standard-librarian.omalink sendClipboard
qs ipc call standard-librarian.omalink sendUrl "https://omarchy.org"
qs ipc call standard-librarian.omalink sendFile "/path/to/photo.png"
qs ipc call standard-librarian.omalink ring
```

---

## Configuration Schema

Configure OmaLink visually in Omarchy Bar Settings or inline in `~/.config/omarchy/shell.json`:

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `showBatteryPercent` | `boolean` | `true` | Display the connected phone's battery percentage next to the bar icon. |
| `autoSyncClipboard` | `boolean` | `true` | Allow automatic bidirectional clipboard syncing when supported by KDE Connect or Valent. |
| `showNotifications` | `boolean` | `true` | Show the unread notification badge on the bar and the live notification feed with inline quick-reply inside the panel. |

---

## Phone Setup (Android & iPhone)

1. **Install a backend on Omarchy** (pick one):
   - **KDE Connect** *(recommended, Android & iPhone)*:
     ```bash
     sudo pacman -S kdeconnect wl-clipboard
     ```
   - **Valent** *(GTK/Wayland-native KDE Connect protocol implementation)*:
     ```bash
     yay -S valent
     ```
   - **Optional extras**:
     - `localsend` — automatic fallback for file drops when no phone is paired
     - `zenity` or `kdialog` — native file picker for the *Send File* button
     - `sshfs` — required by KDE Connect / Valent for SFTP browsing

2. **Install the companion app on your phone**:
   - **Android**: Install **KDE Connect** from Google Play or F-Droid.
   - **iPhone / iPad**: Install **KDE Connect** from the Apple App Store.

3. **Pair**: Put both devices on the same Wi-Fi, click the OmaLink bar icon, open **Pair Device**, and click **Pair** (or **Accept**).

---

## Development & Validation

Run the full validation & Python unit test suite:

```bash
bash tests/validate.sh
```

This checks:
- Official `omarchy-plugin-validate` manifest & symlink checks
- `manifest.json` schema and `defaults` ↔ `schema` parity
- Qt 6.12 QML hygiene (`Commons.Color.*` enforcement and dual `qs.Commons` imports)
- Python 3 stdlib syntax & `unittest` coverage for KDE Connect / Valent parsing, notifications, URLs, and backend detection

---

## Removal

```bash
omarchy plugin disable standard-librarian.omalink
omarchy plugin remove standard-librarian.omalink
```

---

## License

MIT © 2026 [Medhat Mohammed (standard-librarian)](LICENSE)
