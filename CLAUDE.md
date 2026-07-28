# light-control

macOS menu bar app controlling an SP110E BLE addressable-LED controller.
Swift/SwiftUI/CoreBluetooth, no third-party dependencies.

**Scope is deliberately small:** a brightness slider, an RGB color wheel, four
saved-color preset swatches, and a collapsed "Advanced" section holding the built-in
effect selector and its speed (plus a power toggle and a device picker, both required
to make those reachable).

The preset swatches and the Advanced section were both added after v1 at the user's
request, superseding the original "no presets" and "no speed control" exclusions —
they are intended, not scope creep. Pixel-count configuration, IC model, RGB order and
device renaming remain out of scope. The command layer is extensible so they can be
added later; do not surface them in the UI without being asked.

**Two unrelated things are both called "preset."** The swatches are an **app-side
color palette** (`PresetPalette`) — tapping one sends an ordinary `1E` static color.
The device's own preset/mode command (`0x2C`) selects one of 120 built-in effects and
lives in `AnimationSettings`; the UI calls it **"Effect"** precisely to keep the two
apart. Don't rename it back.

## Build

`xcode-select` points at CommandLineTools, so `xcodebuild` needs an explicit
developer dir:

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project light-control.xcodeproj -scheme light-control \
  -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

The Xcode group is **filesystem-synchronized** (objectVersion 77) — new `.swift`
files under `light-control/` are compiled automatically, no pbxproj edit needed.

`GENERATE_INFOPLIST_FILE = YES`, so there is no `Info.plist` file. Plist keys live
in build settings as `INFOPLIST_KEY_*`. `NSBluetoothAlwaysUsageDescription` is
mandatory — without it the app crashes on first CoreBluetooth access.
`LSUIElement = YES` makes it menu-bar-only (hence the in-panel Quit button; there
is no Dock icon or menu to quit from).

Editing `project.pbxproj` while Xcode has the project open can be silently
clobbered — Xcode flushes its in-memory model over external writes. Close it first.

## Hard-won facts (these contradict the original spec — trust these)

**FFE1 does not support write-without-response on this hardware.**
`properties = 0x18` = Notify (0x10) | Write-with-response (0x08). The
write-without-response bit (0x04) is absent. CoreBluetooth *silently discards*
response-less writes with only a Console warning, so the symptom is "connects
fine, lights never respond". `BLETransport` now selects the write type from
`characteristic.properties` at discovery and supports both. Never hardcode
`.withoutResponse`.

Consequence: in `.withResponse` mode, `canSendWriteWithoutResponse` and
`peripheralIsReady(toSendWriteWithoutResponse:)` **never fire**. The backpressure
signal is `didWriteValueFor` — one write in flight at a time, gated on the ack,
with a 2s generation-guarded timeout so a lost ack cannot wedge the writer
permanently.

**SP110E units do not advertise service FFE0.** FFE0 is only discoverable after
connecting. `scanForPeripherals(withServices: [FFE0])` therefore finds nothing,
ever. The scan is unfiltered (`withServices: nil`) and candidates are labelled
heuristically by advertised name containing "SP110" — labelled and sorted, never
filtered out, so unnamed devices remain pickable.

**`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` is set project-wide.** Every type,
conformance and extension is implicitly MainActor-isolated unless marked
`nonisolated` — including `BLETransport`, which must run on the CoreBluetooth
queue. A standalone `swiftc -typecheck` does *not* apply this setting and will
report clean on code the real build rejects. **Always verify with `xcodebuild`.**

**Only one BLE central can hold the controller at a time.** While this app is
connected the vendor's LED Hue app cannot connect, and vice versa. An empty device
list is most often contention, not a bug. Do not attempt to work around it.

The remaining protocol table below is reverse-engineered and only partly confirmed
against hardware. The `.withoutResponse` claim from the same source proved wrong —
if some commands work and others don't, suspect these opcodes before the transport.

## Protocol

Service `FFE0`, write characteristic `FFE1` (some units also expose `FFE2`; ignore
it). Every command is exactly 4 bytes: three data bytes then one command byte.
Unused data bytes are `0x00`.

| Action | Bytes |
|---|---|
| LED on | `00 00 00 AA` |
| LED off | `00 00 00 AB` |
| Static color | `RR GG BB 1E` |
| Brightness (0–255) | `VV 00 00 2A` |
| Effect / mode | `VV 00 00 2C` |
| Effect speed (0–255) | `VV 00 00 03` |
| Get state (12-byte reply) | `00 00 00 10` |

Defined but unused by the UI: IC model `1C`, RGB order `3C`, pixel count `2D`.

The effect number is sent to `2C` **unmapped** — UI effect *n* → byte *n*, range
1–120 — and the speed slider maps 0–1 across the full 0–255. Both mappings are
assumed, not confirmed on hardware. If effects read off-by-one or stop responding
past some number, fix it in `LightViewModel.animationEffect`'s `didSet`; that is the
only place the mapping exists. Likewise unconfirmed: whether speed `0` means
"stopped" or merely "slowest".

The 12-byte reply to `0x10`, in order: enable flag, preset, speed, brightness, IC
model, channel order, pixel count MSB, pixel count LSB, R, G, B, white brightness.

## Architecture

Three layers; CoreBluetooth types must never leak into the views.

**`BLETransport`** — owns `CBCentralManager` on a dedicated serial queue (not main).
Delegate callbacks reach the main actor through a single `AsyncStream<Event>` hop
rather than per-callback closures; this is what makes the isolation sound, not just
warning-free. Persists `peripheral.identifier` (a system-scoped UUID —
CoreBluetooth never exposes a MAC) and tries `retrievePeripherals(withIdentifiers:)`
before ever scanning. Auto-reconnect backoff 0.5/1/2/4/8s applies to the *saved*
device only; a scanned device is never auto-connected.

**`SP110EDevice`** — command construction and write pacing. **Write throttling is
mandatory**: a dragged slider emits dozens of events/sec and the controller will
choke and drop the link. At most one pending value *per command kind*, latest wins,
intermediates dropped and never queued; 40ms floor plus the ack gate;
`flushPending()` guarantees the final value lands.

**`LightViewModel`** — `@Observable @MainActor`. Brightness is sent separately via
`0x2A` and is **never** folded into the RGB values; dimming RGB produces visible
banding at low settings. Seeds the UI from the device's real state on connect.

**`PresetPalette`** — the four saved colors, persisted to `UserDefaults` under
`"SP110E.presetColors"` as 6-digit sRGB hex strings. This mirrors the transport's
existing convention (dotted key, plist primitive rather than encoded `Data`); there
is deliberately no `Codable`/JSON anywhere in this codebase. Loading falls back
per-slot, so one corrupt entry doesn't discard the other three.
`LightViewModel.rgbComponents(from:)` and `color(fromRed:green:blue:)` are the
round-trip pair used for both device seeding and hex encoding — don't duplicate them.

**`AnimationSettings`** — the last-used effect number and speed, same persistence
idiom as `PresetPalette` (`"SP110E.animationEffect"`, `"SP110E.animationSpeed"`,
plist primitives, per-key fallback). These are restored in `LightViewModel.init` only
as a placeholder; the device's own state overwrites them the moment the `0x10` reply
lands, so they exist to avoid showing a wrong number during the connect gap, not as a
source of truth.

## Non-obvious behaviors

- The identifier is persisted only once a device reaches `.ready`, not on connect —
  otherwise one wrong pick poisons auto-connect on every future launch.
- `hasSeeded` resets inside `connect(to:)`. Without that, switching lights leaves
  the panel showing the *previous* light's color and brightness.
- `requestState()` is re-issued on a `.notificationsReady` event, because the
  first request on `.ready` can beat notify activation and lose the reply.
- With no saved device, first run requires a manual pick — it will not auto-connect
  to an arbitrary scanned device.
- With `AllowDuplicates: false`, RSSI refreshes on rediscovery, not continuously.
- Disconnects are routine at ~10m range. `isPersistentlyDisconnected` only goes true
  after a drop outlives 15s; don't surface transient drops as errors.
- Assigning `LightViewModel.color` is the *entire* path for changing color — its
  `didSet` sends the command and `MenuBarPanel`'s `onChange(of: color)` flushes it.
  A preset tap just assigns it; no extra plumbing.
- The `color` `didSet` compares *quantized* 8-bit components, so re-selecting a color
  that rounds to the current one sends nothing. That's correct, not a dropped write.
- Editing a preset writes to `PresetPalette`, never to `viewModel.color`, so it
  sends nothing to the device — editing is not applying.
- Effect and color are **not** mutually gated in the UI: selecting an effect sends
  `2C`, and touching the wheel afterwards sends `1E` and returns the light to static.
  Last write wins, which is what the hardware does anyway. Neither control is disabled
  by the other; don't "fix" this by adding a mode flag.
- The effect text field commits on Return/blur only, via a separate `effectText`
  `@State`. Binding it straight to the model would send `1` and `12` on the way to
  typing `120`.
- Stepping wraps: ◀ from 1 lands on 120. The list is cyclic.
- `state.preset` is clamped on seed — a light sitting in static mode reports `0`,
  which is outside the selectable 1–120 range.
- Seeding assigns `animationEffect` inside the `isSeeding` window, so it deliberately
  does *not* write back to `AnimationSettings`' persisted value.
