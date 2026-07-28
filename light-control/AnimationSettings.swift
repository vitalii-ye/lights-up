//
//  AnimationSettings.swift
//  light-control
//
//  Last-used built-in effect and its speed, persisted across launches.
//

import Foundation

/// The controller's own built-in effects, selected by number.
///
/// Unrelated to `PresetPalette` — those swatches are an app-side colour palette.
/// This is the device's `0x2C` effect selector, paired with the `0x03` speed.
///
/// Persisted so the panel shows something plausible before the device answers a
/// state request; the real values overwrite these as soon as the reply lands.
@MainActor
@Observable
final class AnimationSettings {

    static let minEffect = 1
    static let maxEffect = 120

    private(set) var effect: Int
    /// 0...1, mapped to 0...255 for the device.
    private(set) var speed: Double

    init() {
        effect = Self.loadEffect()
        speed = Self.loadSpeed()
    }

    /// Assign and persist immediately — matching `PresetPalette`, a change survives
    /// even if the app is killed rather than quit.
    func setEffect(_ value: Int) {
        effect = Self.clampEffect(value)
        UserDefaults.standard.set(effect, forKey: Self.effectKey)
    }

    func setSpeed(_ value: Double) {
        speed = min(1, max(0, value))
        UserDefaults.standard.set(speed, forKey: Self.speedKey)
    }

    static func clampEffect(_ value: Int) -> Int {
        min(maxEffect, max(minEffect, value))
    }

    // MARK: - Persistence

    // Dotted, device-family keys holding plist primitives — the convention already
    // used by BLETransport and PresetPalette.
    private static let effectKey = "SP110E.animationEffect"
    private static let speedKey = "SP110E.animationSpeed"

    /// Each key falls back independently, so one corrupt value doesn't discard the other.
    private static func loadEffect() -> Int {
        // `integer(forKey:)` returns 0 for both "absent" and "not a number", and 0 is
        // outside the valid range anyway — either way that lands on minEffect.
        let stored = UserDefaults.standard.integer(forKey: effectKey)
        return stored == 0 ? minEffect : clampEffect(stored)
    }

    private static func loadSpeed() -> Double {
        guard UserDefaults.standard.object(forKey: speedKey) != nil else { return 0.5 }
        return min(1, max(0, UserDefaults.standard.double(forKey: speedKey)))
    }
}
