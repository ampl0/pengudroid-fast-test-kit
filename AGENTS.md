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

## Step 4b — how long did it take to boot? (when the clock matters)

`pd-fast.sh` prints one wall-clock number for the whole run. When the question is
**"how fast does this app boot here"** — or you need to see *where* the time goes —
use the stage timer instead:

```bash
scripts/pd-boot-time.sh <app.apk> --name myapp --timeout 90
```

It launches exactly like `pd-fast.sh` but, instead of waiting for a screenshot,
it stamps each boot stage as the marker appears in the launch log:

```
  stage                     at(s) delta(s)
  launch start               0.00     0.00
  art-libs ready             9.28     9.28   # guest libs materialised (I/O-heavy)
  guest bootstrap           16.22     6.94   # ART guest loader ran
  main Looper               25.23     9.01   # apphost main thread up
  ActivityThread            26.18     0.95   # attach() done
  activity host ready       31.86     5.68   # ready to run activities
  first frame (TTFF)        32.08     0.22   # a frame was drawn  == TTFF
```

- **TIME TO FIRST FRAME** is the number to quote for "boot time". Measured here: **~32 s**
  (repeatable to ±0.5 s) — the entire cost is runtime bring-up, not the frame itself.
- On a **crash-on-launch** app the table shows the **last stage reached** and then `-`.
  Example: YTCache reaches `ActivityThread` at 30.3 s, never reaches `activity host ready`,
  no frame → it died inflating its `<WebView>`, which localises the failure to a stage.
- Each run appends one TSV row to `/tmp/pd-boot-time/timings.tsv` for comparison across runs.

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
| "how fast does it boot?" — no number available | `pd-fast.sh` gives only whole-run wall clock | run `pd-boot-time.sh`; quote **TIME TO FIRST FRAME**, not the run total |
| boot timer reports every stage as `-` after ~0.1 s | deadline computed via `print` lost precision (scientific notation) | use `printf "%.3f"` for the deadline (fixed in `pd-boot-time.sh`) |
| `pd-doctor.sh` dies instantly: `AppImage not found` on a fresh machine | only `pd-fast.sh` bootstrapped; static rung assumed setup existed | fixed: `pd-common.sh` gives every rung `ensure_user`/`ensure_appimage` |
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

Measured cold path: **~84 s** on an already-set-up machine (AppImage 28 s + runtime 24 s + doctor 0.8 s + launch 32 s). Rung 3 is ~32 s, not minutes. Static < 1 s · engine seconds · UI ~32 s. **If you're past ~2 min without a static check, stop and do the static check.**

**Naive space** (bare container — no deps, AppImage, runtime or user) is **~193 s** end-to-end, and **apt deps are 104 s of it**. The static rung no longer pays that: `pd-doctor.sh` now bootstraps just the user + AppImage (via `pd-common.sh`) and gives a verdict in **~26 s cold / 0.63 s warm**, without installing `sway`/`imagemagick`/`tesseract`.

**Boot time (TTFF), measured with `pd-boot-time.sh`:** ranges **~6 s (hot page cache) to ~32 s (cold/loaded)** for the same app — the frame itself is always **~0.2 s**, so the variance is all runtime bring-up (`art-libs` + `main Looper`). Quote TTFF with its cache state.
