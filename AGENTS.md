# AGENTS.md — the fast path, for an AI agent

You are an agent with an APK in a headless Linux container. Do these steps **in order** and **stop at the first failure.** Do not skip to step 4.

## Step 0 — classify the problem (30 s)

Read the error / the task. Pick the **lowest viable layer**:

| The question is… | Layer | Go to |
|---|---|---|
| `UnsatisfiedLinkError`, "No implementation found", wrong ABI, signature | static | Step 1 |
| engine produces wrong/empty output, wrong language, garbage | engine | Step 2 |
| app crashes on launch, UI looks wrong, does it render at all | UI | Step 4 |
| taps, mic, playback, network consent | device **or synth click** | Step 5 |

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

## Step 5 — taps & clicks DO work headless (via synth, not `tap`)

`pengudroid tap` uses kernel **uinput**, which is missing in most containers
(`/dev/uinput` absent, user not in the `input` group) → it silently no-ops while
printing `tapped x,y`. **Do not use it.**

The guest apphost injects **real** MotionEvents from environment variables — no
device, no compositor focus:

```bash
PENGUDROID_SYNTH_CLICK=360,856        # coordinate click (ACTION_DOWN+UP)
PENGUDROID_CLICK_TEXT="شروع"          # click a View by its text label
PENGUDROID_PROBE_VIEWS=1              # dump the view tree
PENGUDROID_TRACE_INPUT=1              # log what got injected
```

or use the wrapper: `scripts/pd-click.sh app.apk --x 360 --y 856` / `--text "ورود"`.

**Traps (see `docs/INPUT-INJECTION.md`):**
- The click fires **once, early in startup** — on a slow app it lands on the loading
  spinner. Prefer `--text` (self-timing) or a **debug-only autopilot** in the app.
- **Compose draws text on a Canvas** → `CLICK_TEXT` finds nothing; use coordinates or
  the autopilot.
- `-> 1 root(s)` in the log = delivered; `found no match` / `0 root(s)` = not.
- Prove the click by a change **downstream** of it (screen differs, a handler log line,
  or a persisted write), never by the exit code.

**Still genuinely cannot** be done headless: microphone, video playback, real window
presentation, network-consent dialogs. For those: real device / interactive Wayland.

Never claim you "tested the UI" if you only built it. Never claim a tap worked unless the
log shows `synthetic action=... root(s)` **and** the screen changed.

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
| "app hangs on the spinner, screen never advances" | frame dumper `EVERY=3` stopped on the first static screen; you're looking at a stale spinner frame | re-run with `PENGUDROID_DUMP_FRAME_EVERY=1`; see `docs/HARNESS-PITFALLS.md` §1 |
| "deadlock / hang" with everything idle | not a hang: main thread in `nativePollOnce`, Room/`arch_disk_io` parked | take a SIGQUIT thread dump; if nothing is blocked it's your measurement (§2) |
| intermittent failures, DB locks, CPU starvation, same app "works then doesn't" | your own leaked guest processes (`launch`→`art-test`→`__art`) all opening the same data dir | kill the guest tree + reap `/tmp/pengudroid-art-*` before every run (§3) |
| `pengudroid ps` / `window` say "nothing running" | `launch` guests run detached from the daemon | confirm liveness by the frame dump or `pgrep -u pengu -f 'pengudroid __art'`; don't trust `ps` (§4) |
| `pengudroid tap` prints `tapped x,y` but nothing happens | uinput absent (`/dev/uinput` missing) — it injected nothing | use `PENGUDROID_SYNTH_CLICK` / `scripts/pd-click.sh`; see `docs/INPUT-INJECTION.md` |
| crash scan matches many lines | you're matching benign noise | grep the exact pattern and exclude `DisplayEventDispatcher`/`berberis: trans#`/lock-verification/mmap warnings (§5) |
| "the fix works" but you only saw it run once | no A/B, no reproduction of the original failure | bisect the resolved classpath + run the same probe on both builds (§6) |
| can't reach an obfuscated crash headless | the path needs UI you can't drive | add a debug-only probe that calls the exact API from the stack (`0x10000` request code, etc.) (§7) |

## Prove it — the four rules

1. **Reproduce the failure first.** A fix is only proven if you showed the *original*
   failure. Bisect to the one thing that differs (`scripts/pd-deps-bisect.sh`), then run
   the **same probe** on both builds.
2. **Point the evidence downstream of the risky code.** A screenshot of a screen that
   renders *after* the code ran; an OCR string only reachable post-success; a DB row
   written. "It didn't crash" proves nothing.
3. **Prefer a hard signal to a soft one.** `IllegalArgumentException: Can only use lower
   16 bits...` reproduced on A and absent on B beats "looks fine now". Grep the exact
   exception.
4. **Clean up before you believe, and before you ship.** Kill your own orphans, reap
   `/tmp`, and `git checkout -- <instrumented files>` so the only diff is the fix.

## Do / Don't

- **DO** run the static check first, every time.
- **DO** warm-snapshot; treat 2.3 GB as something you never download twice.
- **DO** prove runtime behavior with an OCR string that is **downstream** of the risky code.
- **DO** set `PENGUDROID_DUMP_FRAME_EVERY=1` when you care about a specific screen — `EVERY=3` misses static screens and fakes a "hang".
- **DO** SIGQUIT the guest (`kill -QUIT $(pgrep -u pengu -f 'pengudroid __art')`) and read `DALVIK THREADS` before you call anything a hang.
- **DO** prove a dependency fix with the resolved classpath (`scripts/pd-deps-bisect.sh`) **and** a runtime A/B, not the changelog.
- **DON'T** boot an emulator to read a symbol table.
- **DON'T** use `pengudroid tap` (uinput) — use `PENGUDROID_SYNTH_CLICK` / `pd-click.sh`.
- **DON'T** conclude "headless can't tap" — it can; read `docs/INPUT-INJECTION.md`.
- **DON'T** `pkill -f <appname>`.
- **DON'T** leave debug `Log.w`/autopilot `LaunchedEffect` in `main/` — revert with `git checkout -- <file>` before committing.
- **DON'T** claim more than you verified.

## Time budget

Measured cold path: **~84 s** on an already-set-up machine (AppImage 28 s + runtime 24 s + doctor 0.8 s + launch 32 s). Rung 3 is ~32 s, not minutes. Static < 1 s · engine seconds · UI ~32 s. **If you're past ~2 min without a static check, stop and do the static check.**

**Naive space** (bare container — no deps, AppImage, runtime or user) is **~193 s** end-to-end, and **apt deps are 104 s of it**. The static rung no longer pays that: `pd-doctor.sh` now bootstraps just the user + AppImage (via `pd-common.sh`) and gives a verdict in **~26 s cold / 0.63 s warm**, without installing `sway`/`imagemagick`/`tesseract`.

**Boot time (TTFF), measured with `pd-boot-time.sh`:** ranges **~6 s (hot page cache) to ~32 s (cold/loaded)** for the same app — the frame itself is always **~0.2 s**, so the variance is all runtime bring-up (`art-libs` + `main Looper`). Quote TTFF with its cache state.

## Hours-wasters to skip (each cost a real session)

Ordered by how much time they burn:

1. **Believing a "hang" without `EVERY=1` and a thread dump.** A stale frame-dump looks exactly like a frozen app. Cheap checks first: `DUMP_FRAME_EVERY=1`, then SIGQUIT — *then* theorize. (This is the fix for the single longest false trail in the daftar-android session.)
2. **Fighting `pengudroid tap`.** uinput is usually absent; the command lies ("tapped"). Go straight to `PENGUDROID_SYNTH_CLICK` / `pd-click.sh`.
3. **Trying to time one fixed click to a variable-latency screen.** Drive state in-app (debug autopilot) instead of racing the clock.
4. **Re-downloading the runtime.** `pd-warm.sh load` at the top of every session.
5. **Claiming a dependency fix from the changelog.** Resolve it (`pd-deps-bisect.sh`) and A/B it at runtime, or you'll "fix" the wrong thing.
6. **Leaving your own orphans alive.** They make the app look flaky; you then chase a phantom for an hour.
7. **Booting to read a symbol / artifact fact.** Static first, always.
8. **Not reverting debug instrumentation** and committing a `Log.w`/autopilot into release.
