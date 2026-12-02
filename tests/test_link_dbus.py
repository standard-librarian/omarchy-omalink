#!/usr/bin/env python3
"""Comprehensive unit tests for OmaLink's scripts/link-dbus.py bridge."""

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
BRIDGE_PATH = REPO_ROOT / "scripts" / "link-dbus.py"


def load_bridge_module():
    spec = importlib.util.spec_from_file_location("link_dbus", BRIDGE_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


bridge = load_bridge_module()


class TestKdeConnectParsing(unittest.TestCase):
    def test_parse_kdeconnect_cli_devices_mixed_states(self):
        sample = "\n".join(
            [
                "- Pixel 9 Pro: 1a2b3c4d5e6f (paired and reachable)",
                "- iPhone 16 Pro: 99aabbcc_1 (reachable)",
                "- iPad Mini: deadbeef-02 (paired)",
                "- Office Phone: cafe1234 (pair requested, reachable)",
                "4 devices found",
            ]
        )
        devices = bridge.parse_kdeconnect_cli_devices(sample)
        self.assertEqual(len(devices), 4)

        self.assertEqual(devices[0]["name"], "Pixel 9 Pro")
        self.assertEqual(devices[0]["id"], "1a2b3c4d5e6f")
        self.assertTrue(devices[0]["paired"])
        self.assertTrue(devices[0]["reachable"])
        self.assertFalse(devices[0]["pairRequested"])

        self.assertEqual(devices[1]["name"], "iPhone 16 Pro")
        self.assertFalse(devices[1]["paired"])
        self.assertTrue(devices[1]["reachable"])

        self.assertEqual(devices[2]["name"], "iPad Mini")
        self.assertTrue(devices[2]["paired"])
        self.assertFalse(devices[2]["reachable"])

        self.assertEqual(devices[3]["name"], "Office Phone")
        self.assertTrue(devices[3]["pairRequested"])
        self.assertTrue(devices[3]["reachable"])

    def test_parse_kdeconnect_cli_handles_colons_in_name_and_empty(self):
        self.assertEqual(bridge.parse_kdeconnect_cli_devices(""), [])
        self.assertEqual(bridge.parse_kdeconnect_cli_devices("0 devices found"), [])

        line = "- Medhat: Work Phone: dev_987 (paired and reachable)"
        devices = bridge.parse_kdeconnect_cli_devices(line)
        self.assertEqual(len(devices), 1)
        self.assertEqual(devices[0]["name"], "Medhat: Work Phone")
        self.assertEqual(devices[0]["id"], "dev_987")


class TestValentParsing(unittest.TestCase):
    def test_parse_valent_gdbus_managed_objects(self):
        sample = """({
            objectpath '/ca/andyholmes/Valent/device/pixel9_abc': {
                'ca.andyholmes.Valent.Device': {
                    'Id': <'pixel9-abc'>,
                    'Name': <'Pixel 9'>,
                    'IconName': <'phone-symbolic'>,
                    'State': <uint32 3>
                }
            },
            objectpath '/ca/andyholmes/Valent/device/ipad_xyz': {
                'ca.andyholmes.Valent.Device': {
                    'Id': <'ipad-xyz'>,
                    'Name': <'iPad Pro'>,
                    'IconName': <'tablet-symbolic'>,
                    'State': <uint32 5>
                }
            }
        },)"""
        devices = bridge.parse_valent_devices(sample)
        self.assertEqual(len(devices), 2)

        self.assertEqual(devices[0]["id"], "pixel9-abc")
        self.assertEqual(devices[0]["name"], "Pixel 9")
        self.assertEqual(devices[0]["type"], "phone")
        self.assertTrue(devices[0]["reachable"])
        self.assertTrue(devices[0]["paired"])
        self.assertFalse(devices[0]["pairRequested"])

        self.assertEqual(devices[1]["id"], "ipad-xyz")
        self.assertEqual(devices[1]["type"], "tablet")
        self.assertTrue(devices[1]["reachable"])
        self.assertFalse(devices[1]["paired"])
        self.assertTrue(devices[1]["pairRequested"])

    def test_parse_valent_json_payload(self):
        payload = json.dumps(
            {
                "devices": [
                    {
                        "id": "v1",
                        "name": "Galaxy S25",
                        "type": "smartphone",
                        "connected": True,
                        "paired": True,
                        "battery": 78,
                        "charging": True,
                        "signalStrength": 4,
                    }
                ]
            }
        )
        devices = bridge.parse_valent_devices(payload)
        self.assertEqual(len(devices), 1)
        self.assertEqual(devices[0]["type"], "phone")
        self.assertEqual(devices[0]["battery"], 78)
        self.assertTrue(devices[0]["charging"])
        self.assertEqual(devices[0]["signalStrength"], 4)


class TestDbusVariantsAndBattery(unittest.TestCase):
    def test_parse_dbus_variant_output(self):
        self.assertEqual(bridge.parse_dbus_variant_output("(84,)"), 84)
        self.assertEqual(bridge.parse_dbus_variant_output("(<int32 92>,)"), 92)
        self.assertIs(bridge.parse_dbus_variant_output("(<true>,)"), True)
        self.assertIs(bridge.parse_dbus_variant_output("(false,)"), False)
        self.assertEqual(bridge.parse_dbus_variant_output("(<'Pixel 9 Pro'>,)"), "Pixel 9 Pro")
        self.assertEqual(
            bridge.parse_dbus_variant_output("(['notif1', 'notif2'],)"),
            ["notif1", "notif2"],
        )
        self.assertEqual(bridge.parse_dbus_variant_output("(@as [],)"), [])
        self.assertIsNone(bridge.parse_dbus_variant_output(""))

    def test_normalize_battery(self):
        self.assertEqual(bridge.normalize_battery(84, True), (84, True))
        self.assertEqual(bridge.normalize_battery(140, "true"), (100, True))
        self.assertEqual(bridge.normalize_battery(-1, False), (-1, False))
        self.assertEqual(bridge.normalize_battery("invalid", "0"), (-1, False))
        self.assertEqual(bridge.normalize_battery(12.6, "yes"), (13, True))

    def test_normalize_signal_strength(self):
        self.assertEqual(bridge.normalize_signal_strength(3), 3)
        self.assertEqual(bridge.normalize_signal_strength(9), 4)
        self.assertEqual(bridge.normalize_signal_strength(-1), -1)
        self.assertEqual(bridge.normalize_signal_strength(None), -1)


class TestNotificationsAndReply(unittest.TestCase):
    def test_parse_kdeconnect_notifications(self):
        raw = [
            {
                "id": "n1",
                "appName": "WhatsApp",
                "title": "Sara",
                "text": "Are we still on for coffee?",
                "replyId": "reply-uuid-1",
                "time": "14:22",
                "silent": False,
            },
            {
                "id": "n2",
                "appName": "Signal",
                "title": "",
                "text": "Alex: Check this PR when free",
                "replyId": "reply-uuid-2",
                "time": 1733168000000,
                "silent": False,
            },
            {
                "id": "n3",
                "appName": "System",
                "title": "Silent sync",
                "text": "Hidden",
                "silent": True,
            },
        ]
        parsed = bridge.parse_kdeconnect_notifications(raw)
        self.assertEqual(len(parsed), 2)

        self.assertEqual(parsed[0]["appName"], "WhatsApp")
        self.assertEqual(parsed[0]["title"], "Sara")
        self.assertTrue(parsed[0]["replyable"])
        self.assertEqual(parsed[0]["time"], "14:22")

        # Ticker fallback splits "Alex: ..." into title + text
        self.assertEqual(parsed[1]["title"], "Alex")
        self.assertEqual(parsed[1]["text"], "Check this PR when free")
        self.assertTrue(parsed[1]["replyable"])
        self.assertRegex(parsed[1]["time"], r"^\d{2}:\d{2}$")

    def test_build_reply_payload_validation(self):
        payload = bridge.build_reply_payload("dev1", "rep-42", "  On my way! ")
        self.assertEqual(
            payload,
            {"deviceId": "dev1", "replyId": "rep-42", "message": "On my way!"},
        )
        with self.assertRaises(ValueError):
            bridge.build_reply_payload("", "rep-42", "Hi")
        with self.assertRaises(ValueError):
            bridge.build_reply_payload("dev1", "", "Hi")
        with self.assertRaises(ValueError):
            bridge.build_reply_payload("dev1", "rep-42", "   ")


class TestUrlsPathsSelectionAndBackends(unittest.TestCase):
    def test_extract_url_from_text(self):
        self.assertEqual(
            bridge.extract_url_from_text("Check https://omarchy.org/docs/plugins)."),
            "https://omarchy.org/docs/plugins",
        )
        self.assertEqual(
            bridge.extract_url_from_text("http://localhost:3000/dashboard"),
            "http://localhost:3000/dashboard",
        )
        self.assertIsNone(bridge.extract_url_from_text("just plain clipboard text"))
        self.assertIsNone(bridge.extract_url_from_text("ftp://example.com/file"))

    def test_normalize_file_paths(self):
        paths = bridge.normalize_file_paths(
            [
                "file:///home/medhat/My%20Photo%201.png",
                "  /tmp/report.pdf  ",
                "",
            ]
        )
        self.assertEqual(paths, ["/home/medhat/My Photo 1.png", "/tmp/report.pdf"])

    def test_select_active_device_priority(self):
        devs = [
            {"id": "d1", "name": "Old", "paired": True, "reachable": False},
            {"id": "d2", "name": "Nearby", "paired": False, "reachable": True},
            {"id": "d3", "name": "Daily", "paired": True, "reachable": True},
            {"id": "d4", "name": "Work", "paired": True, "reachable": True},
        ]
        self.assertEqual(bridge.select_active_device(devs)["id"], "d3")
        self.assertEqual(bridge.select_active_device(devs, "d4")["id"], "d4")
        # Unavailable preferred falls back to reachable paired if preferred is offline
        self.assertEqual(bridge.select_active_device(devs, "d1")["id"], "d1")
        self.assertIsNone(bridge.select_active_device([]))

    def test_detect_backend_precedence(self):
        # Prefer active KDE Connect DBus
        res = bridge.detect_backend(
            which_fn=lambda name: f"/usr/bin/{name}" if name in ("kdeconnect-cli", "valent", "localsend") else None,
            dbus_has_name_fn=lambda bus: bus == bridge.KDECONNECT_BUS,
        )
        self.assertEqual(res["backend"], "kdeconnect")
        self.assertEqual(res["backendsAvailable"], ["kdeconnect", "valent"])
        self.assertTrue(res["localsendAvailable"])

        # Prefer active Valent DBus when KDE Connect isn't running on bus
        res_valent = bridge.detect_backend(
            which_fn=lambda name: "/usr/bin/valent" if name == "valent" else None,
            dbus_has_name_fn=lambda bus: bus == bridge.VALENT_BUS,
        )
        self.assertEqual(res_valent["backend"], "valent")
        self.assertFalse(res_valent["localsendAvailable"])

        # None when nothing is available
        res_none = bridge.detect_backend(
            which_fn=lambda _name: None,
            dbus_has_name_fn=lambda _bus: False,
        )
        self.assertEqual(res_none["backend"], "none")
        self.assertEqual(res_none["backendsAvailable"], [])

    def test_cli_status_smoke_returns_valid_json(self):
        proc = subprocess.run(
            [sys.executable, str(BRIDGE_PATH), "status"],
            capture_output=True,
            text=True,
            timeout=8,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        data = json.loads(proc.stdout)
        self.assertTrue(data["ok"])
        self.assertIn(data["backend"], ("kdeconnect", "valent", "none"))
        self.assertIsInstance(data["devices"], list)
        self.assertIsInstance(data["notifications"], list)


if __name__ == "__main__":
    unittest.main()
