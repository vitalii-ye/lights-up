import Foundation
import Observation

/// High-level driver for an SP110E LED controller.
///
/// Owns command construction, write coalescing/throttling, and state parsing. CoreBluetooth
/// types never appear on this surface — the `BLETransport` underneath is the only thing that
/// knows about them.
@MainActor
@Observable
final class SP110EDevice {

    // MARK: - Types

    typealias ConnectionState = LightControlConnectionState
    /// So both `DiscoveredDevice` and `SP110EDevice.DiscoveredDevice` resolve.
    typealias DiscoveredDevice = LightControlDiscoveredDevice

    /// A single 4-byte controller command: three data bytes followed by the command byte.
    enum Command: Equatable, Sendable {
        case on
        case off
        case color(UInt8, UInt8, UInt8)
        case brightness(UInt8)

        // Defined per the protocol but unused by the v1 UI.
        case mode(UInt8)
        case speed(UInt8)
        case icModel(UInt8)
        case rgbOrder(UInt8)
        case pixelCount(UInt16)
        case requestState

        var bytes: Data {
            switch self {
            case .on:
                return Data([0x00, 0x00, 0x00, 0xAA])
            case .off:
                return Data([0x00, 0x00, 0x00, 0xAB])
            case let .color(r, g, b):
                return Data([r, g, b, 0x1E])
            case let .brightness(value):
                return Data([value, 0x00, 0x00, 0x2A])
            case let .mode(value):
                return Data([value, 0x00, 0x00, 0x2C])
            case let .speed(value):
                return Data([value, 0x00, 0x00, 0x03])
            case let .icModel(value):
                return Data([value, 0x00, 0x00, 0x1C])
            case let .rgbOrder(value):
                return Data([value, 0x00, 0x00, 0x3C])
            case let .pixelCount(count):
                return Data([UInt8(count >> 8), UInt8(count & 0xFF), 0x00, 0x2D])
            case .requestState:
                return Data([0x00, 0x00, 0x00, 0x10])
            }
        }

        /// Coalescing bucket. At most one pending command per kind — latest wins.
        fileprivate var kind: Kind {
            switch self {
            case .on, .off:       return .power
            case .color:          return .color
            case .brightness:     return .brightness
            case .mode:           return .mode
            case .speed:          return .speed
            case .icModel:        return .icModel
            case .rgbOrder:       return .rgbOrder
            case .pixelCount:     return .pixelCount
            case .requestState:   return .requestState
            }
        }

        /// Lower value flushes first when several kinds are pending.
        fileprivate enum Kind: Int, CaseIterable, Comparable {
            case power, color, brightness, mode, speed, icModel, rgbOrder, pixelCount, requestState

            static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
        }
    }

    /// Decoded form of the 12-byte reply to `00 00 00 10`.
    struct DeviceState: Equatable, Sendable {
        var isOn: Bool
        var brightness: UInt8
        var red: UInt8
        var green: UInt8
        var blue: UInt8

        // Remaining fields from the reply, kept for completeness / future UI.
        var preset: UInt8 = 0
        var speed: UInt8 = 0
        var icModel: UInt8 = 0
        var channelOrder: UInt8 = 0
        var pixelCount: UInt16 = 0
        var whiteBrightness: UInt8 = 0

        /// Reply layout: enable, preset, speed, brightness, IC model, channel order,
        /// pixel count MSB, pixel count LSB, R, G, B, white brightness.
        init?(reply: Data) {
            let b = [UInt8](reply)
            guard b.count >= 12 else { return nil }
            isOn = b[0] != 0x00
            preset = b[1]
            speed = b[2]
            brightness = b[3]
            icModel = b[4]
            channelOrder = b[5]
            pixelCount = (UInt16(b[6]) << 8) | UInt16(b[7])
            red = b[8]
            green = b[9]
            blue = b[10]
            whiteBrightness = b[11]
        }
    }

    // MARK: - Observable state

    private(set) var connectionState: ConnectionState = .disconnected

    /// True only once a disconnect has persisted past ~15s. Brief drops are normal for this
    /// controller and should not be surfaced as trouble.
    private(set) var isPersistentlyDisconnected = false

    /// Latest parsed reply to `requestState()`.
    private(set) var lastKnownState: DeviceState?

    /// Devices seen by the most recent scan, deduped by id and sorted likely-SP110E first,
    /// then by RSSI descending.
    private(set) var discoveredDevices: [DiscoveredDevice] = []

    /// True while a scan is running.
    private(set) var isScanning = false

    /// The persisted auto-connect target, so the UI can mark it in the list.
    private(set) var savedDeviceID: UUID?

    // MARK: - Private

    /// Minimum spacing between writes. The controller drops the link if flooded.
    private static let flushInterval: Duration = .milliseconds(40)

    private let transport: BLETransport
    private var pending: [Command.Kind: Command] = [:]
    private var flushTask: Task<Void, Never>?
    private var lastFlush: ContinuousClock.Instant?
    private var started = false
    private var eventTask: Task<Void, Never>?

    // MARK: - Init

    convenience init() {
        self.init(transport: BLETransport())
    }

    init(transport: BLETransport) {
        self.transport = transport
        self.savedDeviceID = transport.savedDeviceID
        // One explicit hop from the CoreBluetooth queue onto the main actor: the transport only
        // ever hands over Sendable values, and every mutation below happens here.
        eventTask = Task { [weak self] in
            for await event in transport.events {
                guard let self else { return }
                self.handle(event: event)
            }
        }
    }

    /// `isolated` so it can touch the main-actor-isolated `eventTask` (a plain deinit is
    /// nonisolated under SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor).
    isolated deinit {
        eventTask?.cancel()
    }

    // MARK: - Public API

    /// Begins connecting and keeps the link alive with auto-reconnect. If no device has been
    /// saved yet this starts a scan instead and waits for the user to pick one.
    func start() {
        guard !started else { return }
        started = true
        transport.connect()
    }

    /// Starts scanning for nearby devices. Results land in `discoveredDevices`.
    func startScan() {
        transport.startScan()
    }

    /// Stops scanning. The existing `discoveredDevices` list is retained.
    func stopScan() {
        transport.stopScan()
    }

    /// Connects to a specific discovered device and, once it actually reaches `.ready`, makes it
    /// the persisted auto-connect target.
    func connect(to id: UUID) {
        transport.connect(to: id)
    }

    /// Clears the persisted auto-connect target so the user can re-pick.
    func forgetSavedDevice() {
        transport.forgetSavedDevice()
    }

    /// Stops auto-reconnect and drops the link.
    func stop() {
        started = false
        flushTask?.cancel()
        flushTask = nil
        pending.removeAll()
        transport.disconnect()
    }



    /// Enqueues a command. Coalesced per kind (latest wins, intermediates are dropped) and
    /// flushed no more often than every 40 ms.
    func send(_ command: Command) {
        pending[command.kind] = command
        scheduleFlush()
    }

    /// Forces the pending values out as soon as the link will take them, bypassing the 40 ms
    /// floor. Call this when a slider or picker interaction ends so the final value is guaranteed
    /// to land.
    ///
    /// If a write is still in flight (response-based mode), the value stays in `pending` — latest
    /// wins — and goes out on the next `.readyToSend`. It is delayed, never dropped.
    func flushPending() {
        flushTask?.cancel()
        flushTask = nil
        if flushOne(), !pending.isEmpty {
            scheduleFlush()
        }
    }

    /// Asks the controller for its 12-byte state block.
    func requestState() {
        send(.requestState)
    }

    // MARK: - Throttled writer

    private func scheduleFlush() {
        guard flushTask == nil, !pending.isEmpty else { return }

        let now = ContinuousClock.now
        let delay: Duration
        if let lastFlush {
            let elapsed = now - lastFlush
            delay = elapsed >= Self.flushInterval ? .zero : Self.flushInterval - elapsed
        } else {
            delay = .zero
        }

        flushTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            // Only self-reschedule if a write actually went out. If the gate was closed we wait
            // for `.readyToSend` instead of spinning on the 40 ms timer.
            if self.flushOne(), !self.pending.isEmpty {
                self.scheduleFlush()
            }
        }
    }

    /// Writes at most one command per tick, highest-priority kind first. Writing one at a time
    /// keeps each payload distinct at the transport, which only holds a single deferred write.
    ///
    /// Returns true if a command was handed to the transport.
    @discardableResult
    private func flushOne() -> Bool {
        guard connectionState == .ready else { return false }
        guard transport.canSend else {
            // Link is busy — a `.readyToSend` event re-arms us. Nothing is dropped: the pending
            // value stays put and the newest value for that kind wins when we do flush.
            return false
        }
        guard let kind = pending.keys.min(), let command = pending.removeValue(forKey: kind) else {
            return false
        }

        lastFlush = .now
        transport.send(command.bytes)
        return true
    }

    // MARK: - Transport events (already on the main actor)

    private func handle(event: BLETransport.Event) {
        switch event {
        case let .state(state):
            connectionState = state
            if state == .ready {
                isPersistentlyDisconnected = false
                requestState()
            }

        case let .inboundData(data):
            if let parsed = DeviceState(reply: data) {
                lastKnownState = parsed
            }

        case let .persistentDisconnect(value):
            isPersistentlyDisconnected = value

        case .readyToSend:
            scheduleFlush()

        case .notificationsReady:
            // Re-ask now that replies can definitely reach us.
            requestState()

        case let .devices(list):
            discoveredDevices = list

        case let .scanning(value):
            isScanning = value

        case let .savedDeviceID(id):
            savedDeviceID = id
        }
    }
}
