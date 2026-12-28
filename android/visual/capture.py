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
    ("parity-conversation", "До встречи!", None),
    ("contacts", "Контакты MAX", "Контакты"),
    ("calls", "Звонки MAX", "Звонки"),
    ("settings", "Настройки по ссылке", "Настройки"),
    ("profile", "Дата регистрации", "Контакты"),
    ("self-profile", "Дата регистрации", "Настройки"),
    ("incoming", "Входящий звонок. Для ответа откройте приложение MAX.", None),
    ("offline", "Повторить подключение", None),
    ("demo-rooms", "Семейный чат", None),
    ("demo-media", "Макет вложений · недоступно", None),
    ("demo-security", "Макет · Шифрование не активно", None),
    ("demo-profile", "Макет · Дополнительные поля", "Контакты"),
    ("channels", "Кино и музыка", None),
    ("archive-selection", "Выбрано: 1", None),
    ("badge-optin", "Ожидается отдельная авторизация ProMax", "Настройки"),
    ("badge-confirmed", "Участник ProMax", "Настройки"),
    ("badge-revoked", "Значок скрыт", "Настройки"),
]


def adb(*args, raw=False):
    data = subprocess.run(["adb", *args], check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE,timeout=25).stdout
    return data if raw else data.decode("utf-8", errors="replace").strip()


# Only one recovery is permitted for the entire disposable AVD run.
# Run #16 diagnostics showed the actual ProMax login resumed behind a
# background Pixel Launcher ANR, not a ProMax crash or missing login UI.
launcher_recoveries = 0


def read_hierarchy():
    adb("shell", "uiautomator", "dump", DUMP)
    return ET.fromstring(adb("exec-out", "cat", DUMP, raw=True))


def bounds(n):
    coords = list(map(int, re.findall(r"-?\d+", n.get("bounds", ""))))
    if len(coords) != 4 or coords[2] <= coords[0] or coords[3] <= coords[1]:
        return None
    return coords


def focus_state():
    window = adb("shell", "dumpsys", "window").splitlines()
    activity = adb("shell", "dumpsys", "activity", "activities").splitlines()

    def single(lines, key):
        selected = [line.strip() for line in lines if line.strip().startswith(key)]
        return selected[0] if len(selected) == 1 else ""

    return (single(window, "mCurrentFocus="), single(window, "mFocusedApp="),
            single(activity, "topResumedActivity="))


def target_resumed(state):
    exact_activity = r"\bu0 " + re.escape(ACTIVITY) + r"(?=[ }])"
    return bool(re.search(exact_activity, state[1]) and re.search(exact_activity, state[2]))


def target_foreground(state):
    exact_package = r"\bu0 " + re.escape(PKG) + r"(?=[/ }])"
    return target_resumed(state) and bool(re.search(exact_package, state[0]))


def launcher_anr_focus(state):
    exact_launcher = r"\bu0 Application Not Responding: com\.google\.android\.apps\.nexuslauncher(?=[ }])"
    return target_resumed(state) and bool(re.search(exact_launcher, state[0]))


def recover_launcher_anr(root, state=None):
    global launcher_recoveries
    # Match the actual Android system dialog, not a generic "Close app" label,
    # and never click a ProMax ANR, permission dialog, or another system app.
    title = [n for n in root.iter("node") if n.get("package") == "android"
             and n.get("resource-id") == "android:id/alertTitle"
             and n.get("text") == "Pixel Launcher isn't responding" and bounds(n)]
    close = [n for n in root.iter("node") if n.get("package") == "android"
             and n.get("resource-id") == "android:id/aerr_close"
             and n.get("text") == "Close app" and n.get("clickable") == "true"
             and n.get("enabled") == "true" and bounds(n)]
    if len(title) != 1 or len(close) != 1:
        return False
    if state is None:
        state = focus_state()
    if not launcher_anr_focus(state):
        return False
    if adb("shell", "getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Launcher recovery refused outside a disposable emulator.")
    if launcher_recoveries != 0:
        raise RuntimeError("Pixel Launcher ANR repeated after the single allowed recovery.")
    # Recheck the focused process immediately before the exact system action.
    if not launcher_anr_focus(focus_state()):
        return False
    l, t, r, b = bounds(close[0])
    launcher_recoveries += 1
    adb("shell", "input", "tap", str((l+r)//2), str((t+b)//2))
    print("Dismissed exact background Pixel Launcher ANR on disposable AVD; requiring real ProMax focus and UI.", flush=True)
    return True


def ensure_foreground():
    deadline = time.monotonic() + 35
    state = ("", "", "")
    while time.monotonic() < deadline:
        try:
            state = focus_state()
            if target_foreground(state):
                return
            if launcher_anr_focus(state):
                recover_launcher_anr(read_hierarchy(), state)
        except (ET.ParseError, subprocess.SubprocessError):
            pass
        time.sleep(0.5)
    raise RuntimeError(f"Expected screenshot MainActivity foreground, observed {state!r}")


def visible_nodes():
    root = read_hierarchy()
    if recover_launcher_anr(root):
        return
    for n in root.iter("node"):
        if n.get("package") == PKG and bounds(n):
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
    node("ProMax", allow_merged=True)
    node("Локальные заметки", allow_merged=True)
    node("Архив чатов", allow_merged=True)
    node("Каналы", allow_merged=True)
    node("Мира", allow_merged=True)
    # Archived room is deliberately the most recent fixture row. If leaked,
    # it would be at the top of this visible list, never merely off-screen.
    absent("Семейный чат", anchor="Мира")


def open_archive():
    tap("Архив чатов", allow_merged=True)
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


def loaded_chat_search_roundtrip():
    # The screenshot APK has no Internet permission. Exercise the real local
    # search in its existing conversation, never inject or claim server hits.
    hint = "Поиск по чату"
    close = "Закрыть поиск"
    found = "Посмотри, здесь собрала всё:"
    unrelated = "Спасибо, уже открываю"
    quote = "Цитата: Посмотрим макет вместе?"
    empty = "Сообщения не найдены"
    older = "Напишу, когда поеду."

    def reveal_latest(anchor):
        # Reverse LazyColumn deliberately retains the matched row's key when
        # the full history returns. With IME open, newer rows can therefore
        # be below the viewport. Prove actual restoration and scroll inside
        # the one native message viewport, rather than weakening assertions.
        node(anchor, allow_merged=True)
        for _ in range(3):
            nodes = list(visible_nodes())
            if any(matches(n, unrelated, allow_merged=True) for n in nodes):
                return
            viewports = [bounds(n) for n in nodes if n.get("scrollable") == "true"]
            if len(viewports) != 1:
                raise RuntimeError("Expected one native conversation scroll viewport")
            l, t, r, b = viewports[0]
            x, h = (l+r)//2, b-t
            adb("shell", "input", "swipe", str(x), str(t+h*4//5),
                str(x), str(t+h//5), "350")
            time.sleep(0.5)
        node(unrelated, allow_merged=True)

    def open_search():
        tap("Открыть пользователя", allow_merged=True)
        tap(hint, allow_merged=True)
        node(close, allow_merged=True)
        node(hint, allow_merged=True)

    def assert_chat_restored():
        node("Открыть пользователя", allow_merged=True)
        node(found, allow_merged=True)
        absent(close, anchor=found)
        reveal_latest(found)
        node(quote, allow_merged=True)
        node(found, allow_merged=True)
        absent(close, anchor=unrelated)

    open_search()
    # Case-insensitive match for one existing URL. Check the message body,
    # not merely the same text in the editable query field.
    tap(hint, allow_merged=True)
    term = "EXAMPLE.COM"
    adb("shell", "input", "text", term)
    node(term, allow_merged=True)
    node(found, allow_merged=True)
    absent(unrelated, anchor=found)
    absent(quote, anchor=found)

    # Clear the actual editable field using native input, while still in
    # search. The unrelated message and old history must reappear.
    adb("shell", "input", "keyevent", "KEYCODE_MOVE_END", *(["KEYCODE_DEL"] * len(term)))
    node(hint, allow_merged=True)
    # The actual red CI dump showed this older nonmatching row and its quote
    # restored while the newest row was below the IME-constrained viewport.
    node(older, allow_merged=True)
    node(quote, allow_merged=True)
    node(found, allow_merged=True)
    absent("Искать на сервере MAX", anchor=older)
    reveal_latest(older)
    node(unrelated, allow_merged=True)

    tap(hint, allow_merged=True)
    nonmatch = "no-match-48129"
    adb("shell", "input", "text", nonmatch)
    node(nonmatch, allow_merged=True)
    node(empty, allow_merged=True)
    absent(found, anchor=empty)
    absent(unrelated, anchor=empty)

    # The header back button must close search, not leave the conversation.
    tap("Назад", allow_merged=True)
    assert_chat_restored()
    open_search()
    # Reopening must begin empty, and system Back (no focused text field)
    # must return to the same conversation too.
    absent(nonmatch, anchor=hint)
    node(unrelated, allow_merged=True)
    adb("shell", "input", "keyevent", "KEYCODE_BACK")
    assert_chat_restored()


def capture():
    global launcher_recoveries
    launcher_recoveries = 0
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
        ensure_foreground()
        if tab:
            node("Мира", allow_merged=True)
            tap(tab)
        if scene in ("profile", "demo-profile"):
            node("Контакты MAX", allow_merged=True)
            tap("Мира")
            node("ID MAX: 902", allow_merged=True)
            node("Дата регистрации", allow_merged=True)
            if scene == "demo-profile":
                node("Био, номер и истории ещё не подключены.", allow_merged=True)
        elif scene == "self-profile":
            node("Мой профиль MAX · ID 901", allow_merged=True)
            tap("Мой профиль MAX · ID 901")
            node("ID MAX: 901", allow_merged=True)
        elif scene == "parity-conversation":
            for label in ("Алиса", "Хорошо, жду", "До встречи!", "Подожди у входа", "Отправлено, подтверждено MAX",
                          "Автор цитаты: Алиса", "Цитата: Напиши, когда будешь рядом"):
                node(label, allow_merged=True)
            tap("Открыть пользователя", allow_merged=True)
            tap("Поиск по чату", allow_merged=True)
            node("Поиск по чату", allow_merged=True)
            tap("Закрыть поиск", allow_merged=True)
            node("Автор цитаты: Алиса", allow_merged=True)
        elif scene == "conversation":
            node("Цитата: Посмотрим макет вместе?", allow_merged=True)
            node("example.com", allow_merged=True)
            node("Прочитано собеседником", allow_merged=True)
            node("Отправлено, подтверждено MAX", allow_merged=True)
            loaded_chat_search_roundtrip()
        elif scene == "settings":
            tap("Оформление", allow_merged=True)
            node("OLED Black использует чёрный фон.", allow_merged=True)
            node("Порядок вкладок", allow_merged=True)
            adb("shell", "input", "keyevent", "KEYCODE_BACK")
            tap("Поиск в настройках")
            node("Найти настройку", allow_merged=True)
            adb("shell", "input", "keyevent", "KEYCODE_BACK")
            node("Настройки по ссылке", allow_merged=True)
            node("Мой профиль MAX · ID 901", allow_merged=True)
        elif scene.startswith("badge-"):
            tap("ProMax", allow_merged=True)
            tap("Значок ProMax", allow_merged=True)
            node("Тестовые данные · без сети", allow_merged=True)
            node("Значок скрыт", allow_merged=True)
            tap("Показывать значок ProMax", allow_merged=True)
            node("Ожидается отдельная авторизация ProMax", allow_merged=True)
            if scene != "badge-optin":
                tap("Подтвердить в тестовом сеансе", allow_merged=True)
                node("Показ включён", allow_merged=True)
                node("Участник ProMax", allow_merged=True)
                if scene == "badge-revoked":
                    tap("Показывать значок ProMax", allow_merged=True)
                    node("Значок скрыт", allow_merged=True)
                    absent("Участник ProMax", anchor="Значок скрыт")
                    absent("Показ включён", anchor="Значок скрыт")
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
        ensure_foreground()
        node(marker, allow_merged=True)  # Require genuine visible app semantics after any recovery.
        png = adb("exec-out","screencap","-p",raw=True)
        if not target_foreground(focus_state()):
            raise RuntimeError(f"{scene}: foreground changed during screenshot")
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
                    launcher_anr_recoveries=launcher_recoveries,
                    folder_fixture="Synthetic GET272 via actual FolderWire; account-scoped in-memory archive; restore/rearchive and filter interactions asserted",
                    badge_fixture="Synthetic opt-in, independently scoped fictitious service response and revoke; no network or MAX mapping",
                    appearance="oled", theme_source="screenshots-only persisted OLED Black preference; OLED-only explanatory text on actual appearance page",
                    system_night_mode=night_mode,
                    viewport_density=adb("shell","wm","density"), viewport_size=adb("shell","wm","size"),
                    font_scale=adb("shell","settings","get","system","font_scale"),
                    api=adb("shell","getprop","ro.build.version.sdk"),
                    model=adb("shell","getprop","ro.product.model"), images=records)
    (OUT / "manifest.json").write_text(json.dumps(manifest,ensure_ascii=False,indent=2),encoding="utf-8")


if __name__ == "__main__":
    capture()
