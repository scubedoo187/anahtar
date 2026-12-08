#!/usr/bin/env python3
"""Validate that Anahtar's English and Korean user-facing resources stay aligned."""

from __future__ import annotations

import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MAC_RESOURCES = ROOT / "apps/anahtar-macos/Sources/AnahtarMac/Resources"
BROWSER_LOCALES = ROOT / "apps/anahtar-browser-extension/_locales"


def strings_keys(path: Path) -> set[str]:
    keys: set[str] = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        match = re.match(r'^"([^"\\]+)"\s*=', line.strip())
        if match:
            keys.add(match.group(1))
    return keys


def browser_keys(path: Path) -> set[str]:
    return set(json.loads(path.read_text(encoding="utf-8")))


def require_equal(label: str, english: set[str], korean: set[str]) -> None:
    missing_ko = sorted(english - korean)
    missing_en = sorted(korean - english)
    if missing_ko or missing_en:
        raise SystemExit(
            f"{label} localization keys differ: missing ko={missing_ko}, missing en={missing_en}"
        )


mac_english = strings_keys(MAC_RESOURCES / "en.lproj/Localizable.strings")
require_equal(
    "macOS",
    mac_english,
    strings_keys(MAC_RESOURCES / "ko.lproj/Localizable.strings"),
)
browser_english = browser_keys(BROWSER_LOCALES / "en/messages.json")
require_equal(
    "browser",
    browser_english,
    browser_keys(BROWSER_LOCALES / "ko/messages.json"),
)

swift_sources = "\n".join(
    path.read_text(encoding="utf-8")
    for path in (ROOT / "apps/anahtar-macos/Sources/AnahtarMac").glob("*.swift")
)
used_mac_keys = set(re.findall(r'L10n\.(?:text|format)\("([^"]+)"', swift_sources))
# Settings › Keyboard builds labels as keyboard.action.<KeyAction rawValue>.
keymap_source = (ROOT / "apps/anahtar-macos/Sources/AnahtarKeymap/Keymap.swift").read_text(encoding="utf-8")
key_actions = re.search(r"enum KeyAction[^{]*\{(.*?)\n    public var", keymap_source, re.S).group(1)
used_mac_keys.update(f"keyboard.action.{name}" for name in re.findall(r"^\s*case (\w+)$", key_actions, re.M))
if missing := sorted(used_mac_keys - mac_english):
    raise SystemExit(f"macOS source uses missing localization keys: {missing}")

popup_html = (ROOT / "apps/anahtar-browser-extension/src/popup.html").read_text(encoding="utf-8")
popup_js = (ROOT / "apps/anahtar-browser-extension/src/popup.js").read_text(encoding="utf-8")
used_browser_keys = set(re.findall(r'data-i18n="([^"]+)"', popup_html))
used_browser_keys.update(re.findall(r'localized\("([^"]+)"', popup_js))
if missing := sorted(used_browser_keys - browser_english):
    raise SystemExit(f"browser source uses missing localization keys: {missing}")

english_text = (MAC_RESOURCES / "en.lproj/Localizable.strings").read_text(encoding="utf-8")
for jargon in ("KDBX", "backend", "IPC", "RP ID", "assertion", "credential ID", "counter", "in-memory", "WebAuthn", "proxy", "TOTP"):
    if jargon.lower() in english_text.lower():
        raise SystemExit(f"technical term leaked into normal macOS copy: {jargon}")

print("Localization check: English/Korean keys match and normal macOS copy is jargon-free")
