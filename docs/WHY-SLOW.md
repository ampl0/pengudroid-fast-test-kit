# Why this took so long — an honest post-mortem

This is the most useful file in the repo. It's a reconstruction of a real agent session that tested an Android app headlessly and took far longer than it should have. If you're an AI agent reading this before you start: **every item below is a time sink you can skip.**

The task: fix an offline speech-to-text app that "throws errors", redesign its UI, and *run it* to prove it works. Environment: headless Linux container, no KVM, no GPU, 2 CPUs.

---

## The five things that wasted the most time

### 1. Testing at the wrong altitude (biggest cost)

The reported error was:

```
java.lang.UnsatisfiedLinkError: No implementation found for
  int dev.goftar.app.TinyAsr.nativePinFast()
```

**This is a link-time fact.** The `.so` exported `Java_dev_tinyasr_app_TinyAsr_*`; the Java class is `dev.goftar.app.TinyAsr`. You can see this with `nm` in under a second:

```bash
llvm-nm -D --defined-only libtinyasr_jni.so | grep Java_
```

Instead, the session tried to **boot a full Android emulator (QEMU)** to observe the crash, which is absurd for a symbol-name problem — and impossible-to-fast anyway, because the container has **no `/dev/kvm`**, so QEMU runs interpreted (glacial).

**Fix:** `scripts/pd-jni-check.sh`. Static symbol check. <1s. It would have found the bug immediately.

> Rule: **if the failure is visible in the artifact's bytes, never boot a device to see it.**

### 2. Re-downloading / re-preparing the world

Per fresh session, the PenguDroid stack costs:

| Item | Size | Cost |
|------|------|------|
| AppImage | ~450 MB | download |
| Android 17 runtime | ~2.3 GB | download **+ extract** on first run |
| prefix/oat cache | ~70 MB | rebuild per app |

That's a **one-time cost paid many times** across sessions/containers. The session paid it more than once because nothing was snapshotted.

**Fix:** `scripts/pd-warm.sh save` once; `pd-warm.sh load` at the top of every new session. Restore is seconds.

### 3. Fighting documented limitations

The companion guide says, in a table:

> Input injection on headless: `tap`/`key` are `Ack`'d but **not delivered** — needs a compositor input focus
> No GPU ⇒ **no visible window**

The session spent real time trying to **tap through tabs** anyway, then reading logs to figure out why nothing moved. It eventually found the working trick — **write the app's own preference file (which tab is selected) and relaunch** — but only after burning time on input injection.

**Fix:** accept the limitation up front. To exercise different screens headlessly, **drive app state via its storage and relaunch**. In `pd-fast.sh --tabs 0,1,2,3`, pass the prefs file that holds the selected tab:

```bash
pd-fast.sh app.apk --tabs 0,1,2,3 \
  --tab-key tab \
  --tab-file /home/pengu/.local/share/pengudroid/data/<pkg>/shared_prefs/<name>.xml
```

> Rule: **state, not taps.** In headless, change the app's persisted state and restart it.

### 4. Getting wrecked by `pkill`/`pgrep -f` self-matching

This one is sneaky and cost multiple full attempts:

```bash
pkill -9 -f PenguDroid     # KILLS YOUR OWN SHELL
```

Because your shell's command line *contains the string* `PenguDroid`, `pgrep -f` matches the shell itself, and the shell kills itself (exit 137). Even the "safe" pattern `[P]enguDroid` breaks if the relaunch command later in the same script contains the real name.

**Fix:** match by **user + exact argv**, or track PIDs:

```bash
pgrep -u pengu -f "AppImage --cli"     # -u scopes to the app user; no self-match (you're root)
```

`pd-fast.sh` uses exactly this. Never `pkill -f <appname>` from a shell whose text mentions the appname.

### 5. One crash fixed per full launch cycle

The session found a *second* crash only by running:

```
ClassCastException: android.widget.LinearLayout cannot be cast to android.widget.TextView
```

That's fine — runtime crashes genuinely need running. But each iteration meant a **full relaunch**. A 60–150s cycle per typo adds up.

**Fix:** (a) do all the static checks first so you launch *clean*; (b) warm-snapshot so the launch itself is fast; (c) batch your fixes — look for *all* type mismatches before relaunching. A five-second grep for `findViewById` vs layout tags beats five relaunches:

```bash
# crude but effective: list field types and the layout tag each id actually is
grep -n "findViewById" app/src/main/java/**/MainActivity.java
grep -n "android:id=" app/src/main/res/layout/activity_main.xml
```

---

## The corrected order of operations

What the session *should* have done:

```
1. Read the error. Classify it:  link-time? runtime? logic?      (~1 min)
2. If link-time  -> pd-jni-check.sh, fix symbol names, rebuild.  (< 5 min)
3. If "engine wrong output" -> host-side verifier, NO Android.   (< 5 min)
4. Warm-load the runtime (pd-warm.sh load).                      (seconds)
5. pd-jni-check + pd-fast -> screenshots of all tabs + OCR.      (~32 s first tab)
6. Only NOW, if you still need taps/mic/playback: real device.   (unavoidable)
```

The original session interleaved these badly: it booted emulators before static checks, hit documented walls, and repeatedly re-downloaded. Most of the elapsed time came from **step ordering**, not from the actual fix.

And the *actual machine* is faster than the session assumed. A measured teardown→reinstall→first-screenshot on a fresh container is **~84 s total** (AppImage 28 s, runtime 24 s, doctor 0.8 s, launch 32 s) — not the 5–16 minutes an anxious agent budgets for. Correct the mental model downward: rung 3 is a ~30-second operation, so there is no excuse for skipping rung 1.

---

## One-line lessons

1. **Static check before dynamic.** Bytes catch link-time bugs instantly.
2. **Snapshot anything > 100 MB or > 30 s to prepare.**
3. **Read the guide's limitations table before writing automation** — but verify it: the
   older "headless can't inject input" was **wrong** (see `docs/INPUT-INJECTION.md`).
4. **State, not taps** — drive headless UI via persisted state + relaunch; use synth
   clicks (`PENGUDROID_SYNTH_CLICK`) when the app keeps no such state.
5. **Never `pkill -f <name>`** from a shell that mentions `<name>`.
6. **Test the engine on the host** whenever the question isn't about UI.
7. **Batch fixes** so you don't pay a launch cycle per typo.
8. **Watch `/tmp`.** Each PenguDroid launch leaks a **393 MB** `/tmp/pengudroid-art-*` dir; a dozen runs = ~5 GB and the next boot fails for no visible reason. `pd-fast.sh`/`pd-warm.sh` now reap them.
9. **`DUMP_FRAME_EVERY=1` before any "hang" claim.** A stale frame-dump is the most
   convincing false bug there is; a "spinner that never clears" reproduced 2/4 runs at
   `EVERY=3` and 0/3 at `EVERY=1`, same APK.
10. **SIGQUIT before any "deadlock" claim.** If the thread dump shows `main` idle in
    `nativePollOnce` and Room workers parked, nothing is stuck — it's your measurement.
11. **Kill your own orphans before believing "flaky".** Leaked guests sharing one data
    dir cause real, confusing, non-deterministic failures.
12. **Prove a dependency fix by resolved classpath + a runtime A/B** — reproduce the
    original exception on A, show it gone on B. Never claim a fix from a changelog.
13. **Reproduce unreachable crashes with a debug-only probe** that calls the exact API
    from the stack (e.g. `startActivityForResult(intent, 0x10000)`), then `git checkout`
    the instrumentation before committing.
14. **`pengudroid ps`/`window` lie in `launch` mode** (guests run detached) — confirm
    liveness by the frame dump, not the CLI.
