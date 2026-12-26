"""Capture and verify the actual ProMax Compose UI on a disposable Android emulator."""
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

PKG = "io.github.stillemptynow.promax.preview.screenshots"
ACTIVITY = PKG + "/io.github.stillemptynow.promax.MainActivity"
DUMP = "/data/local/tmp/promax-visual-ui.xml"
OUT = Path(sys.argv[1] if len(sys.argv) > 1 else "android-visuals")
SCENES = [
    ("login", "Вход в MAX", None),
    ("code", "Код подтверждения", None),
    ("rooms", "Демо-диалог", None),
    ("conversation", "Посмотрим макет вместе?", None),
    ("contacts", "Контакты MAX", "Контакты"),
    ("calls", "Звонки MAX", "Звонки"),
    ("settings", "ProMax 0.1.0 Beta", "Настройки"),
    ("incoming", "Входящий звонок. Для ответа откройте приложение MAX.", None),
    ("offline", "Повторить подключение", None),
]


def adb(*args, raw=False):
    data = subprocess.run(["adb", *args], check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE,timeout=25).stdout
    return data if raw else data.decode("utf-8", errors="replace").strip()


def node(label, *, allow_merged=False):
    deadline = time.monotonic() + 55
    while time.monotonic() < deadline:
        try:
            adb("shell", "uiautomator", "dump", DUMP)
            root = ET.fromstring(adb("exec-out", "cat", DUMP, raw=True))
            for n in root.iter("node"):
                if n.get("package") != PKG:
                    continue
                labels = (n.get("text", ""), n.get("content-desc", ""))
                if any(label in value.splitlines() or (allow_merged and label in value)
                       for value in labels):
                    return n
        except (ET.ParseError, subprocess.SubprocessError):
            pass
        time.sleep(0.5)
    raise RuntimeError(f"Expected visible ProMax UI not found: {label!r}")


def tap(label):
    bounds = node(label).get("bounds", "")
    coords = list(map(int, re.findall(r"-?\d+",bounds)))
    if len(coords) != 4:
        raise RuntimeError("Missing accessibility bounds for " + label)
    l, t, r, b = coords
    if r <= l or b <= t:
        raise RuntimeError("Invalid bounds for " + label)
    adb("shell", "input", "tap", str((l+r)//2), str((t+b)//2))


def capture():
    if adb("shell", "getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Only run this capture on a disposable Android emulator.")
    if adb("shell", "pm", "path", PKG).startswith("package:") is False:
        raise RuntimeError("Install the isolated screenshots APK first.")
    # On a verified disposable emulator, use the requested dark system appearance.
    adb("shell", "cmd", "uimode", "night", "yes")
    night_mode = adb("shell", "cmd", "uimode", "night")
    if night_mode != "Night mode: yes":
        raise RuntimeError(f"Could not enable dark system appearance: {night_mode!r}")
    OUT.mkdir(parents=True, exist_ok=True)
    records, hashes = [], set()
    for scene, marker, tab in SCENES:
        adb("shell", "am", "force-stop", PKG)
        launch = adb("shell", "am", "start", "-W", "-n", ACTIVITY,
                     "--es", "visual_scene",scene)
        if "Status: ok" not in launch:
            raise RuntimeError(f"{scene}: activity did not start: {launch}")
        if tab:
            node("Демо-диалог", allow_merged=True)
            tap(tab)
        node(marker, allow_merged=True)  # Match semantic text in the actual app, not a fixed sleep.
        png = adb("exec-out","screencap","-p",raw=True)
        if png[:8] != b"\x89PNG\r\n\x1a\n" or png[12:16] != b"IHDR":
            raise RuntimeError(f"{scene}: invalid PNG")
        w, h = struct.unpack(">II", png[16:24])
        if w < 320 or h <= w or len(png) < 4096:
            raise RuntimeError(f"{scene}: unexpected screenshot geometry/size")
        digest = hashlib.sha256(png).hexdigest()
        if digest in hashes:
            raise RuntimeError(f"{scene}: duplicate screenshot")
        hashes.add(digest)
        filename = f"{scene}.png"
        (OUT / filename).write_bytes(png)
        records.append(dict(scene=scene, filename=filename, sha256=digest, width=w, height=h))
        print(f"Captured {scene}: {w}x{h}", flush=True)
    manifest = dict(commit=os.environ.get("GITHUB_SHA"), source="Android Emulator / adb screencap",
                    package=PKG, data="synthetic / no network permission",
                    appearance="dark", system_night_mode=night_mode,
                    api=adb("shell","getprop","ro.build.version.sdk"),
                    model=adb("shell","getprop","ro.product.model"), images=records)
    (OUT / "manifest.json").write_text(json.dumps(manifest,ensure_ascii=False,indent=2),encoding="utf-8")


if __name__ == "__main__":
    capture()
