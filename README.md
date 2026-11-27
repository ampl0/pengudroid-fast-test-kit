# pd-fast — a faster, correct way to test Android APKs headlessly

A field-tested toolkit for the situation: **you have an APK in a headless Linux container (Colab, CI, Docker) and you need to know "does it actually work?" — fast, and without wasting hours.**

This repo is a companion to [`ampl0/pengudroid-colab-guide`](https://github.com/ampl0/pengudroid-colab-guide). That guide explains *how* to run an APK under PenguDroid. **This repo is about what an agent gets wrong when it does that, and how to not waste time.**

It exists because a real session took far longer than it should have. The post-mortem is in [`docs/WHY-SLOW.md`](docs/WHY-SLOW.md), and a full run-through of the real app it was built from is in [`docs/WORKED-EXAMPLE.md`](docs/WORKED-EXAMPLE.md) (with screenshots). Read `WHY-SLOW.md` first if you only read one thing.

> **Status of this repo:** every script here was run end-to-end on the case in `docs/WORKED-EXAMPLE.md` — 4 screens captured, native engine verified, in 1 m 42 s. It's not theory.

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
```

Three ideas, in order of impact:

| # | Idea | Saves |
|---|------|-------|
| 1 | **Check statically first** (`pd-doctor.sh` ~1s + `pd-jni-check.sh` <1s) | The #1 crash class and the "can it run?" question, answered in seconds instead of after a boot |
| 2 | **Warm-snapshot the runtime** (`pd-warm.sh`) | 2.3 GB + minutes of extraction, every single session |
| 3 | **One command to launch + screenshot** (`pd-fast.sh`) | ~10 manual steps, including the read-only + sway + frame-dump dance |

---

## Why the usual attempt is slow

The short version (full version in [`docs/WHY-SLOW.md`](docs/WHY-SLOW.md)):

- **You test at the wrong altitude.** Booting a whole Android runtime to discover a *link-time* problem (wrong JNI symbol names) is like driving to the store to check if you locked the door. Static symbol check = instant.
- **You re-download the world.** AppImage + 2.3 GB runtime are re-fetched/re-extracted if you don't snapshot them.
- **You fight documented limitations.** PenguDroid headless **cannot deliver input** (`tap`/`key` are Ack'd, not delivered) and **cannot show a window**. Scripting taps will never work. Drive state via the app's own storage/prefs and relaunch instead.
- **You skip the cheap correctness checks.** Writable APK → instant ART rejection. Run as root → instant rejection. WebView app without the provider → instant crash. All three are documented; all three waste a launch cycle if hit.

---

## The four testing methods (use the cheapest first)

Do these **in order**. Stop as soon as one is red — you don't need the next.

| Layer | Tool | Time | What it catches |
|-------|------|------|-----------------|
| **1. Static** | `pd-jni-check.sh` | < 1 s | JNI symbol mismatch (the reported crash), missing ABIs, bad libs |
| **2. Host-side engine** | tinyasr-style `verify.c` (see guide) | seconds | The *engine* itself (does it transcribe?) — **no Android at all** |
| **3. Headless UI** | `pd-fast.sh` | 1–3 min | Does the app boot, render, and not crash on the first screen(s) |
| **4. Real interaction** | a real phone / interactive Wayland | minutes | Taps, mic, playback — the things headless provably cannot do |

> **Key insight:** layers 1 and 2 need **no emulation**. Most "the app is broken" questions are answered there. Only reach for layer 3 when the question is genuinely about *UI*.

---

## What's here

```
scripts/
  pd-doctor.sh      # ~1s "can it run here?" — manifest, ABIs, libs, verdict
  pd-jni-check.sh   # static JNI/ABI symbol check — run FIRST, <1s
  pd-fast.sh        # one-shot: install + sway + launch + screenshot tabs + OCR
  pd-warm.sh        # snapshot/restore the AppImage + runtime (kill the re-download)
docs/
  WHY-SLOW.md       # honest post-mortem: what wasted time and why
  FAST-TESTING.md   # the layered testing strategy, with copy-paste commands
  CHECKLISTS.md     # pre-flight checklist so you never waste a launch cycle
  WORKED-EXAMPLE.md # the goftar case, start to finish, with screenshots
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
