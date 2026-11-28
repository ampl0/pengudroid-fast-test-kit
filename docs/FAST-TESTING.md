# Fast testing strategy for Android APKs, headless

The core idea: **climb a ladder of test layers, cheapest first, and stop at the first red rung.** Most "the app is broken" questions are answered on rung 1 or 2, with **no emulation at all.**

```
rung 4  real device / interactive Wayland   mic, playback, consent      minutes  (only if needed)
rung 3  PenguDroid headless UI              boot + render + clicks      ~32 s cold, ~29 s/tab
rung 2  host-side engine harness            the engine's actual output  seconds
rung 1  static artifact checks              JNI/ABI/manifest/doctor     < 1 s
```

> Measured, not guessed: cold start → first screenshot is **~84 s** (AppImage 28 s + runtime 24 s + doctor 0.8 s + launch 32 s). After a warm snapshot, rung 3 is seconds, offline.

---

## Rung 1 — static checks (`pd-jni-check.sh`, `pd-doctor.sh`)

Two independent < 1 s checks. Do both.

**1a. `pd-doctor.sh` — "can this APK even run here?" (~1 s)**

PenguDroid's own pre-flight: manifest, ABIs, which native libs load on the host, graphics/audio availability, DEX size, and a plain **verdict**.

```bash
scripts/pd-doctor.sh app.apk
# verdict: runs on ART (pengudroid launch)
# ABIs:             arm64-v8a, x86_64
# loadable (host):  1/2
```

If the verdict is bad (missing ABI, nothing loadable), fix that **before** launching. This alone replaces a full boot for a whole class of questions.

**1b. `pd-jni-check.sh` — JNI symbol correctness (< 1 s)**

Catches the single most common native-app crash: **JNI symbol name mismatch.**

```bash
scripts/pd-jni-check.sh app/build/outputs/apk/bundled/release/app-bundled-release.apk
```

It:
1. unzips `lib/<abi>/*.so` from the APK,
2. parses your Java sources for `native` declarations → expected `Java_<pkg>_<Class>_<method>` symbols,
3. diffs expected vs exported with `llvm-nm`,
4. prints any MISSING symbols — those are exactly what produce `UnsatisfiedLinkError: No implementation found`.

Also worth doing statically (all instant):

```bash
# ABIs actually packaged
aapt2 dump badging app.apk | grep native-code

# is it signed, and by what
apksigner verify --print-certs app.apk

# pairwise: every findViewById<T> must match the layout tag for that id
grep -n "findViewById" app/src/main/java/**/*.java
grep -n "android:id="   app/src/main/res/layout/*.xml
```

> The `findViewById` vs layout-tag diff is how you catch `ClassCastException`-on-inflate *without* booting — the exact class of bug that otherwise costs a full relaunch to find.

## Rung 2 — host-side engine harness (no Android)

If the question is "does the engine produce correct output?" (empty transcript, wrong language, garbage text), **do not boot Android.** Compile the same engine for your host and feed it a real audio file.

See `ampl0/pengudroid-colab-guide` → `docs/tinyasr-verifier.md` for a worked harness (`tinyasr-verify.c` + `tinyasr-verify.sh`). Pattern:

```bash
cargo build --release --features c-api        # engine -> libtinyasr.a
cc verify.c target/release/libtinyasr.a -lpthread -ldl -lm -o verify
./verify.sh sample.wav auto                    # prints per-language output
```

This ran in **seconds** and answered a question that a full Android boot answered in minutes. Generalize the idea: **any logic that isn't UI should be testable on the host.**

## Rung 3 — headless UI via PenguDroid (`pd-fast.sh`)

Only when the question is genuinely about the UI: does it boot, render, and survive its first screen(s).

```bash
# one-time
scripts/pd-warm.sh save

# per session
scripts/pd-warm.sh load
scripts/pd-fast.sh app.apk --tabs 0,1,2,3 --tab-key tab --tab-file /path/to/prefs.xml
```

It handles, in one shot, the steps that are easy to get wrong individually:
- creates the non-root user,
- installs the AppImage + runtime (**from cache if warm**),
- starts headless sway idempotently,
- **stages the APK read-only** (`chmod 444`) — ART rejects writable APKs,
- launches with frame-dump env,
- waits for the first frame, screenshots it, OCRs it,
- repeats per tab by editing the prefs file and relaunching,
- kills the app cleanly (without self-matching).

Output: `tab0.png … tab3.png` + `tabN.txt` OCR + `launch-tabN.log`.

### Why "prefs file + relaunch" (and when to use real clicks instead)

Headless PenguDroid **can** inject input, but not the way you'd guess:

- `pengudroid tap` (kernel uinput) is **unavailable** in most containers — it no-ops.
- The **guest apphost injects real MotionEvents** from env vars:
  `PENGUDROID_SYNTH_CLICK=x,y` (coordinate) and `PENGUDROID_CLICK_TEXT=label`
  (View-based apps). Wrap it with `scripts/pd-click.sh`. See `docs/INPUT-INJECTION.md`.

Even so, **state + relaunch is often the cheapest path** when the app persists which
screen it shows — no timing, no coordinates:

```bash
# find it
find /home/pengu -path '*shared_prefs*' -name '*.xml'
# set it (example: tab index)
sed -i 's/name="tab" value="[0-9]*"/name="tab" value="1"/' .../tinyasr.xml
```

`pd-fast.sh --tabs` automates exactly this loop. **Reach for synth clicks when the app
does NOT persist the state you need** (e.g. an in-memory onboarding step) — then read
`INPUT-INJECTION.md` for the timing traps before you script it.

## Rung 4 — real device / interactive session

For: microphone, video playback, real network-consent dialogs, and any interaction the
synth path can't reach. Options:
- a real phone (`adb install` + `adb shell input tap`),
- an interactive Wayland desktop (PenguDroid's normal mode),
- a cloud device farm.

Don't burn time trying to make rung 3 do rung 4's job — but do reach for rung 3's
**synth clicks** before you assume an interaction needs a device.

---

## Verification, concretely: how to *prove* it works

"I captured a screenshot" is weak. Stronger evidence, cheapest first:

1. **Symbol diff passes** → the link-time crash is impossible (rung 1).
2. **Engine harness prints expected text** → the engine is correct (rung 2).
3. **Screenshot OCR contains a string only reachable after the risky code ran.**
   Example: an app whose Settings shows `fa.tzf · VAD ok` *only after* `nativeLoadPaths()` + `nativeLangCount()` + `nativeFree()` all succeed. That OCR line is **runtime proof the native path executed**, not just that the UI didn't crash. Pick a status string that is downstream of the code you're worried about.
4. **Log shows no `UnsatisfiedLinkError`/`FATAL`/`ClassCastException`** across the run.

```bash
grep -iE 'UnsatisfiedLink|No implementation|ClassCast|FATAL|Unable to start' /tmp/shots/launch-*.log
```

---

## Wall-clock budget (measured on a fresh container)

| rung | measured | if it's taking longer |
|------|----------|----------------------|
| 1 static | < 1 s (0.08 s JNI, 0.63 s doctor warm) | you're over-thinking |
| 2 engine | seconds | check cargo cache / prebuilt `.a` |
| 3 headless UI | TTFF **6–32 s** (page-cache dependent), ~2 s/tab after | is the runtime warm? is `/tmp/pengudroid-art-*` filling the disk? |
| 4 device | n/a | may be unavailable — that's allowed |

**Two different "cold" numbers, don't confuse them:**

- **~84 s** — cold *session* on a machine where the kit was already set up (AppImage + deps + runtime present). This is the number to optimise for day-to-day use.
- **~193 s (3m13s)** — truly **naive space** (bare container: no deps, no AppImage, no runtime, no user). Breakdown: **apt deps 104 s** + AppImage download 12 s + first extract 33 s + runtime 11 s + launch 32 s. The 104 s apt step is the single biggest cost, and the static rung now avoids it entirely.

If you're past ~2 minutes and haven't done rung 1, **stop and go do rung 1.**

### Boot time, decomposed (rung 3)

`pd-fast.sh` gives you one wall number for the whole run. When *boot time itself* is the
question — or you need to know **where** the seconds go — use `pd-boot-time.sh`, which
stamps each stage as it appears in the launch log:

```bash
scripts/pd-boot-time.sh <app.apk> --name myapp
```

Measured on goftar (x86_64, no GPU, llvmpipe). **TTFF is I/O-bound and moves a lot with
page-cache state** — two runs of the *same* APK on the *same* machine:

| stage | cold-ish (s) | Δ | warm (s) | Δ | what it is |
|---|---|---|---|---|---|
| launch start | 0.00 | 0.00 | 0.00 | 0.00 | `AppImage --cli launch` begins |
| art-libs ready | 9.28 | 9.28 | 1.38 | 1.38 | guest libs materialised into `/tmp/pengudroid-art-*` (I/O-heavy) |
| guest bootstrap | 16.22 | 6.94 | 2.71 | 1.33 | ART guest loader has run |
| main Looper | 25.23 | 9.01 | 4.24 | 1.53 | apphost main thread + Looper up |
| ActivityThread | 26.18 | 0.95 | 4.46 | 0.22 | `ActivityThread.attach()` done |
| activity host ready | 31.86 | 5.68 | 6.38 | 1.92 | host ready to run activities |
| **first frame (TTFF)** | **32.08** | **0.22** | **6.59** | **0.21** | a frame was drawn → **time to first frame** |

**TTFF ranges ~6 s (hot page cache) to ~32 s (cold / after heavy I/O) for the same app.**
The one stable fact across every run: **the frame itself costs ~0.2 s.** All the variance is
runtime bring-up — `art-libs` + `main Looper` dominate and are pure disk/page-cache work.
So (a) never quote "boot time" without the cache state, and (b) boot speed is a
runtime/caching problem, not an app problem. (`drop_caches` is read-only in this
container, so a guaranteed-cold number can't be forced here; the 32 s figure comes from
a loaded space, the 6 s figure from a hot one.)

On a **crash-on-launch** app the table instead shows the **last stage reached**. YTCache
reaches `ActivityThread` at 30.3 s but never `activity host ready`, and produces no frame —
which localises the failure to "died while starting the activity", not "runtime never came up."

Each run appends a TSV row to `/tmp/pd-boot-time/timings.tsv` so runs compare cleanly.

### Naive space: what a truly clean machine actually costs

Measured end-to-end from a bare container (no repo, no AppImage, no runtime, no `pengu`
user, `sway` not installed) on the **released** goftar v4.1.1 APK:

| phase | measured | notes |
|---|---|---|
| clone the kit | **0.7 s** | |
| download APK (38 MB) + SHA-256 verify | **1.6 s** | `SHA256SUMS.txt` matches |
| `pd-jni-check.sh` | **0.08 s** | no AppImage needed; symbols OK |
| `pd-doctor.sh` — **cold** (AppImage download + first extract) | **~26 s** | 11.5 s download + ~13 s extract + <1 s check |
| `pd-doctor.sh` — warm | **0.63 s** | |
| install deps (`sway`, `grim`, `imagemagick`, `tesseract`, …) | **103.8 s** | apt dominates the whole cold path |
| AppImage download (445 MB @ 44.7 MB/s) | **11.5 s** | SHA verified |
| first AppImage extraction (+ runtime probe) | **32.6 s** | 1.3 GB cache |
| runtime prepare (~1.0 GB) | **10.9 s** | |
| sway start + launch + first frame | **31.7 s** | |
| OCR + finish | **2.2 s** | |
| **total `pd-fast.sh`, naive** | **192.8 s (3m13s)** | |

Two lessons fall out of the numbers:

1. **`apt` is over half the cold path** (103.8 s). The static rung no longer pays it: after
   the `pd-common.sh` fix, `pd-doctor.sh` installs only `curl`, so a naive static verdict is
   **~26 s** (AppImage download + first extract) instead of having to run the full 193 s launch first.
2. **A warm second run is ~7–35 s**, not ~3 minutes. The one-time costs (deps, AppImage,
   runtime) are exactly that — one-time. Use `pd-warm.sh` to snapshot them.

> Watch `/tmp` — each launch leaks a **393 MB** `/tmp/pengudroid-art-*` dir. `pd-fast.sh` reaps them; if you drive PenguDroid by hand, clean them yourself or the next boot fails with no clear reason.
