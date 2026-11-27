# The 2026 landscape of UI tools for coding agents

**Why this doc exists.** An agent that has to "launch this app and check it works" is really asking
*how do I perceive a UI and act on it, without a human?* That question now has a crowded, fast-moving
answer, and picking the wrong layer costs exactly the kind of time this repo is about avoiding.

This is a survey, grounded in **primary sources** (project READMEs, vendor docs) as of **late 2026**,
not blog summaries. Every claim below is linked. It ends by mapping the options onto the goftar /
PenguDroid workflow in [`WORKED-EXAMPLE.md`](WORKED-EXAMPLE.md).

> **The one-line thesis:** the industry has converged on **the accessibility tree, not pixels, as the
> agent's eyes** — and on **CLI + skills, not MCP, as the delivery mechanism for coding agents.**
> Everything else is detail.

---

## 1. The perception question: tree vs pixels

The single most important design decision for any UI-driving agent is *what it looks at*.

| Approach | What the agent gets | Tokens | Determinism |
|----------|--------------------|--------|-------------|
| **Screenshot / vision** | pixels; needs a vision model or OCR | high (image tokens) | low — coordinates drift |
| **Accessibility tree** | roles, names, values, refs | low (text) | high — stable refs |
| **Both** | tree for text/refs, pixels for layout/visibility | medium | high + visual fallback |

The measured gap is large, and it's now documented in the primary literature. **Hybrid Computer Use**
([arXiv:2610.41432](https://arxiv.org/abs/2610.41432), Microsoft Research) reports that giving an agent
an accessibility-tree channel instead of a **screenshot-only loop** gains **+6.48 points** on
**OSWorld 1.0** across four frontier models, while using **17% fewer steps** and **30% less cost**.
The same paper times a single LibreOffice task: a pure-GUI loop takes **6 model turns / ~41 s**; the
tree-first agent finishes in **4 turns / ~27 s**. Tree-first isn't a style preference — it's fewer
tokens, fewer turns, and more tasks solved.

*(Widely-cited secondary figures — OSWorld screenshot-only ≈ 7% vs. a compressed tree ≈ 20.7% — point
the same way; we lead with the primary paper above.)*

Where OCR still wins: text baked into a canvas, an image, or a game surface — anything with no
accessible node. That is exactly where this repo's own `pd-fast.sh` OCR step sits (see §5).

---

## 2. Layer A — Web / browser agents

The browser is the most mature target, because every page has a DOM, and Playwright already exposes
an accessibility snapshot of it.

### `microsoft/playwright-mcp` — the reference implementation

The de-facto standard, and the clearest statement of the philosophy. From its README:

> "enables LLMs to interact with web pages through **structured accessibility snapshots, bypassing
> the need for screenshots** or visually-tuned models."

- Tools are `browser_*` (`browser_snapshot`, `browser_click`, `browser_type`, …); `browser_snapshot`
  is described as **"better than screenshot"**.
- `browser_find` searches the snapshot like `grep -C` instead of dumping the whole tree — a direct
  token-saving move.
- Vision is *opt-in* via `--caps=vision` for coordinate-based tools, only for elements the tree omits.

**Source:** <https://github.com/microsoft/playwright-mcp>

### `microsoft/playwright-cli` — the same engine, CLI + skills

Notable because it states the **industry shift out loud**. Its README contrasts the two forms:

> "Modern **coding agents** increasingly favor **CLI-based workflows exposed as SKILLs over MCP**
> because CLI invocations are more token-efficient: they avoid loading large tool schemas and verbose
> accessibility trees into the model context."

So the CLI exposes `snapshot`, `find`, `click <ref>`, `screenshot`, sessions (`-s=name`), tracing,
video, and a **`show` dashboard** with live screencast + remote control. The browser is driven by
shell commands the agent already knows how to compose — no MCP handshake, no schema tax.

**Source:** <https://github.com/microsoft/playwright-cli>

### `vercel-labs/agent-browser` — a fast native CLI

A **Rust CLI** that gives an agent a browser "one command at a time." `snapshot` returns the page as
compact text with a ref such as `@e1` for each element; the agent acts on the ref, reads the page
again, and repeats. A background daemon keeps the browser open between calls, so each step is one
short shell command. npm-installable (`npm i -g agent-browser`), native binaries for macOS/Linux/Windows,
Apache-2.0, and **54.3k stars** as of late 2026 — the most-adopted CLI of this kind. It also ships
version-matched **skills** (`agent-browser skills get core`) and an optional `agent-browser mcp` server.

**Source:** <https://github.com/vercel-labs/agent-browser>

**Takeaway for agents:** for anything with a DOM, use the tree. Reach for Playwright CLI / agent-browser
from the shell; treat screenshots as a fallback, not the default.

---

## 3. Layer B — Desktop computer-use agents

Driving a whole OS (not one browser tab) is harder: apps disagree about accessibility, and the agent
may need to operate the *user's* machine without hijacking it.

### `microsoft/Hybrid-Computer-Use` (HCU) — tree **and** pixels, explicitly

The most principled design. It adds exactly **two MCP tools** next to the agent's existing shell/file
tools — the point being you *mix* code and GUI:

- **`AX`** — the accessibility tree, with modes `apps` / `observe` / `find` / `act`. Names apps,
  windows and controls with short refs (`a1`, `w1`, `r12`), and **one `AX act` call runs up to 64
  ordered steps with in-call waits**, returning only a compact tree *diff*.
- **`GUI`** — full-desktop screenshots (plus region zoom) and batched pointer/keyboard input.

Both channels run in **one Go core**, with a **layout guard**: before any input, HCU re-checks the live
target of every `AX` action and the on-screen position of every `GUI` coordinate, and *rejects* a stale
plan instead of clicking the wrong control. The shell and Python SDK share one daemon per desktop, so
refs carry over. Cross-platform (Linux AT-SPI2 / macOS AXUIElement / Windows UIA), MIT, from Microsoft
Research. The name is the thesis: *hybrid* — use each modality for what it's good at.

**Measured (primary):** on **OSWorld 1.0** HCU scores **70.13%** vs. CUA Driver's 62.47% — **−59.1%
cost**; on **Windows Agent Arena**, **80.86%** vs. 71.89% (**−50.6% cost**). Same models and harness
throughout, so the only variable is the interface.

**Source:** <https://github.com/microsoft/Hybrid-Computer-Use> · paper <https://arxiv.org/abs/2610.41432>

### `BogdanStamenovic/use-computer` — the agent gets its *own* desktop

Aimed at the "don't take over my screen" problem. It spins up a **second, isolated GNOME Shell on
Wayland** — its own session bus, accessibility bus and virtual monitor — and drives *that* via MCP,
offering screenshots, mouse/keyboard, **the accessibility tree with clickable refs, and OCR**. You can
`watch` it, or drive your real session with `--real`. Honest about limits: **GNOME-on-Wayland only**,
since it uses Mutter's private RemoteDesktop/ScreenCast APIs.

**Source:** <https://github.com/BogdanStamenovic/use-computer>

### `Perception-Dynamics-Inc/a11y-computer-use` — accessibility-first by name

A computer-use harness that leads with the accessibility tree (rather than treating it as an add-on),
consistent with the OSWorld data above.

**Source:** <https://github.com/Perception-Dynamics-Inc/a11y-computer-use>

### Windows-native: `FlaUI`

On Windows the accessibility layer is **UI Automation (UIA)**, and **FlaUI** is the mature managed
wrapper for it — `FlaUI UIA3` is exactly the Windows provider HCU plugs in (per HCU's platform table),
and separate MCP wrappers around FlaUI expose UIA as agent tools. UIA is the Windows analogue of the
AT-SPI2 tree on Linux and AXUIElement on macOS.

**Takeaway for agents:** desktop use is **tree-first with a pixel fallback**, and the best tools let
you run the agent in an *isolated* desktop so it never fights the user for the mouse.

---

## 4. Layer C — Mobile / Android (the one that matters here)

This is where an APK agent actually lives, and it splits cleanly by *how the device is provided*.

| Tool | Transport | Device source | Perception | Fits headless CI? |
|------|-----------|---------------|-----------|-------------------|
| `mobile-next/mobile-mcp` | MCP (+ HTTP) | emulator / sim / real / cloud | **a11y tree first**, screenshots fallback | needs a device |
| `appium/appium-mcp` | MCP | Appium (UiAutomator2/XCUITest) | locators + tree | needs a device |
| `Rikinshah787/agent-phone` | MCP | boots an emulator for you | tree + screenshots | needs emulator/KVM |
| **PenguDroid** (this repo) | CLI | **no emulator, no KVM** | **frame dump + OCR / prefs** | **yes — the whole point** |

### `mobile-next/mobile-mcp`

States the philosophy directly:

> "**Accessibility-first — fast and cheap**: drives apps from the native **accessibility tree**
> (no vision model, no image tokens), falling back to screenshots + coordinates only when needed."

One API across iOS/Android and simulator/emulator/real/cloud. Its tools are `mobile_*`:
`mobile_list_elements_on_screen`, `mobile_click_on_screen_at_coordinates` (coordinates **or** an element
ref), `mobile_press_button`, `mobile_get_device_logs`, `mobile_list_crashes`, and
`mobile_batch_commands` (run click→type→click, with delays, in one call). It runs over **stdio by
default** or a **Streamable-HTTP** server via `--listen`, and its architecture is built on
**`mobilecli`** — a universal device CLI with a JSON-RPC API — so a shell-first agent can bypass MCP.
It also ships **Mobilewright** ("Playwright for mobile") to turn an agent's exploration into a
deterministic CI test. **Caveat:** it needs a running device (Android SDK + `adb` plus a booted
emulator, or a real/cloud device) — i.e. the KVM-backed path this repo avoids.

**Source:** <https://github.com/mobile-next/mobile-mcp>

### `appium/appium-mcp`

Wraps **Appium** (UiAutomator2 on Android, XCUITest on iOS). Good when you already have Appium/Espresso
infrastructure; heavier to stand up, and again needs a real or emulated device.

**Source:** <https://github.com/appium/appium-mcp>

### `Rikinshah787/agent-phone`

"Give your AI agent a phone. Get a test suite back." One command **boots an Android emulator** (no
Android Studio, no Java) that the agent drives over MCP; interactions are **recorded as a replayable
test** (Maestro-style YAML) that runs without the agent. Great ergonomics — but it boots an emulator,
so it inherits the same KVM/CPU/disk cost the headless path avoids.

**Source:** <https://github.com/Rikinshah787/agent-phone>

---

## 5. Where this repo sits — and why

The tools above are excellent when you **have a device or an emulator**. The entire premise of
`pd-fast.sh` is the case where you **don't**: a headless container (Colab, CI, Docker) with **no KVM,
no GPU, no phone**. There, PenguDroid runs the APK under a userspace Android runtime and the only
"perception" available is a **frame dump** — which is why this repo's rung-3 evidence is a
**screenshot + OCR**, not an accessibility tree.

That is not a downgrade; it's the correct tool for the constraint. Map the layers onto our ladder:

| Our rung | What it is | Which ecosystem tool it resembles |
|----------|-----------|-----------------------------------|
| **1 static** (`pd-doctor.sh`, `pd-jni-check.sh`) | artifact correctness, no UI | nothing — this is *cheaper than any UI agent* |
| **2 host engine** (tinyasr `verify.c`) | logic, no Android | a unit test / harness |
| **3 headless UI** (`pd-fast.sh`) | boot + render + OCR | the **vision-fallback** end of `mobile-mcp`, forced by headless |
| **4 real device** | taps, mic, playback | `mobile-mcp`, `appium-mcp`, `agent-phone`, or `adb input` |

Three practical conclusions:

1. **The cheapest layer always wins.** A tree- or pixel-driven UI agent is still ~30 s/launch here;
   a JNI symbol diff is **< 1 s**. §2–§4 tools are how you test *UI behavior*; they should never be how
   you test *link-time correctness*.
2. **Headless ≠ input.** PenguDroid Ack's `tap`/`key` without delivering them (see `WHY-SLOW.md`), so
   even a tree-based mobile agent can't help until you have a real device (rung 4). Rung 3 drives state
   through **app storage/prefs + relaunch**, which is why `pd-fast.sh --tabs` edits `tinyasr.xml`.
3. **If you *do* get a device, adopt the tree.** On an emulator/phone, prefer `mobile-mcp`'s
   accessibility-tree path over screenshot coordinates — the same tree-beats-pixels result from §1
   applies, and you get stable element refs instead of guessed pixels.

---

## 6. The two trends worth internalizing

1. **Tree > pixels** for text and refs — proven on OSWorld and baked into Playwright MCP, HCU,
   use-computer, mobile-mcp, and appium-mcp alike. Keep a pixel/OCR path only for canvas-like surfaces.
2. **CLI + skills > MCP** for *coding* agents — stated outright by both `playwright-cli` and echoed by
   `agent-browser`. MCP still wins for long-lived, stateful, exploratory loops, but a one-shot
   "test this and tell me" task is cheaper as shell commands with a matching skill.

This repo is a data point on trend 2: every rung is a **shell script with an exact command**, not a
protocol server — because that is what a coding agent spends the fewest tokens and least wall-clock on.

---

## Sources (primary)

- Playwright MCP — <https://github.com/microsoft/playwright-mcp>
- Playwright CLI + SKILLs — <https://github.com/microsoft/playwright-cli>
- agent-browser — <https://github.com/vercel-labs/agent-browser>
- Hybrid Computer Use (HCU) — <https://github.com/microsoft/Hybrid-Computer-Use>
  · paper <https://arxiv.org/abs/2610.41432> (OSWorld / Windows Agent Arena results)
- use-computer — <https://github.com/BogdanStamenovic/use-computer>
- a11y-computer-use — <https://github.com/Perception-Dynamics-Inc/a11y-computer-use>
- Mobile MCP — <https://github.com/mobile-next/mobile-mcp>
  · mobilecli <https://github.com/mobile-next/mobilecli>
- Appium MCP — <https://github.com/appium/appium-mcp>
- agent-phone — <https://github.com/Rikinshah787/agent-phone>

*Supplementary (secondary, for the 7%-vs-20.7% OSWorld figures only):*
OSWorld tree-vs-screenshot summary — <https://yourstash.ai/articles/accessibility-tree-vs-screenshot-ai-agents>
