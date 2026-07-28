//
//  MenuBarPanel.swift
//  light-control
//
//  The entire v1 UI: device picker, power, color wheel, brightness.
//

import SwiftUI

struct MenuBarPanel: View {
    @Bindable var viewModel: LightViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if viewModel.isPickerVisible {
                DevicePicker(viewModel: viewModel)
            } else {
                controls
            }

            Divider()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .font(.footnote)
        }
        .padding(14)
        .frame(width: 260)
        .task { viewModel.start() }
        .onChange(of: viewModel.connectionState) { _, _ in
            viewModel.syncFromDeviceIfNeeded()
            viewModel.stopScanIfConnected()
        }
        .onChange(of: viewModel.lastKnownState) { _, _ in
            viewModel.syncFromDeviceIfNeeded()
        }
        .onChange(of: viewModel.color) { _, _ in
            viewModel.commitInteraction()
        }
        .onChange(of: viewModel.animationEffect) { _, _ in
            viewModel.commitInteraction()
        }
    }

    // MARK: - Connected controls (v1, visually unchanged)

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {

            // 1. Power — always reachable, never conflated with brightness.
            Toggle(isOn: $viewModel.isOn) {
                Text("Light")
                    .font(.headline)
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Divider()

            // 2. Color — native macOS color wheel.
            ColorPicker("Color", selection: $viewModel.color, supportsOpacity: false)
                .disabled(!viewModel.isOn)

            // 3. Saved colours.
            presetRow
                .disabled(!viewModel.isOn)

            // 4. Brightness.
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Brightness")
                    Spacer()
                    Text("\(Int((viewModel.brightness * 100).rounded()))%")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.subheadline)

                Slider(
                    value: $viewModel.brightness,
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing { viewModel.commitInteraction() }
                    }
                )
            }
            .disabled(!viewModel.isOn)

            // 5. Built-in effects — collapsed by default, the panel stays a colour picker
            //    unless the user goes looking.
            advancedSection
                .disabled(!viewModel.isOn)

            // 6. Unobtrusive way back to the picker.
            Button("Change device…") {
                viewModel.showPicker()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .font(.footnote)
        }
    }

    // MARK: - Built-in effects

    /// Purely view-local: nothing persists whether the section was left open.
    @State private var isAdvancedExpanded = false
    /// The field's in-progress text. Kept separate from the model so a half-typed
    /// "1" on the way to "120" never reaches the device.
    @State private var effectText = ""
    @FocusState private var isEffectFieldFocused: Bool

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isAdvancedExpanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isAdvancedExpanded ? "chevron.down" : "chevron.right")
                    Text("Advanced")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .font(.footnote)

            if isAdvancedExpanded {
                effectRow

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Speed")
                        Spacer()
                        Text("\(Int((viewModel.animationSpeed * 100).rounded()))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.subheadline)

                    Slider(
                        value: $viewModel.animationSpeed,
                        in: 0...1,
                        onEditingChanged: { editing in
                            if !editing { viewModel.commitInteraction() }
                        }
                    )
                }
            }
        }
    }

    private var effectRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Effect")
                Spacer()
                Text("\(AnimationSettings.minEffect)–\(AnimationSettings.maxEffect)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.subheadline)

            HStack(spacing: 8) {
                Button {
                    viewModel.stepEffect(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .help("Previous effect")

                TextField("", text: $effectText)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
                    .frame(width: 56)
                    // Return commits. Clicking away commits too — don't rely on
                    // onSubmit for that, it isn't guaranteed to fire on focus loss.
                    .focused($isEffectFieldFocused)
                    .onSubmit { commitEffectText() }
                    .onChange(of: isEffectFieldFocused) { _, focused in
                        if !focused { commitEffectText() }
                    }

                Button {
                    viewModel.stepEffect(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .help("Next effect")

                Spacer()
            }
        }
        // Steps and device seeding both move the model; the field follows.
        .onChange(of: viewModel.animationEffect) { _, newValue in
            effectText = String(newValue)
        }
        .onAppear { effectText = String(viewModel.animationEffect) }
    }

    /// Anything unparseable or out of range reverts to the current effect rather than
    /// silently sending a clamped number the user didn't ask for.
    private func commitEffectText() {
        guard let typed = Int(effectText.trimmingCharacters(in: .whitespaces)),
              (AnimationSettings.minEffect...AnimationSettings.maxEffect).contains(typed) else {
            effectText = String(viewModel.animationEffect)
            return
        }
        viewModel.animationEffect = typed
    }

    // MARK: - Presets

    private var presetRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Presets")
                Spacer()
                Button(viewModel.isEditingPresets ? "Done" : "Edit") {
                    viewModel.isEditingPresets.toggle()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .font(.footnote)
            }
            .font(.subheadline)

            HStack(spacing: 8) {
                ForEach(0..<PresetPalette.slotCount, id: \.self) { index in
                    if viewModel.isEditingPresets {
                        // The bare well IS the swatch, and clicking it opens the
                        // native wheel for this slot only — no custom wheel needed.
                        ColorPicker(
                            "",
                            selection: presetBinding(at: index),
                            supportsOpacity: false
                        )
                        .labelsHidden()
                    } else {
                        Button {
                            viewModel.applyPreset(at: index)
                        } label: {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(viewModel.presets.colors[index])
                                .frame(height: 26)
                                .overlay(
                                    // Keeps near-white swatches visible against the panel.
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(.secondary.opacity(0.35), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Apply this colour")
                    }
                }
            }
        }
    }

    /// Writes straight to the palette — editing a swatch never touches
    /// `viewModel.color`, so it sends nothing to the device.
    private func presetBinding(at index: Int) -> Binding<Color> {
        Binding(
            get: { viewModel.presets.colors[index] },
            set: { viewModel.presets.setColor($0, at: index) }
        )
    }
}

// MARK: - Device picker

private struct DevicePicker: View {
    @Bindable var viewModel: LightViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {

            HStack(spacing: 6) {
                Text("Choose a light")
                    .font(.headline)
                Spacer()
                if viewModel.isScanning {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                } else {
                    Button {
                        viewModel.rescan()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Scan again")
                }
                // Only offer an escape back to the controls if they'd actually work.
                if viewModel.isReady {
                    Button("Done") { viewModel.dismissPicker() }
                        .buttonStyle(.plain)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if viewModel.visibleDevices.isEmpty {
                emptyState
            } else {
                VStack(spacing: 2) {
                    ForEach(viewModel.visibleDevices) { device in
                        DeviceRow(
                            device: device,
                            isSaved: device.id == viewModel.savedDeviceID,
                            action: { viewModel.connect(to: device.id) }
                        )
                    }
                }

                if !viewModel.showsAllDevices && viewModel.hiddenDeviceCount > 0 {
                    Button("Show \(viewModel.hiddenDeviceCount) other device\(viewModel.hiddenDeviceCount == 1 ? "" : "s")…") {
                        viewModel.showsAllDevices = true
                    }
                    .buttonStyle(.plain)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            if let status = viewModel.statusMessage {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if viewModel.savedDeviceID != nil {
                Button("Forget saved light") { viewModel.forgetSavedDevice() }
                    .buttonStyle(.plain)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The honest empty state. An empty list nearly always means one of these three
    /// things — saying so is the difference between "the app is broken" and "oh, right".
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(viewModel.isScanning ? "Scanning…" : "No lights found")
                .font(.subheadline)
            Text("The SP110E must be powered on and within about 10 m. Only one app can hold it at a time — if the LED Hue app or another Mac is connected, disconnect there first.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Row

private struct DeviceRow: View {
    let device: SP110EDevice.DiscoveredDevice
    let isSaved: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SignalIndicator(rssi: device.rssi)

                Text(device.name)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if isSaved {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                        .help("Connects automatically")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// Three bars derived from RSSI.
private struct SignalIndicator: View {
    let rssi: Int

    private var bars: Int {
        switch rssi {
        case (-60)...:      return 3
        case (-75)..<(-60): return 2
        default:            return 1
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...3, id: \.self) { level in
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(level <= bars ? Color.secondary : Color.secondary.opacity(0.25))
                    .frame(width: 2.5, height: CGFloat(level) * 3 + 2)
            }
        }
        .frame(width: 12, height: 11, alignment: .bottom)
        .help("Signal \(rssi) dBm")
    }
}
