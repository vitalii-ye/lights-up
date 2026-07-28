# Lights Up

A macOS menu bar app for the **SP110E** Bluetooth LE addressable-LED controller — the
cheap little dongle sold with WS2812/SK6812 strips and usually driven by the "LED Hue"
phone app.

Click the menu bar icon, get a color wheel, a brightness slider, four saved colors, and
the controller's built-in effects. No phone, no account, no cloud.

Swift / SwiftUI / CoreBluetooth. No third-party dependencies.

<!-- Add a screenshot at docs/screenshot.png and uncomment:
![The Lights Up panel](docs/screenshot.png)
-->

## Requirements

- **macOS 26.5 or later.** This is higher than it needs to be — it's the deployment
  target the project was created with, and lowering it is tracked as planned work.
- An SP110E controller and a strip it drives.
- Bluetooth. The app is sandboxed and asks for the Bluetooth permission on first launch.

## Features

- Power toggle
- RGB color via the native macOS color wheel
- Brightness, sent as its own command (`0x2A`) rather than by scaling RGB — scaling RGB
  bands badly at low settings
- Four saved-color swatches, editable in place and persisted across launches
- An "Advanced" section with the controller's 120 built-in effects and their speed
- Device picker with signal strength, plus auto-reconnect to the last light you used

Deliberately **not** included: pixel count, IC model, RGB channel order, and device
renaming. The command layer supports them; the UI doesn't surface them.

## Build

`xcode-select` on the author's machine points at CommandLineTools, so `xcodebuild` needs
an explicit developer directory:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project light-control.xcodeproj -scheme light-control \
  -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

Or just open `light-control.xcodeproj` in Xcode and run. Signing uses the automatic
style with **no team set** — pick your own under Signing & Capabilities, or run with
"Sign to Run Locally".

## Protocol

Service `FFE0`, write characteristic `FFE1` (some units also expose `FFE2` — ignore it).
Every command is exactly 4 bytes: three data bytes, then the command byte. Unused data
bytes are `0x00`.

| Action | Bytes |
|---|---|
| LED on | `00 00 00 AA` |
| LED off | `00 00 00 AB` |
| Static color | `RR GG BB 1E` |
| Brightness (0–255) | `VV 00 00 2A` |
| Effect / mode (1–120) | `VV 00 00 2C` |
| Effect speed (0–255) | `VV 00 00 03` |
| IC model | `VV 00 00 1C` |
| RGB channel order | `VV 00 00 3C` |
| Pixel count | `HH LL 00 2D` |
| Get state | `00 00 00 10` |

`0x10` replies with 12 bytes: enable flag, preset, speed, brightness, IC model, channel
order, pixel count MSB, pixel count LSB, R, G, B, white brightness.

This table is reverse-engineered and only partly confirmed against hardware. In
particular, the effect number is sent to `0x2C` unmapped (UI effect *n* → byte *n*), and
whether speed `0` means "stopped" or merely "slowest" is unverified.

## Things that cost me a day each

If you're writing your own SP110E client, these three will save you the most time — all
of them contradict what's written in the reverse-engineering notes floating around:

**FFE1 does not support write-without-response.** Its `properties` value is `0x18` =
Notify | Write-*with*-response. The write-without-response bit (`0x04`) is absent.
CoreBluetooth silently discards response-less writes with only a Console warning, so the
symptom is "connects perfectly, lights never respond". Select the write type from
`characteristic.properties` instead of hardcoding it.

Knock-on effect: in with-response mode `peripheralIsReady(toSendWriteWithoutResponse:)`
never fires, so the only usable backpressure signal is `didWriteValueFor`. One write in
flight at a time, gated on the ack, with a timeout so a lost ack can't wedge the writer.

**SP110E units do not advertise service FFE0.** It's only discoverable after connecting,
so `scanForPeripherals(withServices: [FFE0])` finds nothing, ever. Scan unfiltered and
identify candidates by advertised name.

**Only one BLE central can hold the controller at a time.** While this app is connected
the vendor's app can't connect, and vice versa. An empty device list is much more often
contention than a bug.

One more, less dramatic: the controller will drop the link if you flood it. A dragged
slider emits dozens of events per second, so writes need throttling — this app keeps at
most one pending value per command kind, latest wins, with a 40 ms floor.

## Architecture

Three layers, and CoreBluetooth types never reach the views:

- **`BLETransport`** — owns `CBCentralManager` on its own serial queue. Delegate
  callbacks reach the main actor through a single `AsyncStream<Event>` hop. Persists the
  peripheral identifier and retries it before ever scanning; auto-reconnect backoff is
  0.5/1/2/4/8s and applies only to the saved device.
- **`SP110EDevice`** — command construction, write coalescing and pacing, state parsing.
- **`LightViewModel`** — `@Observable`, seeds the UI from the device's real state on
  connect.

`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` is set project-wide, so everything is
implicitly main-actor isolated unless marked `nonisolated`. `CLAUDE.md` in this repo has
the longer version of all of this.

## License

MIT — see [LICENSE](LICENSE).

Not affiliated with the makers of the SP110E or the LED Hue app.
