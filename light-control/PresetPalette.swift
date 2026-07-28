//
//  PresetPalette.swift
//  light-control
//
//  Four user-assignable colours, persisted across launches.
//

import SwiftUI

/// The saved-colour swatches shown under the colour wheel.
///
/// Colours are stored as 6-digit sRGB hex strings rather than encoded `Color`s:
/// `Color` has no stable archive format, and the device consumes three bytes
/// anyway, so 8-bit hex is lossless at the only precision that matters.
@MainActor
@Observable
final class PresetPalette {

    static let slotCount = 4

    /// Warm white, red, green, blue.
    static let defaultHex = ["FFD6AA", "FF0000", "00FF00", "0000FF"]

    private(set) var colors: [Color]

    init() {
        colors = Self.loadHex().map(Self.color(fromHex:))
    }

    /// Assign a slot and persist immediately — an edit survives even if the app
    /// is killed rather than quit.
    func setColor(_ color: Color, at index: Int) {
        guard colors.indices.contains(index) else { return }
        colors[index] = color
        Self.saveHex(colors.map(Self.hex(from:)))
    }

    // MARK: - Persistence

    // Matches the existing convention in BLETransport: a dotted, device-family
    // key holding a plist primitive rather than encoded Data.
    private static let defaultsKey = "SP110E.presetColors"

    /// Falls back per-slot rather than wholesale, so one corrupt entry does not
    /// discard the other three.
    private static func loadHex() -> [String] {
        let stored = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        return (0..<slotCount).map { index in
            guard index < stored.count, isValidHex(stored[index]) else {
                return defaultHex[index]
            }
            return stored[index]
        }
    }

    private static func saveHex(_ hex: [String]) {
        UserDefaults.standard.set(hex, forKey: defaultsKey)
    }

    private static func isValidHex(_ value: String) -> Bool {
        value.count == 6 && UInt32(value, radix: 16) != nil
    }

    // MARK: - Hex conversion

    static func hex(from color: Color) -> String {
        let rgb = LightViewModel.rgbComponents(from: color)
        return String(format: "%02X%02X%02X", rgb.r, rgb.g, rgb.b)
    }

    static func color(fromHex hex: String) -> Color {
        guard let value = UInt32(hex, radix: 16), hex.count == 6 else {
            return .white
        }
        return LightViewModel.color(
            fromRed: UInt8((value >> 16) & 0xFF),
            green: UInt8((value >> 8) & 0xFF),
            blue: UInt8(value & 0xFF)
        )
    }
}
