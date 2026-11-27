# Fast testing strategy for Android APKs, headless

The core idea: **climb a ladder of test layers, cheapest first, and stop at the first red rung.** Most "the app is broken" questions are answered on rung 1 or 2, with **no emulation at all.**

```
rung 4  real device / interactive Wayland   taps, mic, playback      minutes  (only if needed)
rung 3  PenguDroid headless UI              boot + render + no crash ~32 s cold, ~29 s/tab
rung 2  host-side engine harness            the engine's actual output seconds
rung 1  static artifact checks              JNI/ABI/manifest/doctor   < 1 s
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

### Why "prefs file + relaunch" instead of taps

Headless PenguDroid **does not deliver input** (`tap`/`key` → Ack, dropped). But most apps persist UI state. Find the state that selects the screen, set it, relaunch:

```bash
# find it
find /home/pengu -path '*shared_prefs*' -name '*.xml'
# set it (example: tab index)
sed -i 's/name="tab" value="[0-9]*"/name="tab" value="1"/' .../tinyasr.xml
```

`pd-fast.sh --tabs` automates exactly this loop.

## Rung 4 — real device / interactive session

For: real taps, microphone, playback, network consent gates. Headless provably cannot do these. Options:
- a real phone (`adb install` + `adb shell input tap`),
- an interactive Wayland desktop (PenguDroid's normal mode),
- a cloud device farm.

Don't burn time trying to make rung 3 do rung 4's job.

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
| 1 static | < 1 s | you're over-thinking |
| 2 engine | seconds | check cargo cache / prebuilt `.a` |
| 3 headless UI | ~32 s cold, ~29 s/tab | is the runtime warm? is `/tmp/pengudroid-art-*` filling the disk? |
| 4 device | n/a | may be unavailable — that's allowed |

Full cold path (download + runtime + doctor + first screenshot): **~84 s**. If you're past ~2 minutes and haven't done rung 1, **stop and go do rung 1.**

### Boot time, decomposed (rung 3)

`pd-fast.sh` gives you one wall number for the whole run. When *boot time itself* is the
question — or you need to know **where** the seconds go — use `pd-boot-time.sh`, which
stamps each stage as it appears in the launch log:

```bash
scripts/pd-boot-time.sh <app.apk> --name myapp
```

Measured on goftar (x86_64, no GPU, llvmpipe):

| stage | at (s) | Δ (s) | what it is |
|---|---|---|---|
| launch start | 0.00 | 0.00 | `AppImage --cli launch` begins |
| art-libs ready | 9.28 | 9.28 | guest libs materialised into `/tmp/pengudroid-art-*` (I/O-heavy) |
| guest bootstrap | 16.22 | 6.94 | ART guest loader has run |
| main Looper | 25.23 | 9.01 | apphost main thread + Looper up |
| ActivityThread | 26.18 | 0.95 | `ActivityThread.attach()` done |
| activity host ready | 31.86 | 5.68 | host ready to run activities |
| **first frame (TTFF)** | **32.08** | **0.22** | a frame was drawn → **time to first frame** |

**TTFF ≈ 32 s, repeatable to ±0.5 s.** The reading to take away: **~31.9 s is runtime
bring-up and only ~0.2 s is drawing the frame** — boot is nearly all fixed per-launch
overhead, not the app. So optimising the AppImage/runtime (cache, warm snapshot, faster
art-libs materialisation) is where boot speed lives; the app's own first draw is noise.

On a **crash-on-launch** app the table instead shows the **last stage reached**. YTCache
reaches `ActivityThread` at 30.3 s but never `activity host ready`, and produces no frame —
which localises the failure to "died while starting the activity", not "runtime never came up."

Each run appends a TSV row to `/tmp/pd-boot-time/timings.tsv` so runs compare cleanly.

> Watch `/tmp` — each launch leaks a **393 MB** `/tmp/pengudroid-art-*` dir. `pd-fast.sh` reaps them; if you drive PenguDroid by hand, clean them yourself or the next boot fails with no clear reason.
