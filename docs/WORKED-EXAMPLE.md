# Worked example: the goftar case, run with this toolkit

This is the real case this repo was built from. The app is [`ampl0/goftar`](https://github.com/ampl0/goftar) — an offline speech-to-text app that crashed with:

```
java.lang.UnsatisfiedLinkError: No implementation found for
  int dev.goftar.app.TinyAsr.nativePinFast()
  int dev.goftar.app.TinyAsr.nativeLoadPaths(java.lang.String)
```

Below is the fast path that was actually used to verify the fixed build, with the wall-clock times.

---

## What was wrong (found statically, < 1 s)

The bundled `.so` exported symbols for the **old** package:

```
Java_dev_tinyasr_app_TinyAsr_*      # what the .so had
Java_dev_goftar_app_TinyAsr_*       # what the app needs
```

```bash
$ scripts/pd-jni-check.sh goftar-bundled-v4.1.apk
...
!! MISSING symbols (these WILL crash with UnsatisfiedLinkError):
   Java_dev_goftar_app_TinyAsr_nativePinFast
   Java_dev_goftar_app_TinyAsr_nativeLoadPaths
   ...
VERDICT: JNI MISMATCH — fix symbols before wasting a runtime launch.
```

Fix: rebuild `libtinyasr_jni.so` from source with the JNI bridge renamed to `dev.goftar.app`, for **both** `arm64-v8a` and `x86_64`. After the fix:

```bash
$ scripts/pd-jni-check.sh goftar-bundled-v4.1.apk
== .../lib/arm64-v8a/libtinyasr_jni.so ==
  java symbols: 18
  OK: every Java native declaration has a matching exported symbol
== .../lib/x86_64/libtinyasr_jni.so ==
  java symbols: 18
  OK: every Java native declaration has a matching exported symbol
VERDICT: JNI symbols look consistent.
```

## Runtime verification (measured)

With the runtime warm, one command captures every tab. Measured on a fresh container after a full teardown:

```bash
# cold: nothing but a fresh box
time scripts/pd-fast.sh /tmp/goftar-bundled.apk --tabs 3 --out /tmp/coldtest/shots
# real  0m32.450s   (sway from zero + APK staging + launch + first frame + OCR)

# warm: all four tabs, one launch each
time SKIP_INSTALL=1 scripts/pd-fast.sh goftar-bundled-v4.1.apk \
  --tabs 0,1,2,3 \
  --out /tmp/shots \
  --tab-key tab \
  --tab-file /home/pengu/.local/share/pengudroid/data/dev.goftar.app/shared_prefs/tinyasr.xml
# ~29 s per tab (4 launches, one per tab)
```

Full cold path — AppImage download (28 s) + 2.3 GB runtime (24 s) + doctor (0.8 s) + first screenshot (32 s) — lands at **~84 s from an empty machine to a verified frame**.

Output: `tab0.png … tab3.png`, each 720×1280, all four distinct, plus OCR `.txt` and a `launch-tabN.log` per run.

### The screenshots

| Transcribe | Queue | Keyboard | Settings |
|---|---|---|---|
| ![transcribe](screenshots/01-transcribe.png) | ![queue](screenshots/02-queue.png) | ![keyboard](screenshots/03-keyboard.png) | ![settings](screenshots/04-settings.png) |

### The proof, not just "it didn't crash"

The strongest evidence is a string that is **only reachable after the risky native code runs**. The Settings screen OCR contains:

```
fa.tzf - VAD ok
```

That line is rendered only when `nativeLoadPaths()`, `nativeLangCount()` and the native engine free all succeed. Cropped from `screenshots/04-settings.txt`:

```
    MODEL & LANGUAGE
    What the engine listens in
    fa.tzf
    LANGUAGE
    Auto (all languages)
    fa.tzf - VAD ok          <-- native path executed successfully
    Import models Remove models
```

Plus, every run's log is clean:

```bash
$ grep -iE 'UnsatisfiedLink|No implementation|ClassCast|FATAL|Unable to start' launch-*.log
  (clean — no crash lines)

$ grep -c "activity host ready" launch-tab*.log
launch-tab0.log: 1
launch-tab1.log: 1
launch-tab2.log: 1
launch-tab3.log: 1
```

## The second crash — found only by running

After the JNI fix, the app still crashed once:

```
java.lang.ClassCastException: android.widget.LinearLayout cannot be cast to android.widget.TextView
```

That is a *runtime* bug (a Java field declared `TextView` but assigned a `LinearLayout` from the layout), so it genuinely needed a launch to see. It also could have been caught statically by diffing `findViewById<T>` against the layout tags — see `docs/FAST-TESTING.md` rung 1. After fixing the field type, the runs above are clean.

## Honest boundaries for this case

- **No taps.** Headless PenguDroid does not deliver input, so tab switching was done by writing the `tab` preference and relaunching. The screenshots above are the real UI, but no click ever happened.
- **No microphone.** Recording/live transcription could not be exercised in this environment.
- Those two are why rung 4 (real device) exists. Everything else — boot, render, native engine init, all four screens — is genuinely verified here.

---

**The contrasting case:** [`WORKED-EXAMPLE-YTCACHE.md`](WORKED-EXAMPLE-YTCACHE.md) shows the toolkit
giving the *opposite* verdict — a released APK whose static rung says "this needs a WebView provider
you don't host", so the launch is predicted to fail and does. Same lesson from the other side: read
the cheap rung first.
