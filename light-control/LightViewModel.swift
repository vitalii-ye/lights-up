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
        color = Color(
            .sRGB,
            red: Double(state.red) / 255.0,
            green: Double(state.green) / 255.0,
            blue: Double(state.blue) / 255.0,
            opacity: 1.0
        )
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
}
