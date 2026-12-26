# Android UI snapshots

The Android visuals workflow builds the **screenshots** variant and runs the actual Compose activity on a disposable API 35 emulator. It verifies the visible text of every scene before calling `adb exec-out screencap -p`. The app has its own ID, no Internet permission and uses invented local data. Nothing signs in or contacts MAX.

Open the successful workflow run and download **ProMax-Android-Previews**. It contains 15 PNG files and a manifest recording commit, emulator API level, OLED appearance, dimensions, file hashes, and scene kind. Eleven `native_render` screens use the actual UI with synthetic data: phone sign-in, code entry, room list, conversation with quote/link, contacts, call history, settings, contact profile, self profile, incoming call, and offline.

Four `nonfunctional_design_preview` images are deliberately labeled **ДЕМО UI** in the real screenshot-only APK: room/archive design, media cards, security consent/missed-call design, and profile/avatar/story ring/bio/number design. They are proposals, not implemented services. They do not send media, play audio/video, reveal a phone number, open a real archive or story, or establish encryption. The consent controls are disabled. The release manifest does not load this design preview implementation.

To reproduce on a fresh API 35 emulator: build with `gradle assembleScreenshots` in `android/`, install its APK on the emulator, point `ANDROID_SERIAL` at that emulator and run `python3 android/visual/capture.py android-visuals` from the repository root. Do not use this test build for messaging or sign-in.
