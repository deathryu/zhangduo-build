---
name: ictrl-phone-control
description: Control an iPhone over HTTP to automate real apps — tap, type, swipe, read the screen's view tree, launch apps, take screenshots. Use when the user asks to operate a phone, drive an iOS app, automate a mobile task (search a product, check an order, fill a form), or inspect what's on a device's screen. The service is 掌舵 (Zhangduo), JSON-RPC 2.0 on port 8210; requests are encrypted, so drive it with a client downloaded from the device (a static CLI needing no interpreter, or a Python one) rather than hand-written HTTP.
skill_version: "1.0.32"
---

# 掌舵 — control an iPhone over HTTP

掌舵 runs on the iPhone and serves UI automation as **JSON-RPC 2.0 over HTTP, port 8210**, encrypted. Under 15K characters — **read it whole, once**, not in `head`/`grep` pieces.

## Quick start

On the phone (e.g. Minis) — the device is `127.0.0.1`:
```bash
C=~/.ictrl/bin; I="sh $C/ictrl.sh"
[ -f $C/ictrl ] || { mkdir -p $C && wget -qO $C/ictrl http://127.0.0.1:8210/skill/clients/cli && wget -qO $C/ictrl.sh http://127.0.0.1:8210/skill/clients/cli.sh; }
$I call device_info                       # 401 → $I pair (user taps Allow)
$I call resolve_app '{"text":"<brand>|<store name>|<alias>"}'  # every name it may go by
$I call launch_app '{"bundle_id":"<id>"}'
$I call page_source '{"visible_only":true,"max_children":50}'
$I call find_element '{"element_id":"<label>"}'           # → ref
$I call tap '{"ref":"<ref>"}'
```
- `device_info.skill_version` newer than this file's frontmatter (or `protocol_version` differs) → `$I update <folder holding this file>`, then re-read it. Device older: don't downgrade; use only its `capabilities[]`.
- Keep the client in `~/.ictrl/bin` — **not** `/var/minis/workspace`, which ignores the exec bit ("Permission denied").
- Elsewhere: `curl -o ictrl_rpc.py http://<host>:8210/skill/clients/python`, then `python3 ictrl_rpc.py --host <host>:8210 call …`. The CLI takes `--host`/`ICTRL_HOST`.
- **No address?** Have the user turn on *Nearby Discovery* (needs Remote Access, Wi-Fi on). `ictrl_rpc.py scan` finds it on the LAN, or from macOS with no shared network; `--nearby "<name|id>"` replaces `--host`. First use pairs (one Allow).
- Keys: `~/.ictrl/token.json`, one per device (`/whoami` id) for USB, LAN, nearby; reuse (30-day idle expiry). Re-pair only on a real `401`; pairing waits for the user (≥60s timeout, no early retry).

## Rules — read these first

**IMPORTANT — the rules agents break most:**
- **IMPORTANT: no `sleep` in your commands.** Actions already wait for the screen to settle (`settle.stable`) — read right away (see Waiting).
- **IMPORTANT: never discard or cut a reply.** No `>/dev/null`, `| head -N` or regex filter on `tap`/`page`/`swipe`/`type`/`find_element`: `moved`, `hint`, `app_note`, `ref` and errors are in there. Check a `ref` is non-empty before tapping it.
- **IMPORTANT: read a screen once.** To narrow it, save the reply to a file and grep that, or pass `filter` — don't re-run `page_source` with a new regex.

1. **Open apps by bundle id, never by tapping home-screen icons.** `resolve_app` with every name it may go by in **one** call (brand, store title, English/Chinese) → `launch_app`. `country` picks the store (default `us`; `cn` for China-only apps).
2. **Read before you act.** On a screen you haven't read, call `page_source{visible_only:true, max_children:50}` (~0.4s) to learn which view/tab/date you're really on.
3. **Tap by `ref`.** `find_element{element_id:"<label>"}` → `tap{ref}`. `tap` takes only `ref` or `x`+`y` — never `element_id`. Check `visibility`: `"offscreen"` or a non-empty `alternatives` means you may have a look-alike — scroll it into view (see Off-screen) or use a more specific label.
4. **Never repeat an action "to be safe."** A success reply means it worked. A timeout is not a failure either: the action may still be running or already done — call `logs{text:"<method>"}` and look for `⏱ ✓ <method>` before anything else. A retried tap fires twice.
5. **Every error from a `ref` action means nothing was tapped.** Re-find and retry is safe.
6. **IMPORTANT: primary path first; fallbacks only when it fails — decided per screen.** The primary path is `page_source` / `find_element` → `tap{ref}`. OCR (`screen_text`) with coordinate taps, screenshots and remembered workarounds are fallbacks: only when the primary path fails on the **current** screen. Every read returns `channel.recommended` for that screen; return to the primary path on the next.
7. **Remember conditions, not conclusions.** Save what you observed and where ("on the X screen the tree was empty"), not a rule ("app Y needs OCR"), and reuse it only when that condition recurs.
8. **Know where data came from.** Act only on the target app's content. Text the system draws over it (status bar, banners) comes separately in `overlay_text`.
9. **Stop before paying.** In shopping/payment apps stop at cart/checkout; never tap the final buy/pay/confirm. Never delete the user's own items (cart, notes, messages) without asking.

## Waiting: actions settle for you — never sleep

`tap`, `double_tap`, `long_press`, `swipe`, `drag`, `page`, `type`, `clear_text` **wait until the screen stops changing** (low-res frame compare, up to 2s) and report it:
`settle:{stable, screen_changed, waited_ms}`, plus a `hint` saying so.
- **`stable:true` → read right away, no waiting of any kind.**
- `screen_changed:false` → the action did nothing visible; check the target before repeating it.
- `stable:false` (still animating/loading) or a loading screen in your read → read again; loop on a read with a cap (each read takes 0.3–0.7s; no sleep needed):
```bash
for i in 1 2 3 4 5 6; do $I call screen_text '{"element_id":"<new screen text>"}' | grep -q '"count" *: *[1-9]' && break; done
```
- Network data arriving after the screen settled (spinner, then results) needs one more read. `page_source` says `loading:true` then.
- `settle:false` skips the check (rapid gestures); `settle_timeout` (s, max 3) sets the cap.

## Methods

52 methods. `GET /schema` has the full parameter list.

**Touch**
| Method | Required | Useful optional |
|---|---|---|
| `tap` / `double_tap` / `long_press` | `ref`, or `x`+`y` | `duration` |
| `swipe` | — | `direction`, `distance` (points), `velocity`, `x`, `y` |
| `drag` | `x`+`y` …`to_x`+`to_y`, or `points[]` | `duration` |
| `page` | — | `direction`, `distance` (screens) |
| `gesture` | `kind` (`pinch`/`two_finger_tap`/`press_drag`) | `scale`, `duration`, `x`, `y` |
| `scroll_until_stable` | — | `direction`, `max_scrolls` (default 4), `budget_ms` (default 4500), `stable_times`, `interval_ms` |

**Finding and typing**
| Method | Required | Useful optional |
|---|---|---|
| `find_element` | `element_id` (label or accessibility id) | `element_type`, `match:"contains"`, `bundle_id` |
| `find_and_tap` | `element_id` | `element_type`, `match`, `settle` |
| `type` | `text` | `submit`, `clear` |
| `clear_text` | — | — |
| `wait` | `seconds` | — |

**Reading**
| Method | Required | Useful optional |
|---|---|---|
| `page_source` | — | `visible_only`, `max_children`, `filter`, `bundle_id`, `enhanced`, `max_depth`, `max_elements` |
| `screen_text` | — | `element_id`, `bundle_id` (Vision OCR) |
| `screenshot` | — | `scale`, `format`, `quality` |
| `stream` | — | `count` (1–8), `fps`, `quality`, `scale`, `changed_only` |
| `page_signature` | — | `bundle_id`, `icons`, `visual`, `visual_tolerance` |
| `icon_memory` | `action` | `label`, `index`, `point`, `frame`, `id`, `bundle_id`, `visual`, `visual_tolerance` |
| `page_diff` | — | `baseline`, `bundle_id` |
| `wait_change` | — | `timeout_ms`, `bundle_id` |
| `chat_anchors` | — | `zone`, `bundle_id` |
| `chat_messages` | — | `last`, `bundle_id` |

**Apps**
| Method | Required | Useful optional |
|---|---|---|
| `resolve_app` | `text` | `country` |
| `launch_app` / `activate_app` / `terminate_app` | `bundle_id` | — |
| `list_apps` | — | — |
| `app_recent` | — | `limit` |
| `app_cache` | — | `action` |

**Device**
| Method | Required | Useful optional |
|---|---|---|
| `device_info` | — | — |
| `status` | — | — |
| `home` | — | — |
| `lock` / `unlock` / `is_locked` | — | — |
| `set_brightness` / `get_brightness` | `value` (0…1) | — |
| `set_idle_timer` | `enabled` | — |
| `pasteboard_get` | — | — |
| `cleanup` | — | — |
| `doctor` | — | — |

**Server and scripts**
| Method | Required | Useful optional |
|---|---|---|
| `logs` | — | `text`, `max_elements` |
| `reset` | — | — |
| `config` / `config.get` / `config.set` | `key`+`value` | `reset` |
| `stream_ticket` | — | — |
| `script.list` | — | — |
| `script.save` | `name`, `code` | — |
| `script.run` | `name` or `code` | `args`, `max_calls`, `timeout_ms` |
| `script.delete` / `script.reload` | `name` | — |

The method is `type`, not `type_text`. `element_type` only filters — `element_id` is always required. `GET /schema` lists every method and parameter.

Most responses carry a **`hint`** (what limited the result, what to do next) — read it, above all on empty or negative results.

## Timeouts and recovery

- The server answers a UI call after **6s** (15s for `page_source`, `screen_text`, `find_and_tap`) even if still working. A stuck call can't be cancelled, and calls behind it time out too, saying *"has NOT run yet: queued behind X"*: they will still run later, so **do not resend them**.
- Work is split across four lanes: **actions**, **long reads** (`page_source`, the trees, `screen_text`, `find_element`, `scroll_until_stable`, `wait_change`, signatures, `chat_*`, `stream`), **`script.run`**, and **non-UI housekeeping** (`logs`, `config`, `reset`, `list_apps`, `resolve_app`, `is_locked`). A long read no longer holds up a tap — the tap waits for the one read in progress, not for every read queued ahead of it. XCUITest still takes the main thread one call at a time, so this is shorter queueing, **not parallelism**: never assume two UI calls ran at once.
- After two timeouts in a row, UI calls are rejected at once (the message names the stuck call). Recovery: `reset`, then poll `logs` every few seconds until it ends (typically 15–45s), then retry. `reset` can't stop a running call.
- **Only `logs`, `config` and `reset` answer while the UI queue is stuck.** `device_info` shares the UI queue, so it's no health probe; use `logs`.
- Client timeout ≥30s. After restarting your side, reuse the cached key and `bundle_id`s, then bring 掌舵 back with `activate_app`.

## Finding and tapping

- `find_element` matches exact label → accessibility id → value → (with `match:"contains"`) substring. **An element in view always beats an off-screen one**: a calendar holds "25" in three months. The result has `visibility` (`in_view`/`partial`/`offscreen`), and when several matched, `alternatives[]` + `match_count`.
- A `ref` re-resolves the live element at tap time. If its app went to the background (system sheet, another app), the tap is refused at once: *"belongs to X, which is now in the background"*.
- **Off-screen** → loop `page{direction}` → `find_element` until `in_view`; `moved:false` = the end, it isn't there. Paging is the only way to reach an off-screen element: there is no scroll-to-element shortcut.
- **Text on screen ≠ accessibility label** (common). Copy the label from `page_source`, or use `match:"contains"`. An accessibility `identifier` shown in `page_source` is the most stable `element_id` of all. Duplicate labels → add `element_type`.
- **Nothing matches but you can see it** → a custom control with no label (the failure lists what *is* on screen). Take its frame from `page_source` and `tap{x,y}`. If it will be needed again, name it once — see *Controls with no words on them*.
- A coordinate `tap` returns `hit` (the element under the point, sampled before tapping) or `hit_warning` (nothing labelled there: likely empty space). `covering_layer:true`: a dialog/login layer covers the point and got the tap.
- **Web pages often don't appear in the accessibility tree** (Safari: chrome only, `foreground_is_browser:true`; some in-app web views expose it). Trust `channel.recommended`; on `ocr` use `screenshot` → locate → `tap{x,y}`.
- A **system alert** over the app (`system_alert:true`) blocks its ref actions. Answer it: `find_element{element_id:"<button>", bundle_id:"com.apple.springboard"}` → `tap{ref}`.
- **`blocked_by:"captcha"`** (anti-bot slider/puzzle) or **`"rate_limit"`** ("take a break", "too busy"): never try to solve it — drags on it are refused. Use `close_candidates` or back out, wait, or report the step blocked. `promo_popup`: close it, never claim.

## Controls with no words on them

A third-party tab bar, a toolbar glyph, the round "jump to newest" arrow in a chat: the tree reports a `Button` with an empty label and an empty identifier. `find_element` has nothing to match on, OCR has nothing to read, and `page_signature`'s `anchors` skip it outright. Its **position** is the only knowable thing, so that is what gets remembered — and, eight bytes cheaper than a name, its picture.

- **Reading** — `page_signature` returns two extra lists beside `anchors`. `unlabeled[]` is up to 8 on-screen wordless controls, top to bottom, each with `index`, `at`, `size`. `icons[]` is those controls once they have names, with `label`, `at`, `size`, `match` (`same_page` when the page hash matched too, `moved` when only the position did, `visual` when the picture found it somewhere else), `confidence` (1.0 / 0.6 / 0.5), `hits`, `fp` (whether a picture is on file) and `distance` when a picture was consulted.
- **With pictures** — pass `visual:true` and every geometric hit gets a second opinion: that control's rectangle is taken from one screenshot, cut to 32×32 greyscale, reduced to a 64-bit dHash and compared with the stored one. Within `visual_tolerance` bits (default 10 of 64) the hit is confirmed and its `confidence` rises; beyond it the hit is still reported but demoted to 0.4, marked `suspect:true` and counted in `icons_suspect`, because the position is right and the glyph may not be. A looser crop than the one that was stored is enough to move the hash past ten bits on its own, so the picture advises and never vetoes. Costs one screenshot (~110ms) and a small draw per candidate, so it is off unless asked for.
- **Naming one** — read a screenshot, decide what it does, then one call: `icon_memory{action:"set", label:"跳到最新消息", index:0}`. `index` comes straight from `unlabeled`. Knowing the spot already? `point:[179,716]`, `x`+`y`, or `frame:[x,y,w,h]` do the same job. One screenshot is taken as part of the call and eight bytes of picture go into the note; `visual:false` leaves a position-only note instead, and `dhash` in the reply says which you got.
- **Later** — `page_signature` on that page answers `icons:[{label:"跳到最新消息", at:"179,716", match:"same_page"}]`. It says **what the control is and where it is; it never taps.** Press it with `tap{x,y}` when pressing it is what you actually want.
- **Finding it again by picture** — `icon_memory{action:"match", label:"跳到"}` (or `id`) photographs every wordless control on the screen in front, scores each against the stored picture and answers `{found, distance, second_distance, ambiguous, at, size}`. This is the part that survives a bar rebuilt in a different order, a different device width, or an update that merely moved things around. `ambiguous:true` means best and second-best were within 4 bits — two controls here look alike, so read it as a hint and press nothing.
- **After a reskin or an app update** — a stale picture is worse than no picture, because it would veto true hits. When `suspect:true` starts turning up on a screen you can see is correct, `icon_memory{action:"refresh"}` re-photographs every note on the current screen and answers `{asked, updated, not_on_screen[]}`. Run it from the page those notes belong to; a note that is not on screen is left alone rather than re-pointed by guesswork.
- **Managing** — `icon_memory{action:"list"}` for this app, `{action:"delete", id:"ic_1a2b3c"}` or `{action:"delete", label:"跳到"}` (substring), `{action:"clear"}` (this app only; `all:true` wipes every app).
- A note is filed against bundle + page signature + position as a **fraction of the screen**, so it survives a rebuilt view and a different device size. A signature mismatch with a matching position still hits, marked `moved` — read those as hints, not facts. A stored picture settles it: right place with a matching glyph is a fact, right place with a different glyph is a different control.
- Name only what will be met again. A one-off glyph costs more to describe than to tap by hand, and a library nobody maintains is worse than none: a wrong name turns into a wrong tap every time that page opens.

## Typing and searching

1. The search "bar" on a home screen is often a Button that opens a search page. `find_element` returns `is_text_input`; if false, tap it, then find the real field: `find_element{element_id:"<placeholder>", element_type:"textfield", match:"contains"}` → `tap{ref}`.
2. `type{text, submit:true}`. `submit` presses Return/Search. Didn't search? Tap the screen's own search control; don't re-type.
3. **Trust success.** A `type` with no warning went in; a failed one is an error. Old content on the next read: read again, don't re-type.
4. **Typing appends.** To replace, `type{text, clear:true}` or `clear_text` first. `append_warning` = you appended.
5. Some custom inputs (chat bars) drop focus on typed keys; `type` then taps the on-screen keys (`via:"keyboard"`, ~1s/char, Chinese via pinyin; never presses Send).
6. `page_source` carries `keyboard` (`visible`, `covers_from_y`). Coordinates read before it appeared are stale: content above it shifted.

## Reading the screen

- **Default: `page_source{visible_only:true, max_children:50}`** — on-screen nodes only, well under 1s even on long feeds.
- `filter:{text|label|type:"…"}` returns matching nodes + ancestors — cheap harvesting of repeated values (prices, titles).
- **`tree_growth:true`**: the list keeps rows you scrolled past; 掌舵 then reads only its visible cells (`visible_cells`).
- `enhanced:true`: whole tree + text drawn in images (`ocr_only`). Slower; only when asked.
- **Thin tree?** When `channel.recommended` is `ocr` (or `sparse_hint`/`viewport_warning` appears), read with `screen_text`: text plus tap points.
- `max_elements` (default 2000, cap 4000): on `truncated:true` narrow with `filter`/`visible_only`, don't raise it.

## Reading a chat

Built for a conversation screen, where the tree is deep and most of it is chrome.

- `chat_anchors` answers the per-turn questions in one read: send button, mic, stop, whether a reply is in flight, error text. `zone` narrows it.
- `chat_messages` is the transcript **as a reader sees it** - newest bubbles only, each with a side - instead of you parsing frames and control types out of a hierarchy.
- A bundled script `chat_digest` does the same in one call: `script.run{name:"chat_digest"}`.
- Both are read-only. Use them before `page_source` on a chat screen: they cost a fraction of the tree and return what you actually wanted.

## After installing a build

- **One command, one verdict**: `script.run{name:"acceptance"}` runs a fixed read-only sweep and returns JSON: `verdict` (`pass`/`fail`), `passed`/`failed`, `failed_checks`, per-check `ms`, plus `runner` version and `foreground` bundle.
- It checks: `status` (server alive, version), `device_info` (point/pixel/scale agree), `page_signature{fresh}` (tree read on the slow lane), `wait` (action lane not blocked by a read), `app_recent`, `doctor` (AX query + cache), `stream{count:1, scale:0.1}` (zero-token probe), and the script surface count.
- Add `args:{chat:true}` to include `chat_anchors` + `chat_messages` — only meaningful with a chat screen in front. `args:{stream:false}` skips the frame probe.
- It deliberately does **not** tap, swipe or scroll: the device stays on the page you left. Script-lane wedging and `max_calls` trips cannot be self-tested (`script.run` is invisible to scripts) - check those with the caller's own loop.

## Change detection

- `page_signature` hashes the hierarchy with every number blanked, so a ticking counter or a clock does not read as a change. ~0.2s once cached.
- `page_diff` returns what appeared and what disappeared since a baseline, with the text. Cheaper and far more informative than comparing screenshots: it names the change, not just its location.
- `wait_change` blocks **on the device** until the screen changes. Use it instead of polling with your own loop - each poll is a round trip, this is one call.
- `stream{count, changed_only}`: 1-8 JPEG frames from one call, `changed_only` dropping byte-identical repeats.
  **Use it as a zero-token probe**: read `count` / `skipped_unchanged` / `at_ms` / `signature` and ignore the images when all you need is "did anything move". Do not feed the frames to a model billed per image - that is what `screenshot` is for, and you rarely need either.

## Scrolling

- **Long lists/feeds**: `page` moves ⅔ of a screen, no momentum. Read, page, read again; don't read with `swipe`.
- `page` reports `moved`. **`moved:false` (`at_end:true`) means stop** (a loading page also looks unmoved: read once more if more is expected). `keyboard_closed:true`: only the keyboard closed; page again.
- `position` says where you are; trust it only with `confidence` `estimated`/`exact`.
- **`scroll_until_stable`** when you do not know how far to go: it scrolls one direction until the content stops moving. `max_scrolls` defaults to 4 and `budget_ms` (default 4500) caps the whole call - each step is ~1-1.5s, so more steps push it past the RPC budget. `budget_exhausted:true` means it ran out of time with content still moving: that is where you got to, not the end. Call again to continue. `at_end:true` is the real stop signal.

## Apps

- `resolve_app` looks offline first (`opened_here` = launched on this device before — use it directly; then a built-in catalog), else the App Store. Only `opened_here` is about *this* device.
- **`launch_app` is the real install test**: success = installed, error = not. Newer iOS refuses `list_apps`; it then lists only apps opened via 掌舵 (`source:"opened_history"`). Never report "not installed" from a lookup or an empty list.
- **No target app**: reads and actions apply to what is on screen. Apps jump (login, payment, ads): after a surprise, read first.
- Coordinate actions and `type` return `page_check`; **`same_page:false`** = the screen had changed, before the action, since you last saw it: read, check what you hit, fix.

## Coordinates and screenshots

- `tap`/`swipe`/`drag`, `page_source` frames and OCR boxes are all **points**.
- `drag{points:[{x,y},…],duration?}` (capability `drag_path`): one finger through 2–64 points, no lift at corners. `duration` 0.1–10s (default 1), split equally; keep each segment ≥ one frame (~17ms). A repeated point holds. Not with endpoints/refs.
- Screenshots are pixels: `point = pixel / scale`, using the **`scale` from that screenshot response** (default 2), not `device_info.screen_scale` (the panel's 3).
- **Split view** (`split_screen`): coordinates and frames stay whole-screen points; `device_info.app_frames` has each app's window. Pass `bundle_id` to find/read/tap one side; a tap landing outside that app's window is refused.

## Scripts - data, not a reinstall

A script is data the runner executes; changing one is `script.save`, not a new build.

- `script.list` -> installed scripts plus **what a script may call**. A script reaches the device through `zd.<method>(params)` and logs with `console.log`.
- `script.save{name, code}` compiles before writing: a syntax error is refused at save time, so a broken script never lands.
- `script.run{name|code, args?, max_calls?, timeout_ms?}` - inline `code` wins over a saved script; `args` arrives as the function argument.
- `max_calls` (default 120) caps device calls per run and stops with an error, not a silent truncation.
- **An endless loop (`while(true){}`) cannot be interrupted from outside.** It runs on its own lane now, so it no longer freezes taps and reads - but that lane stays wedged and further `script.run` calls are refused with the reason until the runner is relaunched. Everything else keeps working. Do not write unbounded loops; if a script needs a loop, bound it.

## Diagnostics

- `device_info.system`: `screen_locked` (black screenshots, dead taps; `unlock` only wakes the screen, `home` leaves the app; a passcode needs the user), `foreground_app`, `foreground_is_browser`, thermal/memory/battery.
- `logs{text?, max_elements?}`: recent log lines over the normal channel. `⏱ ✓ <method>` = completed, `⏱ TIMEOUT`, `⛔️`/`✅` channel state. `GET /logs/history?date=YYYY-MM-DD` keeps logs across crashes (byte endpoints need a `stream_ticket`).
- `reset`: clears refs and rebuilds the UI channel state, then `launch_app` the target. `config{stop_server:true}` stops the runner (keys persist); relaunch it on the device.
- `/schema` unreachable = the runner isn't running; the user must start it (the Developer Disk Image is lost on reboot).
- On cellular the device isn't reachable over the LAN.

## Protocol

No bundled client usable → the Python client (`GET /skill/clients/python`) is the reference for pairing (X25519) and the request envelope (HMAC-SHA256). Follow it exactly.
