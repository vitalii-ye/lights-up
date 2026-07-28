//
//  LightViewModel.swift
//  light-control
//
//  Translates UI values into SP110E commands.
//

import SwiftUI
import AppKit
import Observation

@MainActor
@Observable
final class LightViewModel {

    // MARK: - UI state

    var isOn: Bool = false {
        didSet {
            guard !isSeeding, isOn != oldValue else { return }
            device.send(isOn ? .on : .off)
            device.flushPending()
        }
    }

    /// 0...1, mapped to 0...255 for the device.
    var brightness: Double = 1.0 {
        didSet {
            guard !isSeeding, brightness != oldValue else { return }
            device.send(.brightness(Self.byte(from: brightness)))
        }
    }

    var color: Color = .white {
        didSet {
            guard !isSeeding else { return }
            let rgb = Self.rgbComponents(from: color)
            guard rgb != Self.rgbComponents(from: oldValue) else { return }
            device.send(.color(rgb.r, rgb.g, rgb.b))
        }
    }

    // MARK: - Built-in effects

    let animation = AnimationSettings()

    /// Which of the controller's 120 built-in effects is running.
    ///
    /// Sending this puts the light into animation mode; assigning `color` afterwards
    /// sends `1E` and puts it back to static. Last write wins — that's the hardware's
    /// own behaviour, so neither control is gated on the other.
    var animationEffect: Int = AnimationSettings.minEffect {
        didSet {
            guard !isSeeding, animationEffect != oldValue else { return }
            animation.setEffect(animationEffect)
            device.send(.mode(UInt8(animationEffect)))
        }
    }

    /// 0...1, mapped to 0...255 for the device.
    var animationSpeed: Double = 0.5 {
        didSet {
            guard !isSeeding, animationSpeed != oldValue else { return }
            animation.setSpeed(animationSpeed)
            device.send(.speed(Self.byte(from: animationSpeed)))
        }
    }

    /// Wraps at both ends — the effect list is cyclic, so stepping past 120 lands on 1.
    func stepEffect(by delta: Int) {
        let span = AnimationSettings.maxEffect - AnimationSettings.minEffect + 1
        let zeroBased = animationEffect - AnimationSettings.minEffect + delta
        animationEffect = ((zeroBased % span) + span) % span + AnimationSettings.minEffect
    }

    // MARK: - Presets

    let presets = PresetPalette()

    /// While true, tapping a swatch reassigns it instead of applying it.
    var isEditingPresets = false

    /// Applying a preset changes colour only — brightness stays where the user left it.
    func applyPreset(at index: Int) {
        guard presets.colors.indices.contains(index) else { return }
        // Assigning `color` is the whole propagation path: its didSet sends the
        // command, and the view's onChange(of: color) flushes it.
        color = presets.colors[index]
    }

    // MARK: - Derived connection state

    var connectionState: SP110EDevice.ConnectionState {
        device.connectionState
    }

    var isReady: Bool {
        device.connectionState == .ready
    }

    /// Only alarm the user once a disconnect has actually outlasted the grace period.
    var isPersistentlyDisconnected: Bool {
        device.isPersistentlyDisconnected
    }

    /// Single-line status text. `nil` when everything is fine (state == .ready).
    var statusMessage: String? {
        switch device.connectionState {
        case .ready:
            return nil
        case .scanning:
            return "Searching for light…"
        case .connecting:
            return "Connecting…"
        case .disconnected:
            return device.isPersistentlyDisconnected ? "Disconnected" : "Reconnecting…"
        case .failed(let reason):
            return "Connection failed: \(reason)"
        }
    }

    /// The device's last parsed state reply. `DeviceState` is `Equatable`, so the view
    /// can `onChange` on this directly and seed as soon as a reply lands.
    var lastKnownState: SP110EDevice.DeviceState? {
        device.lastKnownState
    }

    // MARK: - Discovery

    var discoveredDevices: [SP110EDevice.DiscoveredDevice] {
        device.discoveredDevices
    }

    var isScanning: Bool {
        device.isScanning
    }

    var savedDeviceID: UUID? {
        device.savedDeviceID
    }

    /// Set when the user explicitly asks to change device while already connected.
    var isPickerRequested: Bool = false

    /// An unfiltered scan surfaces every nearby BLE peripheral, so default to the
    /// likely SP110E units and let the user reveal the rest.
    var showsAllDevices: Bool = false

    /// The picker replaces the controls whenever there's no working connection,
    /// or when the user asked for it.
    var isPickerVisible: Bool {
        !isReady || isPickerRequested
    }

    var visibleDevices: [SP110EDevice.DiscoveredDevice] {
        showsAllDevices ? discoveredDevices : discoveredDevices.filter(\.isLikelySP110E)
    }

    /// How many rows the "Show all" escape hatch would add.
    var hiddenDeviceCount: Int {
        discoveredDevices.count - discoveredDevices.filter(\.isLikelySP110E).count
    }

    func showPicker() {
        // Don't leave edit mode armed behind the picker.
        isEditingPresets = false
        isPickerRequested = true
        device.startScan()
    }

    func dismissPicker() {
        isPickerRequested = false
        if isReady { device.stopScan() }
    }

    func rescan() {
        device.startScan()
    }

    func connect(to id: UUID) {
        // A different physical light has its own colour/brightness — allow re-seeding.
        hasSeeded = false
        device.connect(to: id)
    }

    func forgetSavedDevice() {
        device.forgetSavedDevice()
    }

    /// Scanning drains power and adds RF noise — stop once we have a working link.
    /// Also collapses the picker back to the controls after a successful connect.
    func stopScanIfConnected() {
        guard isReady else { return }
        device.stopScan()
        isPickerRequested = false
    }

    // MARK: - Internals

    private let device: SP110EDevice
    /// Guards the didSet observers while we seed the UI from the device.
    private var isSeeding = false
    private var hasSeeded = false

    init(device: SP110EDevice) {
        self.device = device
        // Restore the last-used effect without firing the didSets — there is no
        // connection yet, and these are only a placeholder until the device answers.
        animationEffect = animation.effect
        animationSpeed = animation.speed
    }

    func start() {
        device.start()
    }

    /// Guarantees the final value of a drag/pick lands on the device.
    func commitInteraction() {
        device.flushPending()
    }

    /// Seed the UI from the device's ACTUAL current state once it becomes ready.
    /// Call this from a view-level `onChange` observing `lastKnownState` / `connectionState`.
    func syncFromDeviceIfNeeded() {
        guard device.connectionState == .ready,
              let state = device.lastKnownState,
              !hasSeeded else { return }

        hasSeeded = true
        isSeeding = true
        isOn = state.isOn
        brightness = Double(state.brightness) / 255.0
        color = Self.color(fromRed: state.red, green: state.green, blue: state.blue)
        // A device sitting in static mode reports preset 0, which is outside the
        // selectable range — clamp rather than showing a number the user can't pick.
        animationEffect = AnimationSettings.clampEffect(Int(state.preset))
        animationSpeed = Double(state.speed) / 255.0
        isSeeding = false
    }

    // MARK: - Conversion helpers

    /// 0...1 → 0...255, rounded and clamped.
    static func byte(from unit: Double) -> UInt8 {
        let scaled = (unit * 255.0).rounded()
        return UInt8(min(255, max(0, scaled)))
    }

    /// sRGB components, each 0...255. Brightness is NEVER folded in here —
    /// dimming RGB produces visible banding at low settings.
    static func rgbComponents(from color: Color) -> (r: UInt8, g: UInt8, b: UInt8) {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else {
            return (255, 255, 255)
        }
        return (
            byte(from: Double(srgb.redComponent)),
            byte(from: Double(srgb.greenComponent)),
            byte(from: Double(srgb.blueComponent))
        )
    }

    /// The inverse of `rgbComponents(from:)` — the two form the round trip used
    /// both for seeding from the device and for decoding stored presets.
    static func color(fromRed red: UInt8, green: UInt8, blue: UInt8) -> Color {
        Color(
            .sRGB,
            red: Double(red) / 255.0,
            green: Double(green) / 255.0,
            blue: Double(blue) / 255.0,
            opacity: 1.0
        )
    }
}
