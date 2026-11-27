# Pre-flight checklists

Print this. Every item here is a launch cycle you don't have to pay for.

## A. Before you write ANY automation

- [ ] I read the harness's **limitations** section. (Headless PenguDroid: no tap/key, no window.)
- [ ] I know **which layer** my question belongs to (static / engine / UI / device). See `FAST-TESTING.md`.
- [ ] I'm not booting a runtime to answer a question that's in the artifact's bytes.

## B. Before the first launch (static, all < 1 s)

- [ ] `pd-doctor.sh app.apk` → verdict is `runs on ART` (or you know why not).
- [ ] `pd-jni-check.sh app.apk` → **no MISSING symbols.**
- [ ] `aapt2 dump badging app.apk | grep native-code` → the ABIs you expect.
- [ ] `apksigner verify --print-certs app.apk` → signed as expected.
- [ ] Every `findViewById<T>` in Java matches the layout tag of that id (catches inflate-time `ClassCastException`).
- [ ] If a WebView app: the WebView provider is installed (see the companion guide). If native-only: it isn't needed.
- [ ] App is **staged read-only** (`chmod 444`) — ART rejects writable APKs.
- [ ] You will run the app as a **non-root** user — PenguDroid rejects root.

## C. Before launching the headless stack

- [ ] Runtime is **warm** (`pd-warm.sh load`) — otherwise you'll wait on 2.3 GB.
- [ ] `sway` is running for the app user (`pgrep -u pengu -x sway`).
- [ ] `XDG_RUNTIME_DIR` exists, mode 700, owned by the app user.
- [ ] `LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe` exported.
- [ ] `PENGUDROID_DUMP_FRAME` + `PENGUDROID_DUMP_FRAME_EVERY` set (so you can *see* the result).
- [ ] No leaked `/tmp/pengudroid-art-*` dirs piling up (393 MB each; `pd-fast.sh` reaps them, but check `df -h /tmp` if you launch by hand).

## D. Killing processes (do this safely)

- [ ] I am NOT using `pkill -9 -f <appname>`.
- [ ] I scope with `-u`: `pgrep -u pengu -f "AppImage --cli"`.
- [ ] I kill **by PID**, not by pattern, and never from a shell whose text mentions the pattern.

## E. Reading the result

- [ ] Newest frame converted + OCR'd (`capture_frames.sh` / `pd-fast.sh`).
- [ ] OCR contains a string that is **downstream of the risky code** (proof it ran).
- [ ] `grep -iE 'UnsatisfiedLink|No implementation|ClassCast|FATAL' launch.log` → empty.
- [ ] I captured **all** screens I claim to have captured (not just the first).

## F. Honesty checks

- [ ] Did I actually run it, or just build it? Say which.
- [ ] For anything I couldn't test (mic, taps, playback), did I say so explicitly?
- [ ] Is my "proof" a real downstream signal, or just "it didn't crash"?
