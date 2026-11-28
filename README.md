# pd-fast — a faster, correct way to test Android APKs headlessly

A field-tested toolkit for the situation: **you have an APK in a headless Linux container (Colab, CI, Docker) and you need to know "does it actually work?" — fast, and without wasting hours.**

This repo is a companion to [`ampl0/pengudroid-colab-guide`](https://github.com/ampl0/pengudroid-colab-guide). That guide explains *how* to run an APK under PenguDroid. **This repo is about what an agent gets wrong when it does that, and how to not waste time.**

It exists because a real session took far longer than it should have. The post-mortem is in [`docs/WHY-SLOW.md`](docs/WHY-SLOW.md), and a full run-through of the real app it was built from is in [`docs/WORKED-EXAMPLE.md`](docs/WORKED-EXAMPLE.md) (with screenshots). A second, opposite case — where the static check correctly says *stop* — is in [`docs/WORKED-EXAMPLE-YTCACHE.md`](docs/WORKED-EXAMPLE-YTCACHE.md). Read `WHY-SLOW.md` first if you only read one thing.

> **Status of this repo:** every script here was run end-to-end on the case in `docs/WORKED-EXAMPLE.md` — 4 screens captured, native engine verified. **Measured cold start → first screenshot: ~84 s** on a fresh container (see the table below). It's not theory, and it's not an estimate.

---

## TL;DR — the fast path

```bash
# 0. (once per machine) snapshot the expensive stack
scripts/pd-warm.sh save              # AppImage + 2.3 GB runtime -> tarball

# 1. (every new session) restore it, then run the fast checks
scripts/pd-warm.sh load
scripts/pd-doctor.sh app.apk         # ~1s: can it run here? verdict, ABIs, libs
scripts/pd-jni-check.sh app.apk      # <1s: catch the #1 crash BEFORE launching
scripts/pd-fast.sh app.apk --tabs 0,1,2,3   # launch + screenshot all tabs + OCR

# self-check the kit itself (fast, offline) — trust a pass before you trust a result
scripts/pd-selftest.sh

# need to TAP headlessly? (yes, that works) — see docs/INPUT-INJECTION.md
scripts/pd-click.sh app.apk --x 360 --y 856          # coordinate click
scripts/pd-click.sh app.apk --text "شروع"            # click a View by its label

# proving a dependency fix? resolve it, then A/B at runtime
scripts/pd-deps-bisect.sh . debugRuntimeClasspath androidx.fragment:fragment
```

Three ideas, in order of impact:

| # | Idea | Saves |
|---|------|-------|
| 1 | **Check statically first** (`pd-doctor.sh` ~1s + `pd-jni-check.sh` <1s) | The #1 crash class and the "can it run?" question, answered in seconds instead of after a boot |
| 2 | **Warm-snapshot the runtime** (`pd-warm.sh`) | 2.3 GB + minutes of extraction, every single session |
| 3 | **One command to launch + screenshot** (`pd-fast.sh`) | ~10 manual steps, including the read-only + sway + frame-dump dance |
| 4 | **Reap the per-launch 393 MB leak** (`pd-fast.sh` does it automatically) | ~5 GB of dead `/tmp` after a dozen runs — and the silent boot failure that follows |
| 5 | **`pd-click.sh` — real taps headless** (`PENGUDROID_SYNTH_CLICK`) | The "headless can't tap" wall that previously forced a device |
| 6 | **`pd-selftest.sh` — trust the tooling** | Silent kit breakage that makes a *pass* mean nothing |

### Two files that save the most time

- [`docs/HARNESS-PITFALLS.md`](docs/HARNESS-PITFALLS.md) — the false "hang" (frame-dump
  artifact), thread dumps, orphan-process contention, A/B proving, release-asset updates.
- [`docs/INPUT-INJECTION.md`](docs/INPUT-INJECTION.md) — how to inject **real clicks**
  headless, and the timing traps that make it look like it doesn't work.

---

## Why the usual attempt is slow

The short version (full version in [`docs/WHY-SLOW.md`](docs/WHY-SLOW.md)):

- **You test at the wrong altitude.** Booting a whole Android runtime to discover a *link-time* problem (wrong JNI symbol names) is like driving to the store to check if you locked the door. Static symbol check = instant.
- **You re-download the world.** AppImage + 2.3 GB runtime are re-fetched/re-extracted if you don't snapshot them.
- **You fight documented limitations that are mostly avoidable.** PenguDroid headless
  **cannot** show a window or drive the mic — but it **CAN inject real taps** via the
  guest apphost (`PENGUDROID_SYNTH_CLICK`), and it can drive most screens by writing the
  app's own prefs and relaunching. The old "tap never works" claim was wrong; see
  [`docs/INPUT-INJECTION.md`](docs/INPUT-INJECTION.md).
- **You skip the cheap correctness checks.** Writable APK → instant ART rejection. Run as root → instant rejection. WebView app without the provider → instant crash. All three are documented; all three waste a launch cycle if hit.

---

## The four testing methods (use the cheapest first)

Do these **in order**. Stop as soon as one is red — you don't need the next.

| Layer | Tool | Time | What it catches |
|-------|------|------|-----------------|
| **1. Static** | `pd-jni-check.sh` | < 1 s | JNI symbol mismatch (the reported crash), missing ABIs, bad libs |
| **2. Host-side engine** | tinyasr-style `verify.c` (see guide) | seconds | The *engine* itself (does it transcribe?) — **no Android at all** |
| **3. Headless UI** | `pd-fast.sh` (+ `pd-click.sh` for taps) | **~32 s** cold / **~29 s** per tab | Does the app boot, render, not crash — and (new) can be **clicked** |
| **4. Real interaction** | a real phone / interactive Wayland | minutes | Mic, video, playback, consent dialogs — the things headless truly cannot do |

> **Key insight:** layers 1 and 2 need **no emulation**. Most "the app is broken" questions are answered there. Only reach for layer 3 when the question is genuinely about *UI*.

---

## Measured timings (this is the whole point)

These are **wall-clock numbers from an actual teardown-and-reinstall on a fresh container**, not estimates. A prior version of these docs guessed "5–16 minutes"; the real machine says otherwise:

| Step | What it does | Measured |
|------|--------------|---------:|
| AppImage download | `PenguDroid-0.3.0-x86_64.AppImage`, 446 MB, SHA-256 verified | **28 s** |
| Runtime download | `runtime --download`, 2.3 GB on disk | **24 s** |
| `pd-doctor.sh` | static verdict on the APK | **0.8 s** |
| `pd-fast.sh` (1 tab) | sway up → launch → first frame → OCR | **32 s** |
| **Cold → first screenshot** | everything above, from an empty machine | **≈ 84 s** |
| `pd-fast.sh` (N tabs) | + ~29 s per additional tab (kill + relaunch cycle) | **~29 s/tab** |

After the one-time warm snapshot (`pd-warm.sh save`), a new session is **restore + `pd-fast.sh` only** = tens of seconds, with **no network**.

Two bugs found *by doing this measurement* (and fixed here):

- **`/tmp/pengudroid-art-*` leak:** every launch/`kill -9` leaves a **393 MB** directory behind. 13 launches = **5 GB** of dead disk, after which the next boot fails with no clear cause. `pd-fast.sh` now reaps them before and after every launch; `pd-warm.sh load` reaps them too. *(Reclaimed 5.0 GB on the test box.)*
- **Unverified 446 MB download + missing `tesseract` check:** a truncated AppImage failed with a confusing exec error minutes later, and a missing `tesseract` silently produced an **empty** OCR proof file. The download is now SHA-256 pinned with `--retry`, and OCR warns loudly instead of writing nothing.

---

## What's here

```
scripts/
  pd-common.sh      # shared bootstrap: user, AppImage (SHA-pinned), runtime, reap
  pd-doctor.sh      # ~1s "can it run here?" — manifest, ABIs, libs, verdict
  pd-jni-check.sh   # static JNI/ABI symbol check — run FIRST, <1s
  pd-fast.sh        # one-shot: install + sway + launch + screenshot tabs + OCR
  pd-boot-time.sh   # stage-by-stage boot timing (art-libs → host → first frame / TTFF)
  pd-warm.sh        # snapshot/restore the AppImage + runtime (kill the re-download)
docs/
  WHY-SLOW.md       # honest post-mortem: what wasted time and why
  FAST-TESTING.md   # the layered testing strategy, with copy-paste commands
  CHECKLISTS.md     # pre-flight checklist so you never waste a launch cycle
  WORKED-EXAMPLE.md # the goftar case, start to finish, with screenshots
  WORKED-EXAMPLE-YTCACHE.md # the YTCache case: static check says "stop", and why that's a win
  UI-TOOL-LANDSCAPE.md # survey: the 2026 UI tools for agents (browser/desktop/mobile), from primary sources
examples/
  goftar/screenshots/  # real captured frames + OCR from the worked example
AGENTS.md           # agent-optimized: exact commands, exact failure→fix map
```

---

## Requirements

Linux x86_64, ≥ 4 GB RAM, a non-root user (PenguDroid refuses root). No GPU, no KVM.

```bash
apt-get install -y sway wlr-randr mesa-utils libegl1 libgles2 imagemagick tesseract-ocr curl unzip python3
```

## License

MIT. PenguDroid is Apache-2.0; Android components keep their own licenses. Not affiliated with Google or the PenguDroid project.
