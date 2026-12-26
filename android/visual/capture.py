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
    ("rooms", "Мира", None),
    ("conversation", "Спасибо, уже открываю", None),
    ("contacts", "Контакты MAX", "Контакты"),
    ("calls", "Звонки MAX", "Звонки"),
    ("settings", "Тема: OLED Black", "Настройки"),
    ("profile", "Дата регистрации:", "Контакты"),
    ("self-profile", "Дата регистрации:", "Настройки"),
    ("incoming", "Входящий звонок. Для ответа откройте приложение MAX.", None),
    ("offline", "Повторить подключение", None),
    ("demo-rooms", "Семейный чат", None),
    ("demo-media", "Макет вложений · недоступно", None),
    ("demo-security", "Макет · Шифрование не активно", None),
    ("demo-profile", "Макет · Дополнительные поля", "Контакты"),
    ("channels", "Кино и музыка", None),
    ("archive-selection", "Выбрано: 1", None),
]


def adb(*args, raw=False):
    data = subprocess.run(["adb", *args], check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE,timeout=25).stdout
    return data if raw else data.decode("utf-8", errors="replace").strip()


def visible_nodes():
    adb("shell", "uiautomator", "dump", DUMP)
    root = ET.fromstring(adb("exec-out", "cat", DUMP, raw=True))
    for n in root.iter("node"):
        if n.get("package") != PKG:
            continue
        coords = list(map(int, re.findall(r"-?\d+", n.get("bounds", ""))))
        if len(coords) != 4 or coords[2] <= coords[0] or coords[3] <= coords[1]:
            continue
        yield n


def matches(n, label, allow_merged=False):
    labels = (n.get("text", ""), n.get("content-desc", ""))
    return any(label in value.splitlines() or (allow_merged and label in value) for value in labels)


def node(label, *, allow_merged=False):
    deadline = time.monotonic() + 55
    while time.monotonic() < deadline:
        try:
            for n in visible_nodes():
                if matches(n, label, allow_merged=allow_merged):
                    return n
        except (ET.ParseError, subprocess.SubprocessError):
            pass
        time.sleep(0.5)
    raise RuntimeError(f"Expected visible ProMax UI not found: {label!r}")


def absent(label, *, anchor):
    # Prove absence only with a real, visible state marker from the same
    # package/hierarchy. Never accept a blank dump or another foreground app.
    deadline = time.monotonic() + 55
    while time.monotonic() < deadline:
        try:
            nodes = list(visible_nodes())
            if any(matches(n, anchor, allow_merged=True) for n in nodes) and not any(
                    matches(n, label, allow_merged=True) for n in nodes):
                return
        except (ET.ParseError, subprocess.SubprocessError):
            pass
        time.sleep(0.5)
    raise RuntimeError(f"Unexpected visible ProMax UI: {label!r} (expected state {anchor!r})")


def center(label, *, allow_merged=False):
    bounds = node(label, allow_merged=allow_merged).get("bounds", "")
    coords = list(map(int, re.findall(r"-?\d+",bounds)))
    if len(coords) != 4:
        raise RuntimeError("Missing accessibility bounds for " + label)
    l, t, r, b = coords
    if r <= l or b <= t:
        raise RuntimeError("Invalid bounds for " + label)
    return str((l+r)//2), str((t+b)//2)


def tap(label, *, allow_merged=False):
    x, y = center(label, allow_merged=allow_merged)
    adb("shell", "input", "tap", x, y)


def long_press(label):
    x, y = center(label, allow_merged=True)
    adb("shell", "input", "swipe", x, y, x, y, "700")


def folder_list():
    node("Архив на устройстве", allow_merged=True)
    node("Каналы", allow_merged=True)
    node("Мира", allow_merged=True)
    # Archived room is deliberately the most recent fixture row. If leaked,
    # it would be at the top of this visible list, never merely off-screen.
    absent("Семейный чат", anchor="Мира")


def open_archive():
    tap("Архив на устройстве", allow_merged=True)
    node("Семейный чат", allow_merged=True)
    absent("Мира", anchor="Семейный чат")


def archive_roundtrip():
    folder_list()
    open_archive()
    long_press("Семейный чат")
    node("Выбрано: 1", allow_merged=True)
    tap("Вернуть")
    node("Архив пуст", allow_merged=True)
    absent("Семейный чат", anchor="Архив пуст")
    tap("Назад")
    node("Семейный чат", allow_merged=True)
    long_press("Семейный чат")
    node("Выбрано: 1", allow_merged=True)
    tap("В архив")
    absent("Семейный чат", anchor="Мира")
    open_archive()


def channel_filter():
    folder_list()
    tap("Группы", allow_merged=True)
    node("Студия", allow_merged=True)
    node("Команда", allow_merged=True)
    absent("Мира", anchor="Студия")
    absent("Семейный чат", anchor="Студия")
    tap("Каналы", allow_merged=True)
    node("Дневник дизайна", allow_merged=True)
    node("Кино и музыка", allow_merged=True)
    absent("Студия", anchor="Дневник дизайна")
    absent("Мира", anchor="Дневник дизайна")
    absent("Семейный чат", anchor="Дневник дизайна")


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
            node("Мира", allow_merged=True)
            tap(tab)
        if scene in ("profile", "demo-profile"):
            node("Контакты MAX", allow_merged=True)
            tap("Мира")
            node("ID MAX: 902", allow_merged=True)
            node("Дата регистрации:", allow_merged=True)
            if scene == "demo-profile":
                node("Био, номер и истории ещё не подключены.", allow_merged=True)
        elif scene == "self-profile":
            node("Мой профиль MAX · ID 901", allow_merged=True)
            tap("Мой профиль MAX · ID 901")
            node("ID MAX: 901", allow_merged=True)
        elif scene == "conversation":
            node("↩ Посмотрим макет вместе?", allow_merged=True)
            node("example.com", allow_merged=True)
            node("Прочитано собеседником", allow_merged=True)
            node("Отправлено, подтверждено MAX", allow_merged=True)
        elif scene == "settings":
            node("Тема: OLED Black", allow_merged=True)
            node("Настройки по ссылке", allow_merged=True)
            node("Мой профиль MAX · ID 901", allow_merged=True)
        elif scene == "demo-media":
            for label in ("Фото", "Видео", "Стикер", "Файл", "Голосовое"):
                node(label, allow_merged=True)
        elif scene == "demo-security":
            node("Пропущенный звонок", allow_merged=True)
        elif scene == "rooms":
            folder_list()
            node("Группа ·", allow_merged=True)
            node("Канал ·", allow_merged=True)
        elif scene == "demo-rooms":
            # Preserve the legacy filename, but render and exercise the real
            # archive model now instead of the former mock archive card.
            archive_roundtrip()
        elif scene == "channels":
            channel_filter()
        elif scene == "archive-selection":
            folder_list()
            open_archive()
            long_press("Семейный чат")
            node("Вернуть", allow_merged=True)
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
        kind = "nonfunctional_design_preview" if scene in {"demo-media","demo-security","demo-profile"} else "native_render"
        records.append(dict(scene=scene, filename=filename, sha256=digest, width=w, height=h, kind=kind))
        print(f"Captured {scene}: {w}x{h}", flush=True)
    manifest = dict(commit=os.environ.get("GITHUB_SHA"), source="Android Emulator / adb screencap",
                    package=PKG, data="synthetic / no network permission",
                    folder_fixture="Synthetic GET272 via actual FolderWire; account-scoped in-memory archive; restore/rearchive and filter interactions asserted",
                    appearance="oled", theme_source="screenshots-only persisted OLED Black preference; actual settings appearance label",
                    system_night_mode=night_mode,
                    api=adb("shell","getprop","ro.build.version.sdk"),
                    model=adb("shell","getprop","ro.product.model"), images=records)
    (OUT / "manifest.json").write_text(json.dumps(manifest,ensure_ascii=False,indent=2),encoding="utf-8")


if __name__ == "__main__":
    capture()
