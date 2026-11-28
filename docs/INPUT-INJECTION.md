# Headless input injection — YES, it works (and the old "it can't" was wrong)

Earlier versions of this kit said, flatly:

> Headless cannot deliver input. `tap`/`key` are Ack'd but dropped because there is no
> compositor input focus. Drive state via prefs and relaunch.

**That is wrong, and it cost hours.** `pengudroid tap` in *host* mode really is
unavailable — but the **guest apphost can inject real pointer events into the app's own
view tree**, and it is driven purely by environment variables. This doc is the fix.

If you only remember one thing: **`PENGUDROID_SYNTH_CLICK=x,y` performs a real
MotionEvent down+up at that pixel; `PENGUDROID_CLICK_TEXT=<label>` clicks a view by its
text.** Both are verified end-to-end on PenguDroid 0.3.0.

---

## Why `pengudroid tap` fails (so you stop trying it)

`pengudroid tap <x> <y>` injects through a **kernel `uinput` device**. In a headless
container that path is almost always dead:

```
input: /dev/uinput must be writable (add the user to the `input` group)
!input: cannot create the device:
input: tap failed:
```

Check it in one line:

```bash
ls -l /dev/uinput || echo "NO /dev/uinput -> pengudroid tap will silently do nothing"
id pengu          # pengu is usually NOT in the `input` group
```

If `/dev/uinput` is missing (common: the `uinput` kernel module isn't loaded and is not
even in `/proc/misc`, so you cannot `mknod` it), **stop fighting it** and use the synth
path below. The synth path needs no device, no group, no compositor focus.

> `pengudroid tap` also prints `tapped 360,856` and returns success even when it
> injected nothing. Never trust the exit code; verify with a screen change (see
> "Proving a click landed").

---

## The synth path (verified)

These env vars are read by the **guest apphost** at launch. Set them in the same
environment as `--cli launch`:

| Var | Value | Effect |
|-----|-------|--------|
| `PENGUDROID_SYNTH_CLICK` | `x,y` (pixels, display space) | injects `ACTION_DOWN` then `ACTION_UP` at (x,y) via `MotionEvent.obtain` → `dispatchInputEvent` |
| `PENGUDROID_CLICK_TEXT` | a view's text label | finds the view whose `TextView.getText()` equals it and clicks its centre |
| `PENGUDROID_SYNTH_KEYS` | key name(s) | injects `KeyEvent`s (keyboard nav) |
| `PENGUDROID_PROBE_VIEWS` | `1` | dump the view tree (helps find coordinates) |
| `PENGUDROID_TRACE_INPUT` | `1` | verbose input tracing into the launch log |
| `PENGUDROID_PROBE_DELAY` | ms | delay before the click/probe stage (best-effort; see timing below) |

There is **no uinput, no compositor, no focus requirement** — the guest dispatches the
event straight to `ViewRootImpl` roots. That is why it works where `tap` does not.

### Confirming it fired

With `PENGUDROID_TRACE_INPUT=1` the launch log shows exactly what happened:

```
input: synthetic action=0 at 360,856 -> 1 root(s)      # ACTION_DOWN
input: synthetic action=1 at 360,856 -> 1 root(s)      # ACTION_UP
apphost: synthetic click 0 at 360,856 injected at +14412603 ms
```

- `-> 1 root(s)` means it found a dispatch target and delivered the event.
- `-> 0 root(s)` means the app had no attached root yet (too early — see timing).

For the text variant:

```
apphost: click-text "شروع" injected at +14336729 ms
apphost: click-text "شروع" found no match      # <-- Compose, see below
```

---

## Timing is the real trap

The synth click fires **once**, on the "click/probe stage", at a **fixed early point in
guest startup** — roughly while the app is still showing its loading spinner. On a
Compose app that takes ~20 s to leave loading, a click fired at ~15 s hits the spinner,
not your button. `PENGUDROID_PROBE_DELAY` only nudges this; do not rely on it to line a
click up with a late screen.

Three ways to win, best first:

### 1. `PENGUDROID_CLICK_TEXT` with a label that only exists on the target screen

If the button text is unique to the screen you want, clicking by text is self-timing —
the apphost searches the current tree. **Caveat: Compose renders text on a Canvas, so
there are no `TextView`s to match.** Text-click works for **View-based** apps
(most Java/Kotlin/XML apps); for Compose use a coordinate click timed after the screen
is up (below).

### 2. A debug-only autopilot in the app (Compose-friendly, deterministic)

For a screen you control, make the app drive *itself* in debug builds — this exercises
the **real** screen logic without any input plumbing. Gate it on a marker file so it can
never run in release:

```kotlin
LaunchedEffect(Unit) {
    if (!java.io.File(context.filesDir, "autopilot").exists()) return@LaunchedEffect
    delay(3000); step = 1                       // advance the UI exactly like a tap
    delay(3000)
    permissionLauncher.launch(arrayOf(READ_SMS, RECEIVE_SMS, POST_NOTIFICATIONS))
}
```

Create the marker from the host:

```bash
touch /home/pengu/.local/share/pengudroid/data/<pkg>/files/autopilot
```

This is how the SMS-permission flow was verified when the synth click kept landing on
the spinner. It is faithful because it calls the *same* launcher the button does.

### 3. A coordinate click *after* the screen is up

Boot interactively (frames dumping), wait until the screen you want is on disk, then
launch a **second, short-lived** guest whose `PENGUDROID_SYNTH_CLICK` fires... — no. The
click is bound to one guest launch. The practical version: make the app take less time
to reach the screen, or use the autopilot. Do **not** burn an hour trying to
coordinate one fixed-time click with a variable-latency screen.

---

## Finding the coordinates

Pixel coordinates are in **display space = the app's framebuffer** (e.g. 720×1280), the
same space as the dumped frame `.ppm`. To locate a button:

```bash
# 1. dump a frame (PENGUDROID_DUMP_FRAME, DUMP_FRAME_EVERY=1), convert to PNG
# 2. find the coloured button rectangle, e.g. brand green #2F6B57
python3 - <<'PY'
from PIL import Image
im = Image.open('frame.png').convert('RGB'); W,H = im.size; px = im.load()
def hit(p): return abs(p[0]-47)<25 and abs(p[1]-107)<25 and abs(p[2]-87)<25
rows=[y for y in range(H) if sum(hit(px[x,y]) for x in range(W))>50]
print("button spans y", rows[0], "..", rows[-1], "centre", (rows[0]+rows[-1])//2)
PY
```

Then click the centre. For View-based apps, `PENGUDROID_PROBE_VIEWS=1` dumps the tree
with each view's rect, which is even more direct.

---

## Proving a click landed (don't trust the log alone)

A click that "injected" but hit the wrong screen is the #1 false positive. Prove it
**downstream of the click**:

1. **Screenshot changes to the expected screen.** Capture after the click and check the
   new frame differs in content (not just a spinner rotating).
2. **A log line behind the handler.** Add a temporary
   `Log.w("DBG","clicked")` inside the `onClick` / Compose lambda and grep for it.
   (Remove before shipping.)
3. **Persisted state changed.** If the click writes a pref / DB row, read it back.

If a coordinate click produced `synthetic action=0/1` but the screen didn't change, the
click landed on the wrong element or before the screen was up — go to timing, not to
"input doesn't work".

---

## Anti-patterns (each one cost real time)

| Don't | Why | Do instead |
|-------|-----|-----------|
| `pengudroid tap x y` and trust "tapped" | uinput is usually absent; it's a no-op that lies | `PENGUDROID_SYNTH_CLICK` |
| Script taps via sway/`ydotool`/`wtype` | seat has no pointer (`capabilities:0`, `devices:[]`) | synth env vars — no device needed |
| Assume Compose labels are clickable | Compose draws text on a Canvas; no `TextView`s exist | coordinate click / autopilot |
| Time a single fixed click to a slow screen | the click fires at startup, before your screen | drive state in-app (autopilot) |
| Conclude "headless can't tap" | it can — you were using the wrong mechanism | this doc |

---

## The one-paragraph summary

`pengudroid tap` (uinput) is dead in headless containers — don't use it. The guest
apphost injects **real** pointer events from `PENGUDROID_SYNTH_CLICK=x,y` (coordinate)
and `PENGUDROID_CLICK_TEXT=label` (View apps), no device or focus needed. The click fires
once, early in startup, so either click by unique text (View apps), drive the app with a
debug-only autopilot (Compose), or accept that one fixed-time click can't chase a
variable-latency screen. Always prove the click by a change *downstream* of it.
