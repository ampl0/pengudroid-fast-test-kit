# Worked example 2: the YTCache case — when the static rung says *stop*

The [goftar case](WORKED-EXAMPLE.md) shows the toolkit confirming a fix. This case shows the
**opposite and more valuable** outcome: the cheap static rung telling you, in seconds, that the
expensive headless rung **cannot exercise what you care about** — so you don't spend a launch
learning it.

The app is [`ampl0/YTCache`](https://github.com/ampl0/YTCache) v1.2.0 — a released APK that caches
YouTube video in a WebView and plays it back offline.

---

## The release under test

| | |
|---|---|
| Repo / tag | `ampl0/YTCache` @ **v1.2.0** (`1f76097`) |
| Asset | `YTCache-1.2.0-release.apk` — **4,904,790 bytes** |
| SHA-256 | `9475e3f1fe0a930cc007408de86f7d15ef3b97a74d14be8e18a73a9d9a6bbc1e` — **verified against the release listing** |
| Type | pure-Java **WebView** app — 0 native libs, 6,998 DEX classes, minSdk 26 / targetSdk 34, `com.ytcache.app` |

Download and verify first — never test an unverified artifact:

```bash
$ time curl -sSL -o YTCache-1.2.0-release.apk \
    https://github.com/ampl0/YTCache/releases/download/v1.2.0/YTCache-1.2.0-release.apk
real  0m0.601s
$ sha256sum YTCache-1.2.0-release.apk
9475e3f1fe0a930cc007408de86f7d15ef3b97a74d14be8e18a73a9d9a6bbc1e  YTCache-1.2.0-release.apk
```

## Rung 1 — static, and it already answers the question

```bash
$ time scripts/pd-doctor.sh YTCache-1.2.0-release.apk
package:        com.ytcache.app
version:        1.2.0
minSdk:         26   targetSdk: 34
native libraries: 0   ABIs: <none>
DEX:            6998 classes

verdict:        launches on ART; some things it uses are missing (see below)

What it needs:
  [MISSING] WebView
            no WebView provider is hosted; login, captcha and in-game notice
            pages that use one cannot open
real  0m4.772s     # cold: first call extracts the AppImage
```

Run it again and the AppImage extraction is cached:

```bash
$ time scripts/pd-doctor.sh YTCache-1.2.0-release.apk
...
real  0m1.936s     # warm
```

`pd-jni-check.sh` is a no-op here — the APK ships **no `.so`**, so there is no JNI surface to check.

**Read the verdict carefully.** `launches on ART` is true — the app *will* boot. But YTCache is a
WebView app, and the doctor names the one dependency it needs that this environment does not host:
**a WebView provider**. The whole product surface (the YouTube page, the player, the capture flow)
lives inside that WebView. So the honest prediction is: *the app starts, then dies the moment it
inflates its WebView.*

## Rung 3 — confirming the prediction (measured)

```bash
$ time scripts/pd-fast.sh YTCache-1.2.0-release.apk --tabs 0 --out /tmp/ytcache/shots
[pd-fast] runtime already present (skipping 2.3 GB)
[pd-fast] NO FRAME for tab0 (check /tmp/ytcache/shots/launch-tab0.log)
real  1m0.380s
```

No frame — exactly as the 4.8 s static check predicted. The log gives the precise cause:

```
java.lang.RuntimeException: Unable to start activity
  ComponentInfo{com.ytcache.app/com.ytcache.app.MainActivity}
Caused by: android.view.InflateException: Binary XML file line #84 in
  com.ytcache.app:layout/activity_main: Error inflating class android.webkit.WebView
Caused by: java.lang.UnsupportedOperationException
    at android.webkit.WebViewFactory.getProvider(WebViewFactory.java:351)
    at android.webkit.WebView.ensureProviderCreated(WebView.java:2630)
    at android.webkit.WebView.<init>(WebView.java:417)
    ...
    at com.ytcache.app.MainActivity.onCreate(MainActivity.kt:65)
```

Boot → `MainActivity.onCreate` → inflate layout → construct `<WebView>` → **`getProvider` throws**
because no WebView provider is hosted. The app never reaches its first frame.

## The numbers, side by side

| Step | Result | Time |
|---|---|---|
| APK download (4.9 MB) + SHA-256 verify | matches release | **0.60 s** |
| Rung 1 — `pd-doctor.sh` (cold, AppImage extract) | `launches on ART`, `[MISSING] WebView` | **4.77 s** |
| Rung 1 — `pd-doctor.sh` (warm) | same verdict | **1.94 s** |
| Rung 1 — `pd-jni-check.sh` | N/A (no `.so`) | — |
| Rung 3 — `pd-fast.sh --tabs 0` | **NO FRAME** — crash at inflate | **53–60 s** |

**The static rung answered the question in ~5 s. The launch confirmed it in ~60 s.** You want to be
the agent that reads the top row and stops.

## Why this is a *success*, not a failure

The toolkit's job is to give a **trustworthy verdict fast**, not to make every app render. Here the
verdict is precise and actionable:

- ✅ The APK is intact (hash verified), boots on ART, and its `MainActivity` is reachable.
- ❌ Its **core surface is a WebView**, which this environment does not host — so the parts that
  matter (caching a video, playing it back, the seek bar) **cannot** be exercised headlessly.
- ➡️ Correct next move: **rung 4 (a real device, or a real WebView provider)** — *not* more headless
  launches. The kit just saved you from grinding on a wall.

This is the same lesson as `WHY-SLOW.md`, stated the other way around: *some questions are genuinely
about UI, and for a WebView app in a WebView-less environment, the headless rung is the wrong tool.
The cheap rung tells you so before you pay for the boot.*

## Bug this test found (and the fix)

Testing a **crash-on-launch** app (no frame ever appears) exposed a real leak in `pd-fast.sh`:

When no frame appears, `shot()` returns 1 — and `set -e` **aborted the script before the final
`kill`+`reap`**. A live `PenguDroid --cli launch` process kept running and holding a **393 MB**
`/tmp/pengudroid-art-*` directory. Measured per crash-on-launch run:

```
before fix:  1 art dir (393 MB) + 2 live 'AppImage --cli' processes
after fix:   0 art dirs          + 0 live processes
```

The fix (commit `e3921d9`): a `stop_launch()` helper (kill by appimage argv, then reap) that is
called on the NO-FRAME path, run from a `trap … EXIT` so it fires on **every** exit, with the
background launch `disown`ed so bash stops printing spurious `Killed` notices.

Regression-checked on the happy path — goftar, two tabs — still captures both screens, OCR proof
non-empty, **0 leaks**.

## Honest boundaries for this case

- **No frame is the correct outcome.** This is not a flaky run; it's a deterministic crash caused by
  a missing environment dependency the doctor named up front.
- **Rung 2 (host-side engine) doesn't apply.** There is no native engine to test out-of-band; the
  logic is Java + WebView.
- To actually test YTCache's *behaviour* (cache a video, seek, export), use **rung 4**.
