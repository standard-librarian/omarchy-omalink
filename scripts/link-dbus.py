#!/usr/bin/env python3
"""OmaLink DBus & CLI bridge for Omarchy 4.6+.

Supports KDE Connect (org.kde.kdeconnect) and Valent (ca.andyholmes.Valent)
on Linux/Wayland, with optional LocalSend fallback for file sharing and
wl-paste / hyprctl integration for clipboard & active URL handoff.

Standard library only — zero third-party Python dependencies.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from datetime import datetime
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple
from urllib.parse import unquote, urlparse

KDECONNECT_BUS = "org.kde.kdeconnect"
KDECONNECT_DAEMON_PATH = "/modules/kdeconnect"
VALENT_BUS = "ca.andyholmes.Valent"
VALENT_ROOT_PATH = "/ca/andyholmes/Valent"

URL_PATTERN = re.compile(r"https?://[^\s<>\"'`]+", re.IGNORECASE)
KDE_DEVICE_LINE_RE = re.compile(
    r"^\s*-\s+(?P<name>.+?):\s+(?P<id>[A-Za-z0-9._-]+)\s+\((?P<flags>[^)]*)\)\s*$"
)
VALENT_OBJECT_PATH_RE = re.compile(r"'(/ca/andyholmes/Valent/device/[A-Za-z0-9_]+)'")


# ---------------------------------------------------------------------------
# Pure parsing & normalization helpers (covered by unit tests)
# ---------------------------------------------------------------------------


def parse_bool(value: Any, default: bool = False) -> bool:
    """Convert DBus/CLI truthy tokens into a clean Python bool."""
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return bool(value)
    text = str(value or "").strip().lower()
    if text in ("true", "1", "yes", "on"):
        return True
    if text in ("false", "0", "no", "off"):
        return False
    return default


def normalize_battery(level: Any, charging: Any = False) -> Tuple[int, bool]:
    """Normalize battery level into -1 (unknown) or 0..100 and charging bool."""
    try:
        numeric = int(round(float(level)))
    except (TypeError, ValueError):
        numeric = -1

    if numeric < 0:
        clamped = -1
    else:
        clamped = max(0, min(100, numeric))

    return clamped, parse_bool(charging, default=False)


def normalize_signal_strength(value: Any) -> int:
    """Normalize signal strength into -1 (unknown) or 0..4 bars."""
    try:
        numeric = int(round(float(value)))
    except (TypeError, ValueError):
        return -1
    if numeric < 0:
        return -1
    return max(0, min(4, numeric))


def normalize_device_type(raw_type: Any) -> str:
    """Normalize device type string into phone | tablet | desktop | laptop | tv."""
    value = str(raw_type or "phone").strip().lower()
    if value in ("smartphone", "phone", "mobile", "iphone", "android"):
        return "phone"
    if value in ("tablet", "ipad"):
        return "tablet"
    if value in ("laptop", "notebook"):
        return "laptop"
    if value in ("desktop", "computer", "pc"):
        return "desktop"
    if value in ("tv", "television"):
        return "tv"
    return "phone"


def parse_dbus_variant_output(raw: str) -> Any:
    """Parse common gdbus/qdbus6 single-value outputs into Python primitives.

    Examples:
        "(84,)" -> 84
        "(<int32 84>,)" -> 84
        "(true,)" -> True
        "('Pixel 9 Pro',)" -> "Pixel 9 Pro"
        "(['n1', 'n2'],)" -> ["n1", "n2"]
        "84" -> 84
    """
    text = str(raw or "").strip()
    if not text:
        return None

    # Strip outer gdbus tuple wrapper: "(... ,)" or "(...)"
    if text.startswith("(") and text.endswith(")"):
        inner = text[1:-1].strip()
        if inner.endswith(","):
            inner = inner[:-1].strip()
        text = inner

    # Strip GVariant angle brackets: "<true>", "<'foo'>", "<int32 84>"
    if text.startswith("<") and text.endswith(">"):
        text = text[1:-1].strip()

    # Strip GVariant type tags like "int32 ", "uint32 ", "byte ", "string ", "int64 "
    type_tag = re.match(
        r"^(?:int16|int32|int64|uint16|uint32|uint64|byte|double|boolean|string)\s+(.+)$",
        text,
    )
    if type_tag:
        text = type_tag.group(1).strip()

    # Array of strings: "['a', 'b']" or "@as []"
    if text.startswith("@as"):
        text = text[3:].strip()
    if text.startswith("[") and text.endswith("]"):
        body = text[1:-1].strip()
        if not body:
            return []
        items = re.findall(r"'([^']*)'|\"([^\"]*)\"", body)
        if items:
            return [a if a else b for a, b in items]
        return [part.strip() for part in body.split(",") if part.strip()]

    # Quoted string
    if (text.startswith("'") and text.endswith("'")) or (
        text.startswith('"') and text.endswith('"')
    ):
        return text[1:-1]

    low = text.lower()
    if low == "true":
        return True
    if low == "false":
        return False

    try:
        if "." in text:
            return float(text)
        return int(text)
    except ValueError:
        return text


def parse_kdeconnect_cli_devices(raw_output: str) -> List[Dict[str, Any]]:
    """Parse `kdeconnect-cli -l` output into normalized device records."""
    devices: List[Dict[str, Any]] = []
    for line in str(raw_output or "").splitlines():
        match = KDE_DEVICE_LINE_RE.match(line)
        if not match:
            continue
        flags = match.group("flags").lower()
        paired = "paired" in flags and "unpaired" not in flags
        reachable = "reachable" in flags and "unreachable" not in flags
        pair_requested = "pair requested" in flags or "request" in flags
        devices.append(
            {
                "id": match.group("id").strip(),
                "name": match.group("name").strip(),
                "type": "phone",
                "reachable": reachable,
                "paired": paired,
                "pairRequested": pair_requested,
                "battery": -1,
                "charging": False,
                "signalStrength": -1,
            }
        )
    return devices


def parse_valent_devices(raw_output: str) -> List[Dict[str, Any]]:
    """Parse Valent gdbus GetManagedObjects or simplified JSON/text output."""
    text = str(raw_output or "").strip()
    if not text:
        return []

    # Support structured JSON payloads (helpful for Valent helpers & tests)
    if text.startswith("{") or text.startswith("["):
        try:
            data = json.loads(text)
            rows = data if isinstance(data, list) else data.get("devices", [])
            result: List[Dict[str, Any]] = []
            for item in rows:
                if not isinstance(item, dict) or not item.get("id"):
                    continue
                battery, charging = normalize_battery(
                    item.get("battery", -1), item.get("charging", False)
                )
                result.append(
                    {
                        "id": str(item["id"]),
                        "name": str(item.get("name") or item["id"]),
                        "type": normalize_device_type(item.get("type", "phone")),
                        "reachable": parse_bool(
                            item.get("reachable", item.get("connected", False))
                        ),
                        "paired": parse_bool(item.get("paired", False)),
                        "pairRequested": parse_bool(item.get("pairRequested", False)),
                        "battery": battery,
                        "charging": charging,
                        "signalStrength": normalize_signal_strength(
                            item.get("signalStrength", -1)
                        ),
                    }
                )
            return result
        except json.JSONDecodeError:
            pass

    # Fallback parser for raw gdbus GetManagedObjects output from ca.andyholmes.Valent
    devices: List[Dict[str, Any]] = []
    matches = list(VALENT_OBJECT_PATH_RE.finditer(text))
    for idx, match in enumerate(matches):
        path = match.group(1)
        start = match.end()
        end = matches[idx + 1].start() if idx + 1 < len(matches) else len(text)
        chunk = text[start:end]

        dev_id_match = re.search(r"'Id':\s*<'([^']+)'>", chunk)
        name_match = re.search(r"'Name':\s*<'([^']+)'>", chunk)
        type_match = re.search(r"'IconName':\s*<'([^']+)'>", chunk)
        state_match = re.search(r"'State':\s*<uint32\s+(\d+)>", chunk)
        paired_match = re.search(r"'Paired':\s*<(true|false)>", chunk)
        connected_match = re.search(r"'Connected':\s*<(true|false)>", chunk)

        dev_id = dev_id_match.group(1) if dev_id_match else path.rsplit("/", 1)[-1]
        name = name_match.group(1) if name_match else dev_id
        icon_name = type_match.group(1) if type_match else "phone"

        # Valent ValentDeviceState bitmask: CONNECTED=1, PAIRED=2, PAIR_INCOMING=4
        state_bits = int(state_match.group(1)) if state_match else 0
        reachable = (
            parse_bool(connected_match.group(1))
            if connected_match
            else bool(state_bits & 1)
        )
        paired = (
            parse_bool(paired_match.group(1))
            if paired_match
            else bool(state_bits & 2)
        )
        pair_requested = bool(state_bits & 4)

        dev_type = "tablet" if "tablet" in icon_name.lower() else "phone"
        devices.append(
            {
                "id": dev_id,
                "name": name,
                "type": dev_type,
                "reachable": reachable,
                "paired": paired,
                "pairRequested": pair_requested,
                "battery": -1,
                "charging": False,
                "signalStrength": -1,
            }
        )
    return devices


def format_notification_time(raw_time: Any) -> str:
    """Format an epoch ms/s timestamp or existing clock string cleanly."""
    if raw_time is None or raw_time == "":
        return ""
    if isinstance(raw_time, str):
        stripped = raw_time.strip()
        if not stripped:
            return ""
        if ":" in stripped and not stripped.isdigit():
            return stripped
        try:
            raw_time = float(stripped)
        except ValueError:
            return stripped
    try:
        ts = float(raw_time)
    except (TypeError, ValueError):
        return ""
    if ts <= 0:
        return ""
    if ts > 1e12:
        ts = ts / 1000.0
    try:
        return datetime.fromtimestamp(ts).strftime("%H:%M")
    except (OverflowError, OSError, ValueError):
        return ""


def normalize_notification(raw: Dict[str, Any]) -> Dict[str, Any]:
    """Normalize a phone notification into OmaLink's QML contract."""
    notif_id = str(raw.get("id") or raw.get("internalId") or "").strip()
    app_name = str(raw.get("appName") or raw.get("app") or "Phone").strip() or "Phone"
    title = str(raw.get("title") or "").strip()
    text = str(raw.get("text") or raw.get("body") or raw.get("ticker") or "").strip()
    reply_id = str(raw.get("replyId") or "").strip()
    time_str = format_notification_time(raw.get("time"))

    # If KDE Connect only populates ticker ("Title: body"), split gracefully
    if not title and ":" in text:
        parts = text.split(":", 1)
        if len(parts[0].strip()) <= 48:
            title = parts[0].strip()
            text = parts[1].strip()

    if not title:
        title = app_name

    return {
        "id": notif_id,
        "appName": app_name,
        "title": title,
        "text": text,
        "replyId": reply_id,
        "replyable": bool(reply_id),
        "time": time_str,
    }


def parse_kdeconnect_notifications(raw_items: Iterable[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """Normalize and filter an iterable of raw notification dictionaries."""
    normalized: List[Dict[str, Any]] = []
    for item in raw_items:
        if not isinstance(item, dict):
            continue
        if parse_bool(item.get("silent", False)):
            continue
        entry = normalize_notification(item)
        if not entry["id"] and not entry["text"] and not entry["title"]:
            continue
        normalized.append(entry)
    return normalized


def extract_url_from_text(text: str) -> Optional[str]:
    """Extract the first valid http(s) URL from arbitrary clipboard or title text."""
    if not text:
        return None
    match = URL_PATTERN.search(str(text))
    if not match:
        return None
    candidate = match.group(0).rstrip(".,);:]>\"'")
    parsed = urlparse(candidate)
    if parsed.scheme in ("http", "https") and parsed.netloc:
        return candidate
    return None


def normalize_file_paths(paths: Sequence[str]) -> List[str]:
    """Convert file:// URIs and whitespace-padded paths into clean local paths."""
    result: List[str] = []
    for raw in paths:
        item = str(raw or "").strip()
        if not item:
            continue
        if item.startswith("file://"):
            parsed = urlparse(item)
            decoded = unquote(parsed.path)
            if decoded:
                result.append(decoded)
        else:
            result.append(os.path.expanduser(item))
    return result


def build_reply_payload(device_id: str, reply_id: str, message: str) -> Dict[str, str]:
    """Validate and build a notification reply payload."""
    dev = str(device_id or "").strip()
    rid = str(reply_id or "").strip()
    msg = str(message or "").strip()
    if not dev:
        raise ValueError("Missing device_id for notification reply")
    if not rid:
        raise ValueError("Notification is not replyable (missing reply_id)")
    if not msg:
        raise ValueError("Reply message cannot be empty")
    return {"deviceId": dev, "replyId": rid, "message": msg}


def select_active_device(
    devices: Sequence[Dict[str, Any]], preferred_id: str = ""
) -> Optional[Dict[str, Any]]:
    """Pick the best active device: preferred paired+reachable > paired+reachable > paired > first."""
    if not devices:
        return None
    pref = str(preferred_id or "").strip()
    if pref:
        for dev in devices:
            if dev.get("id") == pref and dev.get("paired") and dev.get("reachable"):
                return dev
        for dev in devices:
            if dev.get("id") == pref and dev.get("paired"):
                return dev
    for dev in devices:
        if dev.get("paired") and dev.get("reachable"):
            return dev
    for dev in devices:
        if dev.get("paired"):
            return dev
    for dev in devices:
        if dev.get("reachable"):
            return dev
    return devices[0]


def detect_backend(
    which_fn: Callable[[str], Optional[str]] = shutil.which,
    dbus_has_name_fn: Optional[Callable[[str], bool]] = None,
) -> Dict[str, Any]:
    """Detect active phone-bridge backend and LocalSend fallback."""
    has_kde_bus = dbus_has_name_fn(KDECONNECT_BUS) if dbus_has_name_fn else False
    has_valent_bus = dbus_has_name_fn(VALENT_BUS) if dbus_has_name_fn else False

    has_kde_cli = bool(which_fn("kdeconnect-cli"))
    has_valent_cli = bool(which_fn("valent"))
    has_localsend = bool(
        which_fn("localsend") or which_fn("localsend_app") or which_fn("localsend-app")
    )

    available: List[str] = []
    if has_kde_bus or has_kde_cli:
        available.append("kdeconnect")
    if has_valent_bus or has_valent_cli:
        available.append("valent")

    if has_kde_bus:
        backend = "kdeconnect"
    elif has_valent_bus:
        backend = "valent"
    elif has_kde_cli:
        backend = "kdeconnect"
    elif has_valent_cli:
        backend = "valent"
    else:
        backend = "none"

    return {
        "backend": backend,
        "backendsAvailable": available,
        "localsendAvailable": has_localsend,
    }


# ---------------------------------------------------------------------------
# Subprocess & DBus runtime helpers
# ---------------------------------------------------------------------------


def run_cmd(argv: Sequence[str], timeout: float = 6.0) -> Tuple[int, str, str]:
    """Run an external command safely without a shell."""
    try:
        proc = subprocess.run(
            list(argv),
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, proc.stdout.strip(), proc.stderr.strip()
    except (FileNotFoundError, subprocess.TimeoutExpired, OSError) as exc:
        return 127, "", str(exc)


def dbus_name_has_owner(bus_name: str) -> bool:
    """Check whether a session DBus service is currently running."""
    if shutil.which("gdbus"):
        rc, out, _ = run_cmd(
            [
                "gdbus",
                "call",
                "--session",
                "--dest",
                "org.freedesktop.DBus",
                "--object-path",
                "/org/freedesktop/DBus",
                "--method",
                "org.freedesktop.DBus.NameHasOwner",
                bus_name,
            ],
            timeout=2.5,
        )
        return rc == 0 and parse_bool(parse_dbus_variant_output(out), default=False)

    qdbus = shutil.which("qdbus6") or shutil.which("qdbus")
    if qdbus:
        rc, out, _ = run_cmd([qdbus], timeout=2.5)
        return rc == 0 and bus_name in out.splitlines()

    return False


def gdbus_call(
    dest: str,
    path: str,
    method: str,
    *args: str,
    timeout: float = 4.0,
) -> Tuple[bool, Any, str]:
    """Call a session DBus method via gdbus (with qdbus6 fallback)."""
    if shutil.which("gdbus"):
        cmd = [
            "gdbus",
            "call",
            "--session",
            "--dest",
            dest,
            "--object-path",
            path,
            "--method",
            method,
            *args,
        ]
        rc, out, err = run_cmd(cmd, timeout=timeout)
        if rc == 0:
            return True, parse_dbus_variant_output(out), ""
        return False, None, err or out

    qdbus = shutil.which("qdbus6") or shutil.which("qdbus")
    if qdbus:
        cmd = [qdbus, dest, path, method, *args]
        rc, out, err = run_cmd(cmd, timeout=timeout)
        if rc == 0:
            return True, parse_dbus_variant_output(out), ""
        return False, None, err or out

    return False, None, "Neither gdbus nor qdbus6 is installed"


def gdbus_get_prop(
    dest: str, path: str, interface: str, prop: str, timeout: float = 3.0
) -> Tuple[bool, Any]:
    """Read a DBus property via org.freedesktop.DBus.Properties.Get."""
    ok, val, _ = gdbus_call(
        dest,
        path,
        "org.freedesktop.DBus.Properties.Get",
        interface,
        prop,
        timeout=timeout,
    )
    return ok, val


# ---------------------------------------------------------------------------
# KDE Connect backend operations
# ---------------------------------------------------------------------------


def kde_enrich_device(device: Dict[str, Any]) -> Dict[str, Any]:
    """Query KDE Connect DBus for device type, battery, charging, and signal."""
    dev_id = device["id"]
    base_path = f"/modules/kdeconnect/devices/{dev_id}"

    ok_type, raw_type = gdbus_get_prop(
        KDECONNECT_BUS, base_path, "org.kde.kdeconnect.device", "type"
    )
    if ok_type and raw_type:
        device["type"] = normalize_device_type(raw_type)

    ok_pair_req, pair_req = gdbus_get_prop(
        KDECONNECT_BUS, base_path, "org.kde.kdeconnect.device", "isPairRequestedByPeer"
    )
    if ok_pair_req:
        device["pairRequested"] = parse_bool(pair_req)

    if device.get("paired") and device.get("reachable"):
        bat_path = f"{base_path}/battery"
        ok_chg, raw_chg = gdbus_get_prop(
            KDECONNECT_BUS, bat_path, "org.kde.kdeconnect.device.battery", "charge"
        )
        ok_isc, raw_isc = gdbus_get_prop(
            KDECONNECT_BUS, bat_path, "org.kde.kdeconnect.device.battery", "isCharging"
        )
        if ok_chg:
            bat, chg = normalize_battery(raw_chg, raw_isc if ok_isc else False)
            device["battery"] = bat
            device["charging"] = chg

        conn_path = f"{base_path}/connectivity_report"
        ok_sig, raw_sig = gdbus_get_prop(
            KDECONNECT_BUS,
            conn_path,
            "org.kde.kdeconnect.device.connectivity_report",
            "cellularNetworkStrength",
        )
        if ok_sig:
            device["signalStrength"] = normalize_signal_strength(raw_sig)

    return device


def kde_list_devices() -> List[Dict[str, Any]]:
    """List KDE Connect devices via kdeconnect-cli with DBus enrichment."""
    devices: List[Dict[str, Any]] = []
    if shutil.which("kdeconnect-cli"):
        rc, out, _ = run_cmd(["kdeconnect-cli", "-l"], timeout=4.0)
        if rc == 0 and out:
            devices = parse_kdeconnect_cli_devices(out)

    # Fallback directly to DBus daemon if kdeconnect-cli returned nothing
    if not devices and dbus_name_has_owner(KDECONNECT_BUS):
        ok, ids, _ = gdbus_call(
            KDECONNECT_BUS,
            KDECONNECT_DAEMON_PATH,
            "org.kde.kdeconnect.daemon.devices",
            "false",
            "false",
        )
        if ok and isinstance(ids, list):
            for dev_id in ids:
                base_path = f"/modules/kdeconnect/devices/{dev_id}"
                _, name = gdbus_get_prop(
                    KDECONNECT_BUS, base_path, "org.kde.kdeconnect.device", "name"
                )
                _, paired = gdbus_get_prop(
                    KDECONNECT_BUS, base_path, "org.kde.kdeconnect.device", "isPaired"
                )
                _, reachable = gdbus_get_prop(
                    KDECONNECT_BUS,
                    base_path,
                    "org.kde.kdeconnect.device",
                    "isReachable",
                )
                devices.append(
                    {
                        "id": str(dev_id),
                        "name": str(name or dev_id),
                        "type": "phone",
                        "reachable": parse_bool(reachable),
                        "paired": parse_bool(paired),
                        "pairRequested": False,
                        "battery": -1,
                        "charging": False,
                        "signalStrength": -1,
                    }
                )

    return [kde_enrich_device(d) for d in devices]


def kde_list_notifications(device_id: str) -> List[Dict[str, Any]]:
    """Fetch active notifications from KDE Connect DBus for the given device."""
    if not device_id or not dbus_name_has_owner(KDECONNECT_BUS):
        return []
    notif_base = f"/modules/kdeconnect/devices/{device_id}/notifications"
    ok, notif_ids, _ = gdbus_call(
        KDECONNECT_BUS,
        notif_base,
        "org.kde.kdeconnect.device.notifications.activeNotifications",
    )
    if not ok or not isinstance(notif_ids, list):
        return []

    raw_entries: List[Dict[str, Any]] = []
    for nid in notif_ids[:25]:
        npath = f"{notif_base}/{nid}"
        iface = "org.kde.kdeconnect.device.notifications.notification"
        _, app_name = gdbus_get_prop(KDECONNECT_BUS, npath, iface, "appName")
        _, title = gdbus_get_prop(KDECONNECT_BUS, npath, iface, "title")
        _, text = gdbus_get_prop(KDECONNECT_BUS, npath, iface, "text")
        _, ticker = gdbus_get_prop(KDECONNECT_BUS, npath, iface, "ticker")
        _, reply_id = gdbus_get_prop(KDECONNECT_BUS, npath, iface, "replyId")
        _, silent = gdbus_get_prop(KDECONNECT_BUS, npath, iface, "silent")
        raw_entries.append(
            {
                "id": str(nid),
                "appName": app_name or "Phone",
                "title": title or "",
                "text": text or ticker or "",
                "replyId": reply_id or "",
                "silent": silent,
                "time": "",
            }
        )
    return parse_kdeconnect_notifications(raw_entries)


# ---------------------------------------------------------------------------
# Valent backend operations
# ---------------------------------------------------------------------------


def valent_list_devices() -> List[Dict[str, Any]]:
    """Query Valent's DBus ObjectManager for devices."""
    if not shutil.which("gdbus") or not dbus_name_has_owner(VALENT_BUS):
        return []
    rc, out, _ = run_cmd(
        [
            "gdbus",
            "call",
            "--session",
            "--dest",
            VALENT_BUS,
            "--object-path",
            VALENT_ROOT_PATH,
            "--method",
            "org.freedesktop.DBus.ObjectManager.GetManagedObjects",
        ],
        timeout=4.0,
    )
    if rc != 0 or not out:
        return []
    return parse_valent_devices(out)


def valent_action(device_id: str, action_name: str, param_variant: str = "[]") -> Tuple[bool, str]:
    """Activate a Valent org.gtk.Actions action on a device."""
    safe_id = re.sub(r"[^A-Za-z0-9_]", "_", device_id)
    path = f"{VALENT_ROOT_PATH}/device/{safe_id}"
    ok, _, err = gdbus_call(
        VALENT_BUS,
        path,
        "org.gtk.Actions.Activate",
        action_name,
        param_variant,
        "{}",
    )
    return ok, err


# ---------------------------------------------------------------------------
# Clipboard, active URL, LocalSend & file-chooser helpers
# ---------------------------------------------------------------------------


def read_system_clipboard() -> str:
    """Read plain text from Wayland (wl-paste) or X11 (xclip/xsel) clipboard."""
    if shutil.which("wl-paste"):
        rc, out, _ = run_cmd(["wl-paste", "--no-newline"], timeout=2.5)
        if rc == 0 and out:
            return out
    if shutil.which("xclip"):
        rc, out, _ = run_cmd(["xclip", "-o", "-selection", "clipboard"], timeout=2.5)
        if rc == 0 and out:
            return out
    if shutil.which("xsel"):
        rc, out, _ = run_cmd(["xsel", "--clipboard", "--output"], timeout=2.5)
        if rc == 0 and out:
            return out
    return ""


def detect_active_url(explicit_url: Optional[str] = None) -> Optional[str]:
    """Resolve URL from explicit arg, Wayland clipboard, or active Hyprland window."""
    if explicit_url:
        found = extract_url_from_text(explicit_url)
        if found:
            return found

    clip = read_system_clipboard()
    found_clip = extract_url_from_text(clip)
    if found_clip:
        return found_clip

    if shutil.which("hyprctl"):
        rc, out, _ = run_cmd(["hyprctl", "activewindow", "-j"], timeout=2.0)
        if rc == 0 and out:
            try:
                win = json.loads(out)
                for field in ("title", "initialTitle"):
                    found_win = extract_url_from_text(str(win.get(field) or ""))
                    if found_win:
                        return found_win
            except json.JSONDecodeError:
                pass
    return None


def launch_localsend(paths: Sequence[str]) -> Tuple[bool, str]:
    """Launch LocalSend as a fallback file-sharing handler."""
    binary = (
        shutil.which("localsend")
        or shutil.which("localsend_app")
        or shutil.which("localsend-app")
    )
    if not binary:
        return False, "No paired phone and LocalSend is not installed"
    try:
        subprocess.Popen(
            [binary, *paths],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return True, f"Opened LocalSend with {len(paths)} file(s)"
    except OSError as exc:
        return False, f"Failed to launch LocalSend: {exc}"


# ---------------------------------------------------------------------------
# Subcommand handlers
# ---------------------------------------------------------------------------


def cmd_status(preferred_device: str = "") -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    devices: List[Dict[str, Any]] = []

    if backend == "kdeconnect":
        devices = kde_list_devices()
    elif backend == "valent":
        devices = valent_list_devices()

    paired_devices = [d for d in devices if d.get("paired")]
    pairing_devices = [
        d for d in devices if (not d.get("paired")) or d.get("pairRequested")
    ]
    active = select_active_device(paired_devices or devices, preferred_device)
    active_id = active["id"] if active else ""

    notifications: List[Dict[str, Any]] = []
    if active and active.get("paired") and active.get("reachable"):
        if backend == "kdeconnect":
            notifications = kde_list_notifications(active_id)

    return {
        "ok": True,
        "backend": backend,
        "backendsAvailable": info["backendsAvailable"],
        "localsendAvailable": info["localsendAvailable"],
        "devices": paired_devices,
        "allDevices": devices,
        "pairingDevices": pairing_devices,
        "activeDeviceId": active_id,
        "activeDevice": active,
        "notifications": notifications,
        "message": "",
    }


def cmd_send_clipboard(device_id: str) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not device_id:
        return {"ok": False, "backend": backend, "message": "No active device selected"}

    if backend == "kdeconnect":
        ok, _, err = gdbus_call(
            KDECONNECT_BUS,
            f"/modules/kdeconnect/devices/{device_id}/clipboard",
            "org.kde.kdeconnect.device.clipboard.sendClipboard",
        )
        if ok:
            return {"ok": True, "backend": backend, "message": "Clipboard sent to phone"}
        text = read_system_clipboard()
        if text and shutil.which("kdeconnect-cli"):
            rc, _, cli_err = run_cmd(
                ["kdeconnect-cli", "-d", device_id, "--share-text", text], timeout=5.0
            )
            if rc == 0:
                return {"ok": True, "backend": backend, "message": "Clipboard text shared to phone"}
            err = cli_err or err
        return {"ok": False, "backend": backend, "message": err or "Clipboard sync failed"}

    if backend == "valent":
        ok, err = valent_action(device_id, "clipboard.push")
        if ok:
            return {"ok": True, "backend": backend, "message": "Clipboard pushed via Valent"}
        return {"ok": False, "backend": backend, "message": err or "Valent clipboard push failed"}

    return {"ok": False, "backend": backend, "message": "Install KDE Connect or Valent to sync clipboard"}


def cmd_send_files(device_id: str, raw_paths: Sequence[str]) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    paths = normalize_file_paths(raw_paths)
    if not paths:
        return {"ok": False, "backend": backend, "message": "No files provided"}

    existing = [p for p in paths if os.path.exists(p)]
    if not existing:
        return {"ok": False, "backend": backend, "message": "Selected file(s) not found on disk"}

    if device_id and backend == "kdeconnect" and shutil.which("kdeconnect-cli"):
        sent = 0
        last_err = ""
        for path in existing:
            rc, _, err = run_cmd(
                ["kdeconnect-cli", "-d", device_id, "--share", path], timeout=12.0
            )
            if rc == 0:
                sent += 1
            else:
                last_err = err
        if sent > 0:
            label = os.path.basename(existing[0]) if sent == 1 else f"{sent} files"
            return {
                "ok": True,
                "backend": backend,
                "sentCount": sent,
                "filename": os.path.basename(existing[0]),
                "message": f"Beamed {label} to phone",
            }
        return {"ok": False, "backend": backend, "message": last_err or "Failed to send files"}

    if device_id and backend == "valent":
        sent = 0
        last_err = ""
        for path in existing:
            uri = f"file://{path}"
            ok, err = valent_action(device_id, "share.uri", f"[<'{uri}'>]")
            if ok:
                sent += 1
            else:
                last_err = err
        if sent > 0:
            label = os.path.basename(existing[0]) if sent == 1 else f"{sent} files"
            return {
                "ok": True,
                "backend": backend,
                "sentCount": sent,
                "filename": os.path.basename(existing[0]),
                "message": f"Beamed {label} via Valent",
            }
        return {"ok": False, "backend": backend, "message": last_err or "Valent share failed"}

    # Fallback to LocalSend when no paired backend device is available
    ok, msg = launch_localsend(existing)
    return {
        "ok": ok,
        "backend": "localsend" if ok else backend,
        "sentCount": len(existing) if ok else 0,
        "filename": os.path.basename(existing[0]),
        "message": msg,
    }


def cmd_pick_and_send_files(device_id: str) -> Dict[str, Any]:
    """Open a native file picker and beam chosen files to the phone."""
    picked: List[str] = []
    if shutil.which("zenity"):
        rc, out, _ = run_cmd(
            [
                "zenity",
                "--file-selection",
                "--multiple",
                "--separator=\n",
                "--title=OmaLink — Beam File(s) to Phone",
            ],
            timeout=180.0,
        )
        if rc == 0 and out:
            picked = [line.strip() for line in out.splitlines() if line.strip()]
        else:
            return {"ok": True, "cancelled": True, "message": ""}
    elif shutil.which("kdialog"):
        rc, out, _ = run_cmd(
            [
                "kdialog",
                "--getopenfilename",
                os.path.expanduser("~"),
                "--multiple",
                "--separate-output",
            ],
            timeout=180.0,
        )
        if rc == 0 and out:
            picked = [line.strip() for line in out.splitlines() if line.strip()]
        else:
            return {"ok": True, "cancelled": True, "message": ""}
    else:
        ok, msg = launch_localsend([])
        return {
            "ok": ok,
            "message": msg
            if ok
            else "Install zenity, kdialog, or LocalSend — or drag files straight onto the bar icon",
        }

    return cmd_send_files(device_id, picked)


def cmd_send_url(device_id: str, url: Optional[str] = None) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not device_id:
        return {"ok": False, "backend": backend, "message": "No active device selected"}

    resolved = detect_active_url(url)
    if not resolved:
        return {
            "ok": False,
            "backend": backend,
            "message": "Copy a URL to clipboard first (no http/https link found)",
        }

    if backend == "kdeconnect" and shutil.which("kdeconnect-cli"):
        rc, _, err = run_cmd(
            ["kdeconnect-cli", "-d", device_id, "--share", resolved], timeout=5.0
        )
        if rc == 0:
            host = urlparse(resolved).netloc
            return {"ok": True, "backend": backend, "url": resolved, "message": f"Sent {host} to phone"}
        return {"ok": False, "backend": backend, "message": err or "Failed to send URL"}

    if backend == "valent":
        ok, err = valent_action(device_id, "share.uri", f"[<'{resolved}'>]")
        if ok:
            host = urlparse(resolved).netloc
            return {"ok": True, "backend": backend, "url": resolved, "message": f"Sent {host} via Valent"}
        return {"ok": False, "backend": backend, "message": err or "Valent URL share failed"}

    return {"ok": False, "backend": backend, "message": "No phone backend running"}


def cmd_ring(device_id: str) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not device_id:
        return {"ok": False, "backend": backend, "message": "No active device selected"}

    if backend == "kdeconnect":
        if shutil.which("kdeconnect-cli"):
            rc, _, err = run_cmd(["kdeconnect-cli", "-d", device_id, "--ring"], timeout=5.0)
            if rc == 0:
                return {"ok": True, "backend": backend, "message": "Ringing phone…"}
        ok, _, err = gdbus_call(
            KDECONNECT_BUS,
            f"/modules/kdeconnect/devices/{device_id}/findmyphone",
            "org.kde.kdeconnect.device.findmyphone.ring",
        )
        return {
            "ok": ok,
            "backend": backend,
            "message": "Ringing phone…" if ok else (err or "Could not ring phone"),
        }

    if backend == "valent":
        ok, err = valent_action(device_id, "findmyphone.ring")
        return {
            "ok": ok,
            "backend": backend,
            "message": "Ringing phone…" if ok else (err or "Valent ring failed"),
        }

    return {"ok": False, "backend": backend, "message": "No phone backend running"}


def cmd_mount(device_id: str) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not device_id:
        return {"ok": False, "backend": backend, "message": "No active device selected"}

    if backend == "kdeconnect":
        sftp_path = f"/modules/kdeconnect/devices/{device_id}/sftp"
        ok, _, err = gdbus_call(
            KDECONNECT_BUS,
            sftp_path,
            "org.kde.kdeconnect.device.sftp.mountAndWait",
            timeout=10.0,
        )
        if not ok:
            return {"ok": False, "backend": backend, "message": err or "SFTP mount failed"}

        ok_mp, mount_point, _ = gdbus_call(
            KDECONNECT_BUS,
            sftp_path,
            "org.kde.kdeconnect.device.sftp.mountPoint",
        )
        mp_str = str(mount_point or "").strip()
        if ok_mp and mp_str and shutil.which("xdg-open"):
            subprocess.Popen(
                ["xdg-open", mp_str],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return {
                "ok": True,
                "backend": backend,
                "mountPoint": mp_str,
                "message": f"Mounted at {mp_str}",
            }
        return {"ok": True, "backend": backend, "mountPoint": mp_str, "message": "Phone SFTP mounted"}

    if backend == "valent":
        ok, err = valent_action(device_id, "sftp.browse")
        return {
            "ok": ok,
            "backend": backend,
            "message": "Opening phone storage…" if ok else (err or "Valent SFTP failed"),
        }

    return {"ok": False, "backend": backend, "message": "No phone backend running"}


def cmd_reply(device_id: str, reply_id: str, message: str) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    try:
        payload = build_reply_payload(device_id, reply_id, message)
    except ValueError as exc:
        return {"ok": False, "backend": backend, "message": str(exc)}

    if backend == "kdeconnect":
        ok, _, err = gdbus_call(
            KDECONNECT_BUS,
            f"/modules/kdeconnect/devices/{payload['deviceId']}/notifications",
            "org.kde.kdeconnect.device.notifications.sendReply",
            payload["replyId"],
            payload["message"],
        )
        return {
            "ok": ok,
            "backend": backend,
            "message": "Reply sent" if ok else (err or "Failed to send reply"),
        }

    if backend == "valent":
        safe_msg = payload["message"].replace("'", "\\'")
        safe_rid = payload["replyId"].replace("'", "\\'")
        ok, err = valent_action(
            payload["deviceId"],
            "notification.reply",
            f"[<('{safe_rid}', '{safe_msg}')>]",
        )
        return {
            "ok": ok,
            "backend": backend,
            "message": "Reply sent" if ok else (err or "Valent reply failed"),
        }

    return {"ok": False, "backend": backend, "message": "No phone backend running"}


def cmd_dismiss(device_id: str, notif_id: str) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not device_id or not notif_id:
        return {"ok": False, "backend": backend, "message": "Missing device or notification ID"}

    if backend == "kdeconnect":
        ok, _, err = gdbus_call(
            KDECONNECT_BUS,
            f"/modules/kdeconnect/devices/{device_id}/notifications/{notif_id}",
            "org.kde.kdeconnect.device.notifications.notification.dismiss",
        )
        return {
            "ok": ok,
            "backend": backend,
            "message": "Notification dismissed" if ok else (err or "Dismiss failed"),
        }

    if backend == "valent":
        ok, err = valent_action(device_id, "notification.close", f"[<'{notif_id}'>]")
        return {
            "ok": ok,
            "backend": backend,
            "message": "Notification dismissed" if ok else (err or "Valent dismiss failed"),
        }

    return {"ok": False, "backend": backend, "message": "No phone backend running"}


def cmd_pair(device_id: str) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not device_id:
        return {"ok": False, "backend": backend, "message": "No device selected to pair"}

    if backend == "kdeconnect":
        if shutil.which("kdeconnect-cli"):
            rc, _, err = run_cmd(["kdeconnect-cli", "-d", device_id, "--pair"], timeout=6.0)
            if rc == 0:
                return {"ok": True, "backend": backend, "message": "Pairing request sent — confirm on phone"}
        ok, _, err = gdbus_call(
            KDECONNECT_BUS,
            f"/modules/kdeconnect/devices/{device_id}",
            "org.kde.kdeconnect.device.requestPairing",
        )
        return {
            "ok": ok,
            "backend": backend,
            "message": "Pairing request sent — confirm on phone" if ok else (err or "Pairing failed"),
        }

    if backend == "valent":
        ok, err = valent_action(device_id, "pair")
        return {
            "ok": ok,
            "backend": backend,
            "message": "Pairing request sent" if ok else (err or "Valent pairing failed"),
        }

    return {"ok": False, "backend": backend, "message": "No phone backend running"}


def cmd_accept_pair(device_id: str) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not device_id:
        return {"ok": False, "backend": backend, "message": "No device selected"}

    if backend == "kdeconnect":
        ok, _, err = gdbus_call(
            KDECONNECT_BUS,
            f"/modules/kdeconnect/devices/{device_id}",
            "org.kde.kdeconnect.device.acceptPairing",
        )
        return {
            "ok": ok,
            "backend": backend,
            "message": "Device paired" if ok else (err or "Could not accept pairing"),
        }

    if backend == "valent":
        ok, err = valent_action(device_id, "pair")
        return {
            "ok": ok,
            "backend": backend,
            "message": "Device paired" if ok else (err or "Valent accept failed"),
        }

    return {"ok": False, "backend": backend, "message": "No phone backend running"}


def cmd_unpair(device_id: str) -> Dict[str, Any]:
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not device_id:
        return {"ok": False, "backend": backend, "message": "No device selected"}

    if backend == "kdeconnect":
        if shutil.which("kdeconnect-cli"):
            rc, _, err = run_cmd(["kdeconnect-cli", "-d", device_id, "--unpair"], timeout=6.0)
            if rc == 0:
                return {"ok": True, "backend": backend, "message": "Device unpaired"}
        ok, _, err = gdbus_call(
            KDECONNECT_BUS,
            f"/modules/kdeconnect/devices/{device_id}",
            "org.kde.kdeconnect.device.unpair",
        )
        return {
            "ok": ok,
            "backend": backend,
            "message": "Device unpaired" if ok else (err or "Unpair failed"),
        }

    if backend == "valent":
        ok, err = valent_action(device_id, "unpair")
        return {
            "ok": ok,
            "backend": backend,
            "message": "Device unpaired" if ok else (err or "Valent unpair failed"),
        }

    return {"ok": False, "backend": backend, "message": "No phone backend running"}


def cmd_watch() -> int:
    """Event-driven DBus signal monitor (zero idle CPU) emitting debounced ticks."""
    info = detect_backend(dbus_has_name_fn=dbus_name_has_owner)
    backend = info["backend"]
    if not shutil.which("gdbus") or backend == "none":
        return 0

    bus = KDECONNECT_BUS if backend == "kdeconnect" else VALENT_BUS
    path = KDECONNECT_DAEMON_PATH if backend == "kdeconnect" else VALENT_ROOT_PATH

    proc = subprocess.Popen(
        ["gdbus", "monitor", "--session", "--dest", bus, "--object-path", path],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        bufsize=1,
    )
    last_emit = 0.0
    try:
        assert proc.stdout is not None
        for line in proc.stdout:
            if not line.strip():
                continue
            now = time.monotonic()
            if now - last_emit >= 0.4:
                last_emit = now
                sys.stdout.write("changed\n")
                sys.stdout.flush()
    except KeyboardInterrupt:
        pass
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            proc.kill()
    return 0


# ---------------------------------------------------------------------------
# CLI entrypoint
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="link-dbus.py",
        description="OmaLink phone bridge for KDE Connect, Valent, and LocalSend",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_status = sub.add_parser("status", help="Inspect connected devices and notifications")
    p_status.add_argument("--device", default="", help="Preferred active device ID")

    p_clip = sub.add_parser("send-clipboard", help="Push desktop clipboard to phone")
    p_clip.add_argument("device_id")

    p_files = sub.add_parser("send-files", help="Send one or more files to phone")
    p_files.add_argument("device_id")
    p_files.add_argument("paths", nargs="+")

    p_pick = sub.add_parser("pick-and-send-files", help="Pick files via dialog and send to phone")
    p_pick.add_argument("device_id", nargs="?", default="")

    p_url = sub.add_parser("send-url", help="Send a URL (or clipboard/active URL) to phone")
    p_url.add_argument("device_id")
    p_url.add_argument("url", nargs="?", default=None)

    p_ring = sub.add_parser("ring", help="Ring phone (Find My Phone)")
    p_ring.add_argument("device_id")

    p_mount = sub.add_parser("mount", help="Mount phone storage via SFTP and open")
    p_mount.add_argument("device_id")

    p_reply = sub.add_parser("reply", help="Reply to an interactive phone notification")
    p_reply.add_argument("device_id")
    p_reply.add_argument("reply_id")
    p_reply.add_argument("message")

    p_dismiss = sub.add_parser("dismiss", help="Dismiss a phone notification")
    p_dismiss.add_argument("device_id")
    p_dismiss.add_argument("notif_id")

    p_pair = sub.add_parser("pair", help="Request pairing with a nearby device")
    p_pair.add_argument("device_id")

    p_accept = sub.add_parser("accept-pair", help="Accept an incoming pairing request")
    p_accept.add_argument("device_id")

    p_unpair = sub.add_parser("unpair", help="Unpair an existing device")
    p_unpair.add_argument("device_id")

    sub.add_parser("watch", help="Stream debounced DBus state-change events")
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.command == "watch":
        return cmd_watch()

    dispatch = {
        "status": lambda: cmd_status(args.device),
        "send-clipboard": lambda: cmd_send_clipboard(args.device_id),
        "send-files": lambda: cmd_send_files(args.device_id, args.paths),
        "pick-and-send-files": lambda: cmd_pick_and_send_files(args.device_id),
        "send-url": lambda: cmd_send_url(args.device_id, args.url),
        "ring": lambda: cmd_ring(args.device_id),
        "mount": lambda: cmd_mount(args.device_id),
        "reply": lambda: cmd_reply(args.device_id, args.reply_id, args.message),
        "dismiss": lambda: cmd_dismiss(args.device_id, args.notif_id),
        "pair": lambda: cmd_pair(args.device_id),
        "accept-pair": lambda: cmd_accept_pair(args.device_id),
        "unpair": lambda: cmd_unpair(args.device_id),
    }

    result = dispatch[args.command]()
    sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
