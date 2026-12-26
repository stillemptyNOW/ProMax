# Android UI snapshots

The Android visuals workflow builds the **screenshots** variant and runs the actual Compose activity on a disposable API 35 emulator. It verifies the visible text of every scene before calling `adb exec-out screencap -p`. The app has its own ID, no Internet permission and uses invented local data. Nothing signs in or contacts MAX.

Open the successful workflow run and download **ProMax-Android-Previews**. It contains nine PNG files and a manifest recording commit, emulator API level, dimensions, and file hashes. The states are phone sign-in, code entry, rooms, conversation, contacts, call history, settings, incoming call and offline. There is currently no standalone Android contact profile to capture; the Contacts tab is not a profile screen.

To reproduce on a fresh API 35 emulator: build with `gradle assembleScreenshots` in `android/`, install its APK on the emulator, point `ANDROID_SERIAL` at that emulator and run `python3 android/visual/capture.py android-visuals` from the repository root. Do not use this test build for messaging or sign-in.
