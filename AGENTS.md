# AGENTS.md — the fast path, for an AI agent

You are an agent with an APK in a headless Linux container. Do these steps **in order** and **stop at the first failure.** Do not skip to step 4.

## Step 0 — classify the problem (30 s)

Read the error / the task. Pick the **lowest viable layer**:

| The question is… | Layer | Go to |
|---|---|---|
| `UnsatisfiedLinkError`, "No implementation found", wrong ABI, signature | static | Step 1 |
| engine produces wrong/empty output, wrong language, garbage | engine | Step 2 |
| app crashes on launch, UI looks wrong, does it render at all | UI | Step 4 |
| taps, mic, playback, network consent | device | Step 5 |

> If the answer is in the artifact's bytes, **never boot a runtime.**

## Step 1 — static checks (< 1 s) — ALWAYS do this

```bash
scripts/pd-doctor.sh <app.apk>     # ~1 s: manifest, ABIs, loadable libs, verdict
scripts/pd-jni-check.sh <app.apk>  # < 1 s: JNI symbol match
```

- **`pd-doctor.sh`** uses PenguDroid's `doctor`. It prints a **verdict** (`runs on ART` / missing ABI / etc.). If the verdict is bad, fix that before launching — you just skipped a full boot.
- If `pd-jni-check.sh` prints **MISSING symbols** → that's your crash. Rename the symbols in the `.so` (or the Java package/class) and rebuild. **Do not launch yet.**
- Also run:
  ```bash
  aapt2 dump badging app.apk | grep native-code
  apksigner verify --print-certs app.apk
  ```

**The #1 real bug this catches:** the `.so` exports `Java_old_pkg_Class_*` but the class is `new.pkg.Class` (e.g. engine built for `dev.tinyasr.app` but app is `dev.goftar.app`). Fix = rebuild the native lib from source with the correct package, for **every** ABI you ship.

## Step 2 — engine correctness on the host (seconds/minutes, NO Android)

If the complaint is about *output* (empty transcript, wrong text), build the engine for the host and feed it a real file — see the companion guide's `tinyasr-verifier.md`. This answers engine questions without any emulation.

## Step 3 — warm the stack (once per machine, then per session)
```bash
scripts/pd-warm.sh save     # ONCE, after a successful launch: AppImage + 2.3 GB runtime
scripts/pd-warm.sh load     # EACH new session: restore in seconds
```

Do **not** let a session re-download 2.3 GB. If you find yourself waiting on a runtime download, you forgot this.

## Step 4 — headless UI (the one command)

```bash
# find the prefs file that selects the screen, if you want multiple tabs
find /home/pengu -path '*shared_prefs*' -name '*.xml'

scripts/pd-fast.sh <app.apk> \
  --tabs 0,1,2,3 \
  --tab-key tab \
  --tab-file /home/pengu/.local/share/pengudroid/data/<pkg>/shared_prefs/<name>.xml
```

Output: `tab0.png … tabN.png`, `tabN.txt` (OCR), `launch-tabN.log`.

Then **read** the result:

```bash
grep -iE 'UnsatisfiedLink|No implementation|ClassCast|FATAL|Unable to start' /tmp/shots/launch-*.log
```

- A crash line → fix it, but **batch all fixes** before relaunching.
- No frame produced → check the log; usually a stage/ABI/permission problem.

## Step 5 — the honest boundary

Headless **cannot** do: taps/clicks, microphone, video playback, window presentation. If the task needs these:
- use a real device / interactive session, or
- say plainly that they are untestable here.

Never claim you "tested the UI" if you only built it. Never claim taps worked.

## Failure → fix map (memorize)

| Symptom | Cause | Fix |
|---|---|---|
| `No implementation found for X.Y.method` | `.so` symbols don't match Java package/class | rebuild lib with correct JNI names (Step 1) |
| `Writable dex file … is not allowed` | APK staged writable | `chmod 444` the APK |
| `process-identity: host UID is root` | ran as root | run as non-root user |
| `UnsupportedOperationException at WebViewFactory.getProvider` | WebView provider missing | install provider (companion guide) |
| `ClassCastException: LinearLayout cannot be cast to TextView` | Java field type ≠ layout tag | match the field type to the layout element |
| `tap` returns Ack but nothing happens | headless has no input focus | drive state via prefs + relaunch (Step 4) |
| shell dies with exit 137 | `pkill -f` matched your own shell | scope kills with `pgrep -u pengu`, kill by PID |
| no frames produced | dump env not set / app didn't reach first frame | set `PENGUDROID_DUMP_FRAME`, check log |
| next boot fails with no clear error after a dozen runs | ~5 GB of leaked `/tmp/pengudroid-art-*` (393 MB each) | reap them; `pd-fast.sh`/`pd-warm.sh` do it automatically |
| AppImage exec error minutes after download | truncated 446 MB download | re-download; the pinned SHA-256 + `--retry` now catch this |
| `tabN.txt` proof is empty | `tesseract` missing (was never checked) | install `tesseract-ocr`; the script now warns instead of writing nothing |

## Do / Don't

- **DO** run the static check first, every time.
- **DO** warm-snapshot; treat 2.3 GB as something you never download twice.
- **DO** prove runtime behavior with an OCR string that is **downstream** of the risky code.
- **DON'T** boot an emulator to read a symbol table.
- **DON'T** script taps headless.
- **DON'T** `pkill -f <appname>`.
- **DON'T** claim more than you verified.

## Time budget

Measured cold path: **~84 s** (AppImage 28 s + runtime 24 s + doctor 0.8 s + launch 32 s). Rung 3 is ~32 s, not minutes. Static < 1 s · engine seconds · UI ~32 s. **If you're past ~2 min without a static check, stop and do the static check.**
