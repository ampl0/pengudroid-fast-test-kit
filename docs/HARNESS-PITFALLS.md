# Harness pitfalls — the traps that look like app bugs

Every item here is a real bug in *the way you're measuring*, not in the app. Each one
cost hours in a real session. Read this before you conclude "the app hangs" or "the fix
didn't work".

---

## 1. The frame-dump artifact — your "hang" is probably a stopped frame counter

**Symptom:** the app "hangs" on a loading spinner. The log shows `loading=false` was
emitted, the thread dump shows nothing blocked, yet the screen never advances.

**Cause:** PenguDroid's frame dumper (`PENGUDROID_DUMP_FRAME_EVERY=N`) writes a frame
every Nth rendered frame. Once the UI reaches a **static** screen, it stops producing
frames — so the **last dumped frame is the last animated one** (the spinner). With
`EVERY=3` the first static screen frame is often never dumped, and you stare at a stale
spinner that "never goes away".

**Proof you're being fooled, in order of cheapness:**

```bash
# 1. Does the frame COUNT stop growing, or does the CONTENT stay the same?
ls -t frames/*.ppm | wc -l          # frozen count => dumper stopped, app is fine
# 2. Are successive frames identical, or just similar?
for f in $(ls -t frames/*.ppm | head -5 | tac); do md5sum "$f"; done
# 3. Re-run with DUMP_FRAME_EVERY=1
export PENGUDROID_DUMP_FRAME_EVERY=1
```

If `EVERY=1` shows the expected screen that `EVERY=3` missed, **there was never a
hang**. A "spinner that never clears" reproduced 2/4 runs at `EVERY=3` and **0/3** at
`EVERY=1`, same APK, same machine.

> Rule: **`PENGUDROID_DUMP_FRAME_EVERY=1` when you care about a specific screen.**
> Use `EVERY=3` only when you just need "a frame exists".

---

## 2. Before you call anything a hang, take a thread dump

The cheap, decisive move: SIGQUIT the guest and read the stacks. If nothing is blocked,
it is not a hang — it is your measurement.

```bash
gp=$(pgrep -u pengu -f "pengudroid __art" | head -1)
kill -QUIT "$gp"                       # dumps DALVIK THREADS into the launch log
sleep 8
awk '/DALVIK THREADS/,0' "$LAUNCH_LOG" | grep -vE 'libunwindstack|failed to connect'
```

How to read it (real example from a false "hang"):

- `"main" ... at android.os.MessageQueue.nativePollOnce` → the main thread is **idle**,
  waiting for messages. Not stuck.
- `arch_disk_io_0..3 ... LinkedBlockingQueue.take` → Room's query executor is **parked
  with nothing queued**. The query finished.
- all `DefaultDispatcher-worker-*` parked → coroutines idle.
- **No thread blocked anywhere + a frame still being dumped = the app is fine.**

> SIGQUIT works through PenguDroid's `__art` host: it prints `DALVIK THREADS (N)` with
> Java stacks. It also prints harmless `libunwindstack: sigaction failed` noise — filter
> it. A dump can be partial if you hit the wrong wrapper process; always target the
> `pengudroid __art` PID.

**Do not** conclude "deadlock" from a screenshot. Take the dump.

---

## 3. Multi-instance contention — reap your own leaks

Driving PenguDroid by hand leaves a full process tree per run
(`launch` → `art-test` → `__art`) **and** a ~393 MB `/tmp/pengudroid-art-*` dir. Left
alone you accumulate several guest processes **all opening the same app data dir**,
which causes genuine, confusing intermittent failures (DB locks, CPU starvation) that
you will misattribute to the app.

```bash
# kill the whole guest tree WITHOUT self-matching (see the pkill trap, WHY-SLOW.md §4)
for p in $(pgrep -u pengu -f "cache/pengudroid/appimage/.*/pengudroid"); do
  grep -aq pengudroid-daemon "/proc/$p/cmdline" && continue   # keep the daemon
  kill -9 "$p"
done
# reap leaked art dirs that no live process holds
for d in /tmp/pengudroid-art-*; do
  lsof +D "$d" >/dev/null 2>&1 || rm -rf "$d"
done
```

Do this **before** every measurement run, so a "flaky" result isn't just your own
orphans. `pd-fast.sh`/`pd-warm.sh` already reap; a hand-rolled driver must too.

---

## 4. `pengudroid ps` / `window` can lie — verify by frames, not by the CLI

In `launch` mode the guest runs **detached** from the daemon: `pengudroid ps` prints
`no guest processes running` and `window` prints `no windows` **while the app is
actively rendering frames** (you can see them land in `frames/`). Do not treat "ps is
empty" as "the app isn't running". Confirm liveness by the **frame dump** or by
`pgrep -u pengu -f "pengudroid __art"`.

Consequence: anything that depends on the daemon knowing about the guest
(`pengudroid tap`, `window`) will also silently do nothing. That is expected — see
`INPUT-INJECTION.md`.

---

## 5. App-crash vs. environment-crash: read the exact exception

PenguDroid injects lots of benign warnings. Grep for the **specific** fatal pattern,
not "error":

```bash
grep -aE 'FATAL EXCEPTION|AndroidRuntime|UnsatisfiedLinkError|IllegalArgumentException|ClassCastException' launch.log \
  | grep -avE 'DisplayEventDispatcher|native_fill_window|berberis: trans#'
```

Benign noise you must learn to ignore (they appear on healthy runs):

- `DisplayEventDispatcher: ... last event processed while scheduling was for ...`
- `... failed lock verification and will run slower` (Compose snapshots, `-Xint`)
- `AconfigStorageReadException: Fail to mmap storage`
- `berberis: trans#... JIT` interpreter lines
- `libunwindstack: sigaction failed: Invalid argument`

If your crash scan matches any of these, you have zero real crashes.

---

## 6. A/B bisect a dependency with the **resolved classpath**

"The fix works" is a claim. Prove it by flipping exactly one thing and showing the
before/after at runtime.

```bash
# 1. show what actually resolves (not what you declared)
./gradlew -q :app:dependencies --configuration debugRuntimeClasspath \
  | grep -E 'androidx.fragment:fragment:' | sort -u
#   -> androidx.fragment:fragment:1.2.5 -> 1.8.5     (your pin wins)
#   -> androidx.fragment:fragment:1.2.5 (*)          (pin removed, buggy version active)

# 2. build BOTH, run the SAME probe on both, diff the result
# 3. only then claim the fix
```

Real example (this repo's `daftar-android` session): a transitive
`androidx.fragment:1.2.5` (pulled by `biometric:1.2.0-alpha05`) crashed with
`IllegalArgumentException: Can only use lower 16 bits for requestCode`. Pinning `1.8.5`
fixed it — **proven** by running the identical probe on both builds (§7).

---

## 7. Reproduce an obfuscated crash with a one-line probe

You cannot always reach a crash by hand in headless. Make the app hit the exact code
path in a **debug-only** block, then read the result:

```kotlin
runCatching { act.startActivityForResult(intent, 0x10000) }
  .onSuccess { Log.w("DBG", "probe OK") }
  .onFailure { Log.w("DBG", "probe THREW $it", it) }
```

`0x10000` is the first request code that exceeds 16 bits — exactly what
`androidx.activity:1.9.x` hands an app that still has the old `FragmentActivity`.
Result, same probe, two builds:

- fragment `1.2.5` → `probe THREW java.lang.IllegalArgumentException: Can only use lower 16 bits for requestCode`
- fragment `1.8.5` → `probe OK` (or a later, unrelated `ActivityNotFoundException`)

That is a **reproducible, attributable** root cause — far stronger than "it didn't
crash this time". Gate the probe on a marker file / `BuildConfig.DEBUG`, and **remove
it before shipping**.

> Generalize: when a crash needs UI you can't reach headless, find the **one API call**
> at the centre of the stack and call it directly from a debug hook.

---

## 8. Removing instrumentation without breaking the build

After a debug-instrumentation session you must return the tree to a clean state.
Surgical and safe:

```bash
git diff --stat                                   # see what you touched
git checkout -- path/to/instrumented_file.kt      # revert ONLY the debug files
git diff                                          # confirm only the intended fix remains
```

Do this **before** committing. A debug `Log.w` or an autopilot `LaunchedEffect` left in
`main/` is a release bug. Re-run the tests after reverting.

---

## 9. Updating a GitHub release asset by name (idempotent)

Releases don't let you overwrite an asset; you **delete then upload**. Keep the names
identical so existing download URLs keep working:

```bash
TOKEN=...   # never written to git config or files
REPO=owner/repo; TAG=v1.0.1

# list current asset ids by name
curl -s -H "Authorization: token $TOKEN" \
  "https://api.github.com/repos/$REPO/releases/tags/$TAG" \
  | python3 -c "import json,sys;[print(a['id'],a['name']) for a in json.load(sys.stdin)['assets']]"

# replace one
AID=<id>; FILE=dist/app-1.0.1-arm64-v8a-release.apk
curl -s -X DELETE -H "Authorization: token $TOKEN" \
  "https://api.github.com/repos/$REPO/releases/assets/$AID"
curl -s -H "Authorization: token $TOKEN" \
  -H "Content-Type: application/vnd.android.package-archive" \
  --data-binary @"$FILE" \
  "https://uploads.github.com/repos/$REPO/releases/<release_id>/assets?name=$(basename "$FILE")"
```

Push commits with a **one-off** URL so the token is never persisted:

```bash
git -c user.name='bot' -c user.email='bot@users.noreply.github.com' commit -m '...'
git push "https://x-access-token:${TOKEN}@github.com/$REPO.git" main | sed "s/${TOKEN}/<redacted>/g"
```

---

## One-line summary

- **`EVERY=1`** before believing any "stuck screen".
- **SIGQUIT** before believing any "hang".
- **Kill your own orphans** before believing any "flaky".
- **Resolved classpath + runtime A/B** before claiming a dependency fix.
- **Debug probe** to reproduce unreachable crashes; **revert** before committing.
- **Grep the specific exception**, ignore the known noise.
