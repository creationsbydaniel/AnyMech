import Foundation
import CoreBluetooth

// MARK: - OBD state models

/// One adapter found while scanning.
struct DiscoveredAdapter: Identifiable {
    let peripheral: CBPeripheral
    let name: String
    let rssi: Int
    var id: UUID { peripheral.identifier }
}

/// The live readings, decoded from Mode 01 + ATRV. A nil field
/// means "not read yet" (or the vehicle didn't answer for it) —
/// the UI shows a dash, never a made-up number.
struct OBDLiveData: Equatable {
    var rpm: Int?
    var coolantTempC: Int?
    var speedKmh: Int?
    var voltage: Double?

    var isEmpty: Bool {
        rpm == nil && coolantTempC == nil && speedKmh == nil && voltage == nil
    }

    var snapshot: OBDLiveSnapshot {
        OBDLiveSnapshot(rpm: rpm, coolantC: coolantTempC,
                        speedKmh: speedKmh, voltage: voltage)
    }
}

/// Inspection readiness, decoded from Mode 01 PID 01: the
/// check-engine light's own state, the computer's stored-code
/// count, and which self-check monitors have finished since
/// the codes were last cleared. Only SUPPORTED monitors are
/// listed — an unsupported one is the car's business, not a
/// failure. In the PID's bits, a completion bit of 1 means
/// NOT ready; 0 means the monitor ran and finished.
struct OBDReadiness: Equatable {
    struct Monitor: Equatable {
        let name: String
        let complete: Bool
    }

    var milOn: Bool
    var storedCodeCount: Int
    var monitors: [Monitor]

    var notReadyNames: [String] {
        monitors.filter { !$0.complete }.map(\.name)
    }

    /// Plain lines for the brain payload — readiness is half
    /// of what an emissions code actually asks about.
    var summaryLines: [String] {
        var lines = [
            "Check-engine light: \(milOn ? "ON" : "off")",
            "Stored codes (the computer's count): \(storedCodeCount)",
        ]
        if monitors.isEmpty {
            lines.append("Readiness monitors: none reported")
        } else if notReadyNames.isEmpty {
            lines.append("Readiness monitors: all supported monitors ready")
        } else {
            lines.append("Monitors not ready yet: "
                         + notReadyNames.joined(separator: ", "))
        }
        return lines
    }
}

/// One decoded reading from the full-vehicle sweep or the
/// freeze frame: which PID, what it's called, what it said.
struct OBDReading: Equatable, Identifiable {
    let pid: String
    let name: String
    let valueText: String
    var id: String { pid + "|" + name }
}

/// The whole vehicle, read in one pass (Daniel, 2026-11-22:
/// "It needs to be able to read the entire Vehicle or Machine
/// that takes an OBD"). Everything the port offers: identity
/// (Mode 09 — VIN, calibration IDs, ECU names), every kind of
/// code (stored 03, pending 07, permanent 0A), the freeze
/// frame (Mode 02), every supported live reading (Mode 01
/// sweep), the on-board test results (Mode 06), and readiness.
/// A field left empty means the vehicle didn't answer for it —
/// the report says so, never a made-up value.
struct OBDFullRead: Equatable {
    var vin: String?
    var vinNote: String?
    var decodedYear: String?
    var decodedMake: String?
    var calibrationIds: [String] = []
    var cvnValues: [String] = []
    var iptLines: [String] = []
    var ecuNames: [String] = []
    var storedCodes: [String] = []
    var pendingCodes: [String] = []
    var permanentCodes: [String] = []
    var freezeFrameDTC: String?
    var freezeFrame: [OBDReading] = []
    var sweep: [OBDReading] = []
    /// Supported PIDs the sweep could not read this pass
    /// (Field Find 23) — named in the report as unread
    /// instead of silently absent.
    var unreadPIDs: [String] = []
    var mode06Lines: [String] = []
    var readiness: OBDReadiness?
    var voltage: Double?
    var readAt: Date = Date()

    /// The whole read as plain lines — this is what rides to
    /// the brain, so the explanation works off the vehicle's
    /// own full testimony, not a headline or two.
    var reportLines: [String] {
        var lines: [String] = []
        if let vin {
            var identity = "VIN: \(vin)"
            let named = [decodedYear, decodedMake]
                .compactMap { $0 }.joined(separator: " ")
            if !named.isEmpty {
                identity += " (decodes to: \(named))"
            }
            lines.append(identity)
        }
        if let vinNote {
            lines.append("VIN: not read — " + vinNote)
        }
        if !calibrationIds.isEmpty {
            lines.append("Calibration IDs: "
                         + calibrationIds.joined(separator: ", "))
        }
        if !cvnValues.isEmpty {
            lines.append("Calibration verification numbers (CVN): "
                         + cvnValues.joined(separator: ", "))
        }
        if !iptLines.isEmpty {
            lines.append("In-use performance tracking (Mode 09):")
            for line in iptLines {
                lines.append("  " + line)
            }
        }
        if !ecuNames.isEmpty {
            lines.append("ECUs: " + ecuNames.joined(separator: ", "))
        }
        lines.append("Stored codes: " + (storedCodes.isEmpty
                       ? "none" : storedCodes.joined(separator: ", ")))
        lines.append("Pending codes: " + (pendingCodes.isEmpty
                       ? "none" : pendingCodes.joined(separator: ", ")))
        lines.append("Permanent codes: " + (permanentCodes.isEmpty
                       ? "none" : permanentCodes.joined(separator: ", ")))
        if let freezeFrameDTC {
            lines.append("Freeze frame (captured when \(freezeFrameDTC) set):")
            for reading in freezeFrame {
                lines.append("  \(reading.name): \(reading.valueText)")
            }
        }
        if !sweep.isEmpty {
            lines.append("Live readings sweep (Mode 01):")
            for reading in sweep {
                lines.append("  \(reading.name): \(reading.valueText)")
            }
        }
        if !unreadPIDs.isEmpty {
            lines.append("Supported but NOT read this pass "
                         + "(the adapter missed them — treat as "
                         + "missing data, never as zero): "
                         + unreadPIDs.joined(separator: ", "))
        }
        if !mode06Lines.isEmpty {
            lines.append("On-board test results (Mode 06):")
            for line in mode06Lines {
                lines.append("  " + line)
            }
        }
        if let readiness {
            lines.append("Readiness: "
                         + readiness.summaryLines.joined(separator: "; "))
        }
        if let voltage {
            lines.append(String(format: "Battery voltage (adapter): %.1f V",
                                voltage))
        }
        return lines
    }
}

/// Where the Bluetooth/adapter conversation stands. Every case
/// maps to plain language in the OBD view — no raw CoreBluetooth
/// states ever reach the user.
enum OBDConnectionState: Equatable {
    case starting          // central not ready yet
    case bluetoothOff
    case unauthorized
    case idle              // ready to scan
    case scanning
    case connecting(String)
    case initializing(String)
    case ready
    case failed(String)

    var isReady: Bool { self == .ready }
}

// MARK: - Async mutex (serializes ELM commands)

/// The ELM327 answers one command at a time — send the next
/// only after the ">" prompt for the last. This tiny mutex
/// keeps the init sequence, the live poller, and a code read
/// from ever talking over each other.
private final class AsyncMutex: @unchecked Sendable {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let queue = DispatchQueue(label: "elm327.mutex")

    func acquire() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.locked {
                    self.waiters.append(continuation)
                } else {
                    self.locked = true
                    continuation.resume()
                }
            }
        }
    }

    func release() {
        queue.async {
            if self.waiters.isEmpty {
                self.locked = false
            } else {
                self.waiters.removeFirst().resume()
            }
        }
    }
}

// MARK: - The ELM327 BLE client

/// A CoreBluetooth client for open ELM327 BLE adapters — the
/// class of the recommended Veepeak OBDCheck BLE+ and the
/// Vgate iCar Pro: commodity plugs that speak the standard
/// ELM327 AT/OBD command set over a BLE UART service.
///
/// Supported UART profiles (first match wins after connect):
///  • FFE0/FFE1        — HM-10-style single-characteristic UART
///                       (many ELM327 BLE plugs, incl. Veepeak)
///  • FFF0: FFF1 notify + FFF2 write — the other common ELM BLE
///                       UART layout
///  • Nordic UART      — 6E400001 service, …02 write, …03 notify
///
/// Flow: scan → connect → discover the UART → run the ELM init
/// sequence (ATZ, ATE0, ATL0, ATSP0) → probe the vehicle with
/// 0100 → read live data (Mode 01) and stored codes (Mode 03).
/// Responses are collected until the ELM's ">" prompt.
@MainActor
final class ELM327Client: NSObject, ObservableObject {
    @Published private(set) var state: OBDConnectionState = .starting
    @Published private(set) var adapters: [DiscoveredAdapter] = []
    @Published private(set) var adapterName: String?
    @Published private(set) var liveData = OBDLiveData()
    @Published private(set) var troubleCodes: [String] = []
    @Published private(set) var codesRead = false
    @Published private(set) var isReadingCodes = false
    @Published private(set) var readiness: OBDReadiness?
    @Published private(set) var isReadingReadiness = false
    @Published private(set) var fullRead: OBDFullRead?
    @Published private(set) var isReadingFull = false
    @Published private(set) var fullReadStatus: String?
    @Published private(set) var isDriveAlongActive = false
    @Published private(set) var drivePendingCodes: [String] = []
    @Published private(set) var driveCompletedMonitors: [String] = []
    @Published private(set) var lastDriveSummary: [String]?
    private var driveTask: Task<Void, Never>?
    private var driveStartNotReady: Set<String> = []
    @Published var statusMessage: String =
        "Plug your Bluetooth OBD adapter into the port under the dash, " +
        "turn the ignition ON, then scan for it."

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?

    private var responseBuffer = ""
    private var pendingResponse: CheckedContinuation<String, Error>?
    private let commandMutex = AsyncMutex()
    private var pollingTask: Task<Void, Never>?
    @Published private(set) var isPollingLive = false

    private struct UARTProfile {
        let service: CBUUID
        let write: CBUUID
        let notify: CBUUID
    }

    private static let uartProfiles: [UARTProfile] = [
        UARTProfile(service: CBUUID(string: "FFE0"),
                    write: CBUUID(string: "FFE1"),
                    notify: CBUUID(string: "FFE1")),
        UARTProfile(service: CBUUID(string: "FFF0"),
                    write: CBUUID(string: "FFF2"),
                    notify: CBUUID(string: "FFF1")),
        UARTProfile(service: CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"),
                    write: CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"),
                    notify: CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")),
    ]

    enum ELMError: LocalizedError {
        case notReady
        case timeout(String)
        case disconnected

        var errorDescription: String? {
            switch self {
            case .notReady:
                return "The adapter isn't ready yet."
            case .timeout(let command):
                return "The adapter didn't answer \(command) in time."
            case .disconnected:
                return "The adapter disconnected."
            }
        }
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: Scanning

    func startScan() {
        guard central.state == .poweredOn else {
            state = central.state == .unauthorized ? .unauthorized : .bluetoothOff
            return
        }
        adapters = []
        state = .scanning
        statusMessage = "Looking for your adapter…"
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopScan() {
        central.stopScan()
        if state == .scanning { state = .idle }
    }

    // MARK: Connect / disconnect

    func connect(to adapter: DiscoveredAdapter) {
        stopScan()
        state = .connecting(adapter.name)
        statusMessage = "Connecting to \(adapter.name)…"
        peripheral = adapter.peripheral
        adapter.peripheral.delegate = self
        central.connect(adapter.peripheral, options: nil)
    }

    func disconnect() {
        stopLivePolling()
        stopDriveAlong()
        if let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        cleanupConnection()
        state = .idle
        statusMessage = "Adapter disconnected. Scan again when you're ready."
    }

    private func cleanupConnection() {
        peripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        adapterName = nil
        liveData = OBDLiveData()
        troubleCodes = []
        codesRead = false
        readiness = nil
        fullRead = nil
        fullReadStatus = nil
        isDriveAlongActive = false
        driveTask?.cancel()
        driveTask = nil
        responseBuffer = ""
        if let pending = pendingResponse {
            pendingResponse = nil
            pending.resume(throwing: ELMError.disconnected)
        }
    }

    // MARK: Command channel

    /// Send one AT/OBD command and collect the reply up to the
    /// ELM's ">" prompt. Serialized — the ELM takes one at a
    /// time. Returns the cleaned response text (prompt and any
    /// command echo removed).
    private func sendCommand(_ command: String,
                             timeout: TimeInterval = 6) async throws -> String {
        await commandMutex.acquire()
        defer { commandMutex.release() }
        guard let peripheral, let writeCharacteristic else {
            throw ELMError.notReady
        }
        responseBuffer = ""
        let raw: String = try await withCheckedThrowingContinuation { continuation in
            pendingResponse = continuation
            let type: CBCharacteristicWriteType =
                writeCharacteristic.properties.contains(.writeWithoutResponse)
                    ? .withoutResponse : .withResponse
            let data = Data((command + "\r").utf8)
            peripheral.writeValue(data, for: writeCharacteristic, type: type)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if let pending = self.pendingResponse {
                    self.pendingResponse = nil
                    pending.resume(throwing: ELMError.timeout(command))
                }
            }
        }
        return Self.cleanResponse(raw, echoOf: command)
    }

    /// Strip the ">" prompt, the command's own echo (echo is on
    /// until ATE0 lands), and blank lines.
    private static func cleanResponse(_ raw: String, echoOf command: String) -> String {
        raw.replacingOccurrences(of: ">", with: "\n")
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.uppercased() != command.uppercased() }
            .joined(separator: "\n")
    }

    // MARK: ELM init sequence

    /// ATZ (reset) → ATE0 (echo off) → ATL0 (linefeeds off) →
    /// ATSP0 (automatic protocol) → 0100 (probe the vehicle).
    private func runInitSequence() async {
        guard let name = adapterName else { return }
        state = .initializing(name)
        do {
            let banner = try await sendCommand("ATZ", timeout: 8)
            guard banner.uppercased().contains("ELM") else {
                state = .failed("That device answered, but it doesn't "
                                + "sound like an ELM327 adapter.")
                statusMessage = "Connected to \(name), but it didn't "
                    + "introduce itself as an ELM327. This app talks to "
                    + "open ELM327 Bluetooth adapters (like the Veepeak "
                    + "OBDCheck BLE+)."
                return
            }
            _ = try await sendCommand("ATE0")
            _ = try await sendCommand("ATL0")
            _ = try await sendCommand("ATSP0")
            let probe = try await sendCommand("0100", timeout: 10)
            state = .ready
            if probe.uppercased().contains("UNABLE") || probe.isEmpty {
                statusMessage = "The adapter is awake, but the vehicle "
                    + "didn't answer. Make sure the ignition is ON "
                    + "(engine running is fine too), then read again."
            } else {
                statusMessage = "Connected to \(name) and talking to "
                    + "the vehicle. Read the live data or the trouble "
                    + "codes whenever you're ready."
            }
        } catch {
            state = .failed("The adapter stopped answering during setup.")
            statusMessage = "Setup didn't finish — the adapter may have "
                + "gone to sleep or out of range. Unplug it, plug it back "
                + "in, and connect again."
        }
    }

    // MARK: Live data (Mode 01)

    /// One pass over the headline readings: RPM (010C), coolant
    /// temp (0105), vehicle speed (010D), and battery voltage
    /// (ATRV — the adapter reads it off the port's power pin).
    func refreshLiveData() async {
        guard state.isReady else { return }
        var next = liveData
        if let response = try? await sendCommand("010C"),
           let value = Self.decodePID(response, pid: "0C",
                                      using: { (256 * $0 + $1) / 4 }) {
            next.rpm = value
        }
        if let response = try? await sendCommand("0105"),
           let value = Self.decodePID(response, pid: "05",
                                      using: { a, _ in a - 40 }) {
            next.coolantTempC = value
        }
        if let response = try? await sendCommand("010D"),
           let value = Self.decodePID(response, pid: "0D",
                                      using: { a, _ in a }) {
            next.speedKmh = value
        }
        if let response = try? await sendCommand("ATRV"),
           let volts = Self.decodeVoltage(response) {
            next.voltage = volts
        }
        liveData = next
    }

    func startLivePolling() {
        guard state.isReady, !isPollingLive else { return }
        isPollingLive = true
        pollingTask = Task { @MainActor in
            while !Task.isCancelled {
                await refreshLiveData()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    func stopLivePolling() {
        isPollingLive = false
        pollingTask?.cancel()
        pollingTask = nil
    }

    // MARK: Trouble codes (Mode 03)

    /// Read the stored diagnostic trouble codes. Decodes every
    /// 4-hex-digit group after the "43" response header into
    /// its P/C/B/U code; 0000 groups are padding, not codes.
    func readTroubleCodes() async {
        guard state.isReady, !isReadingCodes else { return }
        isReadingCodes = true
        defer { isReadingCodes = false }
        do {
            let response = try await sendCommand("03", timeout: 10)
            let codes = Self.decodeTroubleCodes(response)
            troubleCodes = codes
            codesRead = true
            statusMessage = codes.isEmpty
                ? "No stored trouble codes — the vehicle's computer is "
                    + "not holding any right now."
                : "Found \(codes.count) stored code\(codes.count == 1 ? "" : "s"). "
                    + "Send them to Torque and he'll explain them in "
                    + "plain language."
        } catch {
            statusMessage = "The code read didn't finish. Check the "
                + "ignition is ON and try again."
        }
    }

    // MARK: Readiness (Mode 01, PID 01)

    /// Read the inspection-readiness state: light on or off,
    /// the computer's code count, and which self-check
    /// monitors have finished. This is the screen an emissions
    /// test reads — a code can be fixed and the car still not
    /// ready until the monitors run.
    func readReadiness() async {
        guard state.isReady, !isReadingReadiness else { return }
        isReadingReadiness = true
        defer { isReadingReadiness = false }
        do {
            let response = try await sendCommand("0101", timeout: 10)
            if let decoded = Self.decodeReadiness(response) {
                readiness = decoded
                statusMessage = decoded.notReadyNames.isEmpty
                    ? "Readiness read — every supported monitor has run."
                    : "Readiness read — some monitors haven't finished "
                        + "yet. Driving a few normal trips finishes them."
            } else {
                statusMessage = "The vehicle didn't answer the "
                    + "readiness read. Ignition ON, then try again."
            }
        } catch {
            statusMessage = "The readiness read didn't finish. Check "
                + "the ignition is ON and try again."
        }
    }

    // MARK: Full vehicle read (Modes 09, 03, 07, 0A, 02, 01, 06)

    /// One Mode 01 PID the sweep knows how to read: its
    /// number, its plain name, and the standard formula that
    /// turns its data bytes into a display value. Only PIDs
    /// with settled SAE formulas are listed — a reading the
    /// app can't decode honestly doesn't get invented.
    private struct PIDSpec {
        let pid: Int
        let name: String
        let format: ([Int]) -> String?
    }

    private static func pct(_ numerator: Double, _ denominator: Double) -> String {
        String(format: "%.0f%%", numerator * 100 / denominator)
    }

    private static let pidSpecs: [PIDSpec] = [
        PIDSpec(pid: 0x04, name: "Calculated engine load",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x05, name: "Coolant temperature",
                format: { b in b.count > 0 ? "\(b[0] - 40) °C" : nil }),
        PIDSpec(pid: 0x06, name: "Short-term fuel trim (bank 1)",
                format: { b in b.count > 0 ? String(format: "%.1f%%", (Double(b[0]) - 128) * 100 / 128) : nil }),
        PIDSpec(pid: 0x07, name: "Long-term fuel trim (bank 1)",
                format: { b in b.count > 0 ? String(format: "%.1f%%", (Double(b[0]) - 128) * 100 / 128) : nil }),
        PIDSpec(pid: 0x08, name: "Short-term fuel trim (bank 2)",
                format: { b in b.count > 0 ? String(format: "%.1f%%", (Double(b[0]) - 128) * 100 / 128) : nil }),
        PIDSpec(pid: 0x09, name: "Long-term fuel trim (bank 2)",
                format: { b in b.count > 0 ? String(format: "%.1f%%", (Double(b[0]) - 128) * 100 / 128) : nil }),
        PIDSpec(pid: 0x0A, name: "Fuel pressure (gauge)",
                format: { b in b.count > 0 ? "\(b[0] * 3) kPa" : nil }),
        PIDSpec(pid: 0x0B, name: "Intake manifold pressure",
                format: { b in b.count > 0 ? "\(b[0]) kPa" : nil }),
        PIDSpec(pid: 0x0C, name: "Engine speed",
                format: { b in b.count > 1 ? "\((256 * b[0] + b[1]) / 4) rpm" : nil }),
        PIDSpec(pid: 0x0D, name: "Vehicle speed",
                format: { b in b.count > 0 ? "\(Int((Double(b[0]) * 0.621371).rounded())) mph" : nil }),
        PIDSpec(pid: 0x0E, name: "Timing advance",
                format: { b in b.count > 0 ? String(format: "%.1f°", Double(b[0]) / 2 - 64) : nil }),
        PIDSpec(pid: 0x0F, name: "Intake air temperature",
                format: { b in b.count > 0 ? "\(b[0] - 40) °C" : nil }),
        PIDSpec(pid: 0x10, name: "Mass air flow rate",
                format: { b in b.count > 1 ? String(format: "%.2f g/s", Double(256 * b[0] + b[1]) / 100) : nil }),
        PIDSpec(pid: 0x11, name: "Throttle position",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x1F, name: "Run time since engine start",
                format: { b in b.count > 1 ? "\(256 * b[0] + b[1]) s" : nil }),
        PIDSpec(pid: 0x21, name: "Distance with check-engine light on",
                format: { b in b.count > 1 ? "\(Int((Double(256 * b[0] + b[1]) * 0.621371).rounded())) mi" : nil }),
        PIDSpec(pid: 0x2C, name: "Commanded EGR",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x2D, name: "EGR error",
                format: { b in b.count > 0 ? String(format: "%.1f%%", (Double(b[0]) - 128) * 100 / 128) : nil }),
        PIDSpec(pid: 0x2F, name: "Fuel tank level",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x31, name: "Distance since codes cleared",
                format: { b in b.count > 1 ? "\(Int((Double(256 * b[0] + b[1]) * 0.621371).rounded())) mi" : nil }),
        PIDSpec(pid: 0x33, name: "Barometric pressure",
                format: { b in b.count > 0 ? "\(b[0]) kPa" : nil }),
        PIDSpec(pid: 0x3C, name: "Catalyst temperature (bank 1)",
                format: { b in b.count > 1 ? String(format: "%.1f °C", Double(256 * b[0] + b[1]) / 10 - 40) : nil }),
        PIDSpec(pid: 0x42, name: "Control module voltage",
                format: { b in b.count > 1 ? String(format: "%.2f V", Double(256 * b[0] + b[1]) / 1000) : nil }),
        PIDSpec(pid: 0x43, name: "Absolute load",
                format: { b in b.count > 1 ? pct(Double(256 * b[0] + b[1]), 255) : nil }),
        PIDSpec(pid: 0x45, name: "Relative throttle position",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x47, name: "Absolute throttle position B",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x4C, name: "Commanded throttle actuator",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x5C, name: "Engine oil temperature",
                format: { b in b.count > 0 ? "\(b[0] - 40) °C" : nil }),
        // Field Find 19 (Daniel, 2026-11-25): "I need it to do
        // everything it can do — read everything so a vehicle
        // can be fixed." The sweep table grows to every Mode 01
        // PID with a settled SAE formula — oxygen sensors
        // (narrow and wide-range), fuel rail pressures, EVAP,
        // pedal positions, torques, timers. Same honesty rule
        // as the original table: a PID whose formula isn't
        // settled doesn't get invented.
        PIDSpec(pid: 0x12, name: "Commanded secondary air status",
                format: { b in
                    guard b.count > 0 else { return nil }
                    switch b[0] & 0x03 {
                    case 1: return "upstream of the catalytic converter"
                    case 2: return "downstream of the catalytic converter"
                    default: return "off"
                    }
                }),
        PIDSpec(pid: 0x14, name: "Oxygen sensor B1 S1 voltage",
                format: { b in o2Voltage(b) }),
        PIDSpec(pid: 0x15, name: "Oxygen sensor B1 S2 voltage",
                format: { b in o2Voltage(b) }),
        PIDSpec(pid: 0x16, name: "Oxygen sensor B1 S3 voltage",
                format: { b in o2Voltage(b) }),
        PIDSpec(pid: 0x17, name: "Oxygen sensor B1 S4 voltage",
                format: { b in o2Voltage(b) }),
        PIDSpec(pid: 0x18, name: "Oxygen sensor B2 S1 voltage",
                format: { b in o2Voltage(b) }),
        PIDSpec(pid: 0x19, name: "Oxygen sensor B2 S2 voltage",
                format: { b in o2Voltage(b) }),
        PIDSpec(pid: 0x1A, name: "Oxygen sensor B2 S3 voltage",
                format: { b in o2Voltage(b) }),
        PIDSpec(pid: 0x1B, name: "Oxygen sensor B2 S4 voltage",
                format: { b in o2Voltage(b) }),
        PIDSpec(pid: 0x1C, name: "OBD standard this vehicle follows",
                format: { b in
                    guard b.count > 0 else { return nil }
                    let names: [Int: String] = [
                        1: "OBD-II (CARB)", 2: "OBD (EPA)",
                        3: "OBD and OBD-II", 4: "OBD-I",
                        6: "EOBD (Europe)", 7: "EOBD + OBD-II",
                        8: "EOBD + OBD", 9: "EOBD + OBD + OBD-II",
                        10: "JOBD (Japan)", 11: "JOBD + OBD-II",
                        12: "JOBD + EOBD", 13: "JOBD + EOBD + OBD-II",
                    ]
                    return names[b[0]] ?? "standard #\(b[0])"
                }),
        PIDSpec(pid: 0x1E, name: "Power take-off (PTO) status",
                format: { b in b.count > 0
                    ? ((b[0] & 0x01) != 0 ? "active" : "not active")
                    : nil }),
        PIDSpec(pid: 0x22, name: "Fuel rail pressure (vs manifold)",
                format: { b in b.count > 1
                    ? String(format: "%.0f kPa",
                             Double(256 * b[0] + b[1]) * 0.079)
                    : nil }),
        PIDSpec(pid: 0x23, name: "Fuel rail pressure (direct injection)",
                format: { b in b.count > 1
                    ? "\((256 * b[0] + b[1]) * 10) kPa"
                    : nil }),
        PIDSpec(pid: 0x24, name: "Oxygen sensor B1 S1 (wide-range)",
                format: { b in widebandO2(b) }),
        PIDSpec(pid: 0x25, name: "Oxygen sensor B1 S2 (wide-range)",
                format: { b in widebandO2(b) }),
        PIDSpec(pid: 0x26, name: "Oxygen sensor B1 S3 (wide-range)",
                format: { b in widebandO2(b) }),
        PIDSpec(pid: 0x27, name: "Oxygen sensor B1 S4 (wide-range)",
                format: { b in widebandO2(b) }),
        PIDSpec(pid: 0x28, name: "Oxygen sensor B2 S1 (wide-range)",
                format: { b in widebandO2(b) }),
        PIDSpec(pid: 0x29, name: "Oxygen sensor B2 S2 (wide-range)",
                format: { b in widebandO2(b) }),
        PIDSpec(pid: 0x2A, name: "Oxygen sensor B2 S3 (wide-range)",
                format: { b in widebandO2(b) }),
        PIDSpec(pid: 0x2B, name: "Oxygen sensor B2 S4 (wide-range)",
                format: { b in widebandO2(b) }),
        PIDSpec(pid: 0x2E, name: "Commanded evaporative purge",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x30, name: "Warm-ups since codes were cleared",
                format: { b in b.count > 0 ? "\(b[0])" : nil }),
        PIDSpec(pid: 0x32, name: "EVAP system vapor pressure",
                format: { b in
                    guard b.count > 1 else { return nil }
                    var raw = 256 * b[0] + b[1]
                    if raw > 32767 { raw -= 65536 }
                    return "\(raw / 4) Pa"
                }),
        PIDSpec(pid: 0x3D, name: "Catalyst temperature (bank 2, sensor 1)",
                format: { b in b.count > 1 ? String(format: "%.1f °C", Double(256 * b[0] + b[1]) / 10 - 40) : nil }),
        PIDSpec(pid: 0x3E, name: "Catalyst temperature (bank 1, sensor 2)",
                format: { b in b.count > 1 ? String(format: "%.1f °C", Double(256 * b[0] + b[1]) / 10 - 40) : nil }),
        PIDSpec(pid: 0x3F, name: "Catalyst temperature (bank 2, sensor 2)",
                format: { b in b.count > 1 ? String(format: "%.1f °C", Double(256 * b[0] + b[1]) / 10 - 40) : nil }),
        PIDSpec(pid: 0x44, name: "Commanded air-fuel equivalence ratio",
                format: { b in b.count > 1
                    ? String(format: "λ %.3f",
                             Double(256 * b[0] + b[1]) / 32768)
                    : nil }),
        PIDSpec(pid: 0x46, name: "Ambient air temperature",
                format: { b in b.count > 0 ? "\(b[0] - 40) °C" : nil }),
        PIDSpec(pid: 0x49, name: "Accelerator pedal position D",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x4A, name: "Accelerator pedal position E",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x4B, name: "Accelerator pedal position F",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x4D, name: "Time run with the check-engine light on",
                format: { b in b.count > 1 ? "\(256 * b[0] + b[1]) min" : nil }),
        PIDSpec(pid: 0x4E, name: "Time since codes were cleared",
                format: { b in b.count > 1 ? "\(256 * b[0] + b[1]) min" : nil }),
        PIDSpec(pid: 0x52, name: "Ethanol fuel percentage",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x5A, name: "Relative accelerator pedal position",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x5B, name: "Hybrid battery pack remaining life",
                format: { b in b.count > 0 ? pct(Double(b[0]), 255) : nil }),
        PIDSpec(pid: 0x5D, name: "Fuel injection timing",
                format: { b in b.count > 1
                    ? String(format: "%.2f°",
                             Double(256 * b[0] + b[1]) / 128 - 210)
                    : nil }),
        PIDSpec(pid: 0x5E, name: "Engine fuel rate",
                format: { b in b.count > 1
                    ? String(format: "%.1f L/h",
                             Double(256 * b[0] + b[1]) / 20)
                    : nil }),
        PIDSpec(pid: 0x61, name: "Driver's demanded engine torque",
                format: { b in b.count > 0 ? "\(b[0] - 125)%" : nil }),
        PIDSpec(pid: 0x62, name: "Actual engine torque",
                format: { b in b.count > 0 ? "\(b[0] - 125)%" : nil }),
        PIDSpec(pid: 0x63, name: "Engine reference torque",
                format: { b in b.count > 1 ? "\(256 * b[0] + b[1]) Nm" : nil }),
    ]

    /// Narrow-band oxygen sensor (PIDs 14–1B): byte A is the
    /// voltage (A/200 V); byte B is the short-term trim that
    /// sensor is driving (0xFF = the sensor isn't used for
    /// trim, so voltage alone is the honest read).
    private static func o2Voltage(_ b: [Int]) -> String? {
        guard b.count > 0 else { return nil }
        var text = String(format: "%.3f V", Double(b[0]) / 200)
        if b.count > 1, b[1] != 0xFF {
            text += String(format: " (trim %.1f%%)",
                           (Double(b[1]) - 128) * 100 / 128)
        }
        return text
    }

    /// Wide-range (lambda) oxygen sensor (PIDs 24–2B): bytes
    /// A–B are the equivalence ratio, C–D the sensor current.
    private static func widebandO2(_ b: [Int]) -> String? {
        guard b.count > 3 else { return nil }
        let lambda = Double(256 * b[0] + b[1]) / 32768
        let current = Double(256 * b[2] + b[3]) / 256 - 128
        return String(format: "λ %.3f, %.2f mA", lambda, current)
    }

    /// The PIDs worth asking the freeze frame about (frame 0).
    private static let freezeFramePIDs: Set<Int> = [
        0x04, 0x05, 0x06, 0x07, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        0x10, 0x11, 0x2F, 0x42,
    ]

    /// Read the ENTIRE vehicle in one pass — Daniel's rule:
    /// anything that takes an OBD plug gets read whole, not
    /// headline by headline. Each stage that the vehicle
    /// doesn't answer is left empty and the report says so.
    func runFullRead() async {
        guard state.isReady, !isReadingFull else { return }
        stopLivePolling()
        isReadingFull = true
        defer {
            isReadingFull = false
            fullReadStatus = nil
        }
        var read = OBDFullRead()

        fullReadStatus = "Reading the vehicle's identity (VIN)…"
        // FF15 (2026-11-25): the VIN ask gets up to 3 tries — a
        // multi-frame Mode 09 reply over BLE can arrive ragged on
        // the first pass. If it still won't decode, the raw answer
        // rides in the report so the failure is diagnosable from
        // the field instead of silent.
        var vinRaw: String?
        for _ in 1...3 {
            guard let response = try? await sendCommand("0902",
                                                        timeout: 12)
            else { continue }
            vinRaw = response
            if let vin = Self.decodeVIN(response) {
                read.vin = vin
                let details = Self.decodeVINDetails(vin)
                read.decodedYear = details.year
                read.decodedMake = details.make
                break
            }
        }
        if read.vin == nil {
            let raw = (vinRaw ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            read.vinNote = raw.isEmpty || raw.uppercased()
                    .contains("NO DATA")
                ? "the vehicle didn't answer the VIN ask (Mode 09)"
                : "the VIN wouldn't decode — the car answered: "
                  + String(raw.prefix(80))
        }
        if let response = try? await sendCommand("0904", timeout: 12) {
            read.calibrationIds = Self.decodeASCIIInfo(response, header: "4904")
        }
        // FF19: the rest of Mode 09 — the calibration
        // verification numbers (the checksum identity of the
        // software on each ECU; a tuner flash changes them)
        // and the in-use performance tracking counters (how
        // often each monitor has actually run vs. how often
        // it completed — the car's own work history).
        if let response = try? await sendCommand("0906", timeout: 12) {
            read.cvnValues = Self.decodeCVN(response)
        }
        if let response = try? await sendCommand("0908", timeout: 12) {
            read.iptLines = Self.decodeIPT(response, header: "4908")
        }
        if let response = try? await sendCommand("090A", timeout: 12) {
            read.ecuNames = Self.decodeASCIIInfo(response, header: "490A")
        }

        fullReadStatus = "Reading every kind of trouble code…"
        if let response = try? await sendCommand("03", timeout: 10) {
            read.storedCodes = Self.decodeTroubleCodes(response, header: "43")
            troubleCodes = read.storedCodes
            codesRead = true
        }
        if let response = try? await sendCommand("07", timeout: 10) {
            read.pendingCodes = Self.decodeTroubleCodes(response, header: "47")
        }
        if let response = try? await sendCommand("0A", timeout: 10) {
            read.permanentCodes = Self.decodeTroubleCodes(response, header: "4A")
        }

        fullReadStatus = "Reading inspection readiness…"
        if let response = try? await sendCommand("0101", timeout: 10),
           let decoded = Self.decodeReadiness(response) {
            read.readiness = decoded
            readiness = decoded
        }

        fullReadStatus = "Reading the freeze frame…"
        if let response = try? await sendCommand("0202", timeout: 10) {
            read.freezeFrameDTC = Self.decodeFreezeFrameDTC(response)
        }
        if read.freezeFrameDTC != nil {
            for spec in Self.pidSpecs where Self.freezeFramePIDs.contains(spec.pid) {
                let command = String(format: "02%02X00", spec.pid)
                if let response = try? await sendCommand(command, timeout: 8),
                   let bytes = Self.mode02Bytes(response, pid: spec.pid),
                   let value = spec.format(bytes) {
                    read.freezeFrame.append(OBDReading(
                        pid: String(format: "%02X", spec.pid),
                        name: spec.name, valueText: value))
                }
            }
        }

        fullReadStatus = "Sweeping every live reading the vehicle offers…"
        var supported: Set<Int> = []
        if let response = try? await sendCommand("0100", timeout: 10) {
            supported.formUnion(Self.supportedPIDs(response, base: 0x00))
        }
        if supported.contains(0x20),
           let response = try? await sendCommand("0120", timeout: 10) {
            supported.formUnion(Self.supportedPIDs(response, base: 0x20))
        }
        if supported.contains(0x40),
           let response = try? await sendCommand("0140", timeout: 10) {
            supported.formUnion(Self.supportedPIDs(response, base: 0x40))
        }
        let specs = Self.pidSpecs.filter { supported.contains($0.pid) }
        // Field Find 23 (Daniel, 2026-11-26): the one-attempt
        // sweep silently dropped Engine speed (010C) and
        // Vehicle speed (010D) on the Kicks run — Torque got
        // a MAF reading with no RPM to judge it against and
        // had to say so. Now every PID gets two attempts, the
        // headline four get a guaranteed re-read at the end,
        // and a PID that still won't answer is NAMED in the
        // report as unread instead of vanishing.
        func sweepValue(_ spec: PIDSpec) async -> String? {
            for _ in 0..<2 {
                let command = String(format: "01%02X", spec.pid)
                if let response = try? await sendCommand(command,
                                                          timeout: 8),
                   let bytes = Self.mode01Bytes(response, pid: spec.pid),
                   let value = spec.format(bytes) {
                    return value
                }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            return nil
        }
        for (index, spec) in specs.enumerated() {
            fullReadStatus = "Sweeping live readings… \(index + 1) of \(specs.count)"
            if let value = await sweepValue(spec) {
                read.sweep.append(OBDReading(
                    pid: String(format: "%02X", spec.pid),
                    name: spec.name, valueText: value))
            } else {
                read.unreadPIDs.append(spec.name)
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        // The headline guarantee: RPM, speed, coolant, and
        // load are the readings a diagnosis leans on — if the
        // sweep missed one the car supports, read it again.
        for headlinePid in [0x0C, 0x0D, 0x05, 0x04] {
            guard let spec = specs.first(where: { $0.pid == headlinePid }),
                  !read.sweep.contains(where: {
                      $0.pid == String(format: "%02X", headlinePid) })
            else { continue }
            if let value = await sweepValue(spec) {
                read.sweep.append(OBDReading(
                    pid: String(format: "%02X", spec.pid),
                    name: spec.name, valueText: value))
                read.unreadPIDs.removeAll { $0 == spec.name }
            }
        }
        // Keep the sweep in table order after any late inserts.
        let order = Dictionary(uniqueKeysWithValues:
            Self.pidSpecs.enumerated().map { ($0.element.pid, $0.offset) })
        read.sweep.sort {
            (order[Int($0.pid, radix: 16) ?? 0] ?? 0)
                < (order[Int($1.pid, radix: 16) ?? 0] ?? 0)
        }

        fullReadStatus = "Reading the on-board test results…"
        if let response = try? await sendCommand("06", timeout: 12) {
            read.mode06Lines = Self.decodeMode06(response)
        }
        if let response = try? await sendCommand("ATRV"),
           let volts = Self.decodeVoltage(response) {
            read.voltage = volts
        }

        fullRead = read
        statusMessage = "Full read complete — the whole vehicle, top "
            + "to bottom. Send it to Torque below and he explains "
            + "all of it."
    }

    // MARK: Drive-along (watch the monitors finish, live)

    /// The drive-along (Daniel, 2026-11-22: "that needs to be
    /// in the build as well"): some tests only run while
    /// driving, and some codes only set under load. Start it
    /// before pulling out and it polls readiness + speed +
    /// RPM the whole drive — each monitor checks off the
    /// moment the car finishes it, and pending codes (Mode
    /// 07) get swept for regularly, so a fault that only
    /// shows under load gets caught in the act. The driver
    /// drives; the app reads.
    func startDriveAlong() {
        guard state.isReady, !isDriveAlongActive else { return }
        stopLivePolling()
        isDriveAlongActive = true
        drivePendingCodes = []
        driveCompletedMonitors = []
        lastDriveSummary = nil
        driveStartNotReady = Set(readiness?.notReadyNames ?? [])
        statusMessage = "Drive-along running — Torque is watching "
            + "the monitors. You just drive."
        driveTask = Task { @MainActor in
            var iteration = 0
            var baselineKnown = self.readiness != nil
            while !Task.isCancelled && self.isDriveAlongActive {
                iteration += 1
                if let response = try? await self.sendCommand("0101", timeout: 8),
                   let decoded = Self.decodeReadiness(response) {
                    self.readiness = decoded
                    if !baselineKnown {
                        self.driveStartNotReady = Set(decoded.notReadyNames)
                        baselineKnown = true
                    }
                    self.driveCompletedMonitors = self.driveStartNotReady
                        .subtracting(Set(decoded.notReadyNames)).sorted()
                }
                if let response = try? await self.sendCommand("010D", timeout: 8),
                   let value = Self.decodePID(response, pid: "0D",
                                              using: { a, _ in a }) {
                    self.liveData.speedKmh = value
                }
                if let response = try? await self.sendCommand("010C", timeout: 8),
                   let value = Self.decodePID(response, pid: "0C",
                                              using: { (256 * $0 + $1) / 4 }) {
                    self.liveData.rpm = value
                }
                if iteration % 4 == 0,
                   let response = try? await self.sendCommand("07", timeout: 8) {
                    let pending = Self.decodeTroubleCodes(response, header: "47")
                    if !pending.isEmpty {
                        self.drivePendingCodes = pending
                    }
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    func stopDriveAlong() {
        guard isDriveAlongActive else { return }
        isDriveAlongActive = false
        driveTask?.cancel()
        driveTask = nil
        var lines: [String] = []
        if driveCompletedMonitors.isEmpty {
            lines.append("Monitors finished during the drive: none yet")
        } else {
            lines.append("Monitors finished during the drive: "
                         + driveCompletedMonitors.joined(separator: ", "))
        }
        if let readiness, !readiness.notReadyNames.isEmpty {
            lines.append("Still not ready after the drive: "
                         + readiness.notReadyNames.joined(separator: ", "))
        }
        if drivePendingCodes.isEmpty {
            lines.append("Pending codes caught while driving: none")
        } else {
            lines.append("Pending codes caught while driving: "
                         + drivePendingCodes.joined(separator: ", "))
        }
        lastDriveSummary = lines
        statusMessage = "Drive-along stopped. The results ride to "
            + "Torque with the button below."
    }

    /// The payload that rides to /mech/ask for the plain-
    /// language explanation and the safe-to-drive call.
    func buildOBDPayload() -> OBDPayload {
        OBDPayload(codes: troubleCodes,
                   live: liveData.isEmpty ? nil : liveData.snapshot,
                   adapter: adapterName,
                   readiness: readiness?.summaryLines)
    }

    // MARK: Response decoders (pure — the parsing rules)

    /// Pull the data bytes after "41 <pid>" out of a Mode 01
    /// reply and run the PID's formula over the first two.
    private static func decodePID(_ response: String, pid: String,
                                  using formula: (Int, Int) -> Int) -> Int? {
        let hex = response.uppercased().filter { $0.isHexDigit }
        guard let range = hex.range(of: "41" + pid) else { return nil }
        let tail = String(hex[range.upperBound...])
        var bytes: [Int] = []
        var index = tail.startIndex
        while tail.distance(from: index, to: tail.endIndex) >= 2 {
            let next = tail.index(index, offsetBy: 2)
            bytes.append(Int(tail[index..<next], radix: 16) ?? 0)
            index = next
        }
        guard let a = bytes.first else { return nil }
        return formula(a, bytes.count > 1 ? bytes[1] : 0)
    }

    /// ATRV answers like "12.6V".
    private static func decodeVoltage(_ response: String) -> Double? {
        let pattern = #"([0-9]+(?:\.[0-9]+)?)\s*V"#
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                   options: .caseInsensitive),
              let match = regex.firstMatch(
                in: response,
                range: NSRange(response.startIndex..., in: response)),
              let range = Range(match.range(at: 1), in: response) else {
            return nil
        }
        return Double(response[range])
    }

    /// DTC replies: one or more lines starting with the mode's
    /// response header ("43" stored, "47" pending, "4A"
    /// permanent), followed by DTC byte pairs.
    static func decodeTroubleCodes(_ response: String,
                                   header: String = "43") -> [String] {
        var codes: [String] = []
        for line in response.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let hex = line.uppercased().filter { $0.isHexDigit }
            guard hex.hasPrefix(header) else { continue }
            let body = hex.dropFirst(header.count)
            var index = body.startIndex
            while body.distance(from: index, to: body.endIndex) >= 4 {
                let next = body.index(index, offsetBy: 4)
                let group = body[index..<next]
                index = next
                if group == "0000" { continue }
                let b0 = Int(group.prefix(2), radix: 16) ?? 0
                let b1 = Int(group.suffix(2), radix: 16) ?? 0
                codes.append(decodeDTC(firstByte: b0, secondByte: b1))
            }
        }
        return codes
    }

    /// PID 01's four data bytes after the "41 01" header:
    /// A = light + code count, B = the three always-on
    /// monitors (support in the low bits, "not complete" in
    /// bits 4–6), C/D = support / "not complete" pairs for
    /// the eight spark-ignition monitors.
    static func decodeReadiness(_ response: String) -> OBDReadiness? {
        let hex = response.uppercased().filter { $0.isHexDigit }
        guard let range = hex.range(of: "4101") else { return nil }
        let tail = String(hex[range.upperBound...])
        var bytes: [Int] = []
        var index = tail.startIndex
        while tail.distance(from: index, to: tail.endIndex) >= 2
                && bytes.count < 4 {
            let next = tail.index(index, offsetBy: 2)
            bytes.append(Int(tail[index..<next], radix: 16) ?? 0)
            index = next
        }
        guard bytes.count == 4 else { return nil }
        let (a, b, c, d) = (bytes[0], bytes[1], bytes[2], bytes[3])
        var monitors: [OBDReadiness.Monitor] = []
        let alwaysOn: [(name: String, support: Int, pending: Int)] = [
            ("Misfire", b & 0x01, b & 0x10),
            ("Fuel system", b & 0x02, b & 0x20),
            ("Components", b & 0x04, b & 0x40),
        ]
        for entry in alwaysOn where entry.support != 0 {
            monitors.append(.init(name: entry.name,
                                  complete: entry.pending == 0))
        }
        let paired: [(name: String, bit: Int)] = [
            ("Catalyst", 0x01),
            ("Heated catalyst", 0x02),
            ("Evaporative system", 0x04),
            ("Secondary air", 0x08),
            ("A/C refrigerant", 0x10),
            ("Oxygen sensor", 0x20),
            ("Oxygen sensor heater", 0x40),
            ("EGR system", 0x80),
        ]
        for entry in paired where c & entry.bit != 0 {
            monitors.append(.init(name: entry.name,
                                  complete: d & entry.bit == 0))
        }
        return OBDReadiness(milOn: a & 0x80 != 0,
                            storedCodeCount: a & 0x7F,
                            monitors: monitors)
    }

    /// Split a hex string into bytes.
    private static func hexBytes(_ hex: String) -> [Int] {
        var bytes: [Int] = []
        var index = hex.startIndex
        while hex.distance(from: index, to: hex.endIndex) >= 2 {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(Int(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return bytes
    }

    /// The data bytes of a Mode 01 reply for one PID: find
    /// "41 <pid>" and take everything after it.
    static func mode01Bytes(_ response: String, pid: Int) -> [Int]? {
        let hex = response.uppercased().filter { $0.isHexDigit }
        let header = String(format: "41%02X", pid)
        guard let range = hex.range(of: header) else { return nil }
        return hexBytes(String(hex[range.upperBound...]))
    }

    /// The data bytes of a Mode 02 (freeze frame) reply: find
    /// "42 <pid>", skip the frame-number byte, take the rest.
    static func mode02Bytes(_ response: String, pid: Int) -> [Int]? {
        let hex = response.uppercased().filter { $0.isHexDigit }
        let header = String(format: "42%02X", pid)
        guard let range = hex.range(of: header) else { return nil }
        let bytes = hexBytes(String(hex[range.upperBound...]))
        guard bytes.count > 1 else { return nil }
        return Array(bytes.dropFirst())
    }

    /// The supported-PID bitmask of a 0100/0120/0140 reply:
    /// four bytes, MSB first — bit set means that PID answers.
    static func supportedPIDs(_ response: String, base: Int) -> Set<Int> {
        guard let bytes = mode01Bytes(response, pid: base),
              bytes.count >= 4 else { return [] }
        var supported: Set<Int> = []
        for offset in 0..<32 {
            let byte = bytes[offset / 8]
            let bit = 7 - (offset % 8)
            if byte & (1 << bit) != 0 {
                supported.insert(base + offset + 1)
            }
        }
        return supported
    }

    /// Mode 09 text info (VIN, calibration ID, ECU name): the
    /// reply is lines of "<header> <sequence> <ASCII bytes>".
    /// Collect the printable ASCII after each line's header
    /// and sequence byte, in order.
    static func decodeASCIIInfo(_ response: String, header: String) -> [String] {
        var text = ""
        var inRecord = false
        for line in response.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            var hex = line.uppercased().filter { $0.isHexDigit }
            // FF15 (2026-11-25): a multi-frame reply over CAN comes
            // back with a line counter in front of each line ("0:",
            // "1:", …) — with headers off that leaves the hex
            // starting "04902…", and the old header-prefix check
            // skipped every line, so the VIN silently never read
            // while single-frame codes decoded fine. Strip one
            // leading counter digit when what follows is the header
            // or a continuation of a record already started.
            var continuation = false
            if !hex.hasPrefix(header), hex.count > 1 {
                let rest = String(hex.dropFirst())
                if rest.hasPrefix(header) {
                    hex = rest
                } else if inRecord {
                    hex = rest
                    continuation = true
                }
            }
            // ISO-TP framing bytes can also sit in front of the
            // header ("1014" + header): start at the header.
            if !hex.hasPrefix(header), !continuation,
               let range = hex.range(of: header),
               hex.distance(from: hex.startIndex,
                            to: range.lowerBound) <= 6 {
                hex = String(hex[range.lowerBound...])
            }
            if hex.hasPrefix(header) {
                inRecord = true
                let bytes = hexBytes(String(hex.dropFirst(header.count)))
                for byte in bytes.dropFirst() { // sequence / count byte
                    if byte >= 0x20 && byte <= 0x7E {
                        text.append(Character(UnicodeScalar(UInt8(byte))))
                    } else if byte == 0x00 && !text.isEmpty {
                        text += "\u{1}" // record separator (multi-value replies)
                    }
                }
            } else if continuation {
                // A continuation frame is pure payload — every byte
                // counts, nothing is a sequence byte to drop.
                for byte in hexBytes(hex) {
                    if byte >= 0x20 && byte <= 0x7E {
                        text.append(Character(UnicodeScalar(UInt8(byte))))
                    } else if byte == 0x00 && !text.isEmpty {
                        text += "\u{1}"
                    }
                }
            }
        }
        return text.split(separator: "\u{1}")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The VIN out of a 0902 reply: the first Mode 09 record,
    /// 17 characters when the vehicle answers in full.
    static func decodeVIN(_ response: String) -> String? {
        guard let first = decodeASCIIInfo(response, header: "4902").first,
              first.count >= 11 else { return nil }
        return String(first.prefix(17))
    }

    /// The payload bytes of a Mode 09 reply, with the same
    /// frame handling decodeASCIIInfo uses (line counters,
    /// ISO-TP framing, continuation frames) — for the Mode 09
    /// records that are numbers, not text (CVN, IPT). The
    /// first byte after the header is the record count and
    /// is dropped; continuation frames are pure payload.
    static func mode09Bytes(_ response: String,
                            header: String) -> [Int] {
        var bytes: [Int] = []
        var inRecord = false
        for line in response.split(whereSeparator: {
            $0 == "\n" || $0 == "\r" }) {
            var hex = line.uppercased().filter { $0.isHexDigit }
            var continuation = false
            if !hex.hasPrefix(header), hex.count > 1 {
                let rest = String(hex.dropFirst())
                if rest.hasPrefix(header) {
                    hex = rest
                } else if inRecord {
                    hex = rest
                    continuation = true
                }
            }
            if !hex.hasPrefix(header), !continuation,
               let range = hex.range(of: header),
               hex.distance(from: hex.startIndex,
                            to: range.lowerBound) <= 6 {
                hex = String(hex[range.lowerBound...])
            }
            if hex.hasPrefix(header) {
                inRecord = true
                bytes.append(contentsOf:
                    hexBytes(String(hex.dropFirst(header.count)))
                        .dropFirst())
            } else if continuation {
                bytes.append(contentsOf: hexBytes(hex))
            }
        }
        return bytes
    }

    /// Calibration verification numbers (0906): each value
    /// is 4 bytes, shown as hex — the software's fingerprint
    /// on each ECU that reports one.
    static func decodeCVN(_ response: String) -> [String] {
        let bytes = mode09Bytes(response, header: "4906")
        guard bytes.count >= 4 else { return [] }
        var values: [String] = []
        var index = 0
        while index + 4 <= bytes.count {
            let group = bytes[index..<(index + 4)]
            if group.contains(where: { $0 != 0 }) {
                values.append(group.map {
                    String(format: "%02X", $0)
                }.joined())
            }
            index += 4
        }
        return values
    }

    /// In-use performance tracking (0908 spark / 090B
    /// diesel): pairs of 2-byte counters. The first two are
    /// standardized — how many times the conditions for
    /// monitoring were met, and the ignition counter. The
    /// rest are each monitor's completions over the times
    /// it ran, in the car's reported order; the labels for
    /// those vary by maker, so the pairs ride as numbers
    /// and Torque reads them in context.
    static func decodeIPT(_ response: String,
                          header: String) -> [String] {
        let bytes = mode09Bytes(response, header: header)
        guard bytes.count >= 4 else { return [] }
        var counters: [Int] = []
        var index = 0
        while index + 2 <= bytes.count {
            counters.append(256 * bytes[index] + bytes[index + 1])
            index += 2
        }
        var lines: [String] = []
        lines.append("Monitoring conditions met: \(counters[0])")
        if counters.count > 1 {
            lines.append("Ignition cycles: \(counters[1])")
        }
        var pair = 1
        var cursor = 2
        while cursor + 2 <= counters.count {
            lines.append("Monitor \(pair): completed "
                         + "\(counters[cursor]) of "
                         + "\(counters[cursor + 1]) runs")
            pair += 1
            cursor += 2
        }
        return lines
    }

    /// What a VIN itself knows: the model year (10th character,
    /// modern cycle) and the make (the WMI — first 3 characters —
    /// for the makes a US shop sees every week). An unknown WMI
    /// is no guess at all: the VIN still shows, the make stays blank.
    static func decodeVINDetails(_ vin: String) -> (year: String?, make: String?) {
        let chars = Array(vin.uppercased())
        var year: String?
        if chars.count >= 10 {
            let years: [Character: Int] = [
                "A": 2010, "B": 2011, "C": 2012, "D": 2013, "E": 2014,
                "F": 2015, "G": 2016, "H": 2017, "J": 2018, "K": 2019,
                "L": 2020, "M": 2021, "N": 2022, "P": 2023, "R": 2024,
                "S": 2025, "T": 2026, "V": 2027, "W": 2028, "X": 2029,
                "Y": 2030, "1": 2001, "2": 2002, "3": 2003, "4": 2004,
                "5": 2005, "6": 2006, "7": 2007, "8": 2008, "9": 2009,
            ]
            if let value = years[chars[9]] {
                year = String(value)
            }
        }
        var make: String?
        if chars.count >= 3 {
            make = wmiMakes[String(chars[0...2])]
        }
        return (year, make)
    }

    private static let wmiMakes: [String: String] = [
        "JN1": "Nissan", "JN8": "Nissan", "1N4": "Nissan",
        "1N6": "Nissan", "3N1": "Nissan", "3N6": "Nissan",
        "5N1": "Nissan",
        "1FA": "Ford", "1FT": "Ford", "1FM": "Ford",
        "2FA": "Ford", "2FM": "Ford", "3FA": "Ford", "WF0": "Ford",
        "1G1": "Chevrolet", "1GC": "Chevrolet", "1GN": "Chevrolet",
        "2G1": "Chevrolet", "3GN": "Chevrolet", "KL1": "Chevrolet",
        "1GT": "GMC", "2GT": "GMC", "3GT": "GMC",
        "1C3": "Chrysler", "1C4": "Jeep", "1C6": "Ram",
        "3C4": "Dodge", "3C6": "Ram", "ZAC": "Jeep",
        "JTD": "Toyota", "JTE": "Toyota", "4T1": "Toyota",
        "4T3": "Toyota", "5TD": "Toyota", "5TF": "Toyota",
        "2T1": "Toyota",
        "1HG": "Honda", "2HG": "Honda", "5FN": "Honda",
        "5J6": "Honda", "19X": "Acura",
        "KM8": "Hyundai", "KMH": "Hyundai", "5NP": "Hyundai",
        "5NM": "Hyundai",
        "KNA": "Kia", "KND": "Kia", "5XY": "Kia",
        "JF1": "Subaru", "JF2": "Subaru", "4S3": "Subaru",
        "4S4": "Subaru",
        "WBA": "BMW", "WBS": "BMW", "WBY": "BMW", "5UX": "BMW",
        "WDB": "Mercedes-Benz", "WDC": "Mercedes-Benz",
        "WDD": "Mercedes-Benz", "55S": "Mercedes-Benz",
        "WVW": "Volkswagen", "3VW": "Volkswagen", "1VW": "Volkswagen",
        "WAU": "Audi", "WA1": "Audi", "TRU": "Audi",
        "5YJ": "Tesla", "7SA": "Tesla",
        "JM1": "Mazda", "JM3": "Mazda", "3MZ": "Mazda",
        "JA3": "Mitsubishi", "JA4": "Mitsubishi",
        "YV1": "Volvo", "YV4": "Volvo",
        "SAL": "Land Rover", "SAJ": "Jaguar",
        "WP0": "Porsche", "WP1": "Porsche",
    ]

    /// The freeze frame's cause: a 0202 reply is
    /// "42 02 <frame> <DTC bytes>" — 0000 means no frame stored.
    static func decodeFreezeFrameDTC(_ response: String) -> String? {
        guard let bytes = mode02Bytes(response, pid: 0x02),
              bytes.count >= 2 else { return nil }
        if bytes[0] == 0 && bytes[1] == 0 { return nil }
        return decodeDTC(firstByte: bytes[0], secondByte: bytes[1])
    }

    /// Mode 06 on-board test results, best-effort plain lines:
    /// each "46" line carries a test ID, a component ID, and
    /// value / minimum / maximum words. Vehicles report these
    /// unevenly — a line that doesn't parse is skipped, never
    /// dressed up as something it isn't.
    static func decodeMode06(_ response: String) -> [String] {
        var lines: [String] = []
        for rawLine in response.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let hex = rawLine.uppercased().filter { $0.isHexDigit }
            guard hex.hasPrefix("46") else { continue }
            let bytes = hexBytes(String(hex.dropFirst(2)))
            var index = 0
            while bytes.count - index >= 8 {
                let tid = bytes[index]
                let cid = bytes[index + 1]
                let value = bytes[index + 2] * 256 + bytes[index + 3]
                let minValue = bytes[index + 4] * 256 + bytes[index + 5]
                let maxValue = bytes[index + 6] * 256 + bytes[index + 7]
                lines.append(String(
                    format: "Test $%02X, component $%02X: value %d (limits %d–%d)",
                    tid, cid, value, minValue, maxValue))
                index += 8
            }
        }
        return lines
    }

    /// One DTC from its two bytes: the first byte's top two
    /// bits pick the system (00=P, 01=C, 10=B, 11=U), the next
    /// two bits are the second digit, and the rest is hex.
    static func decodeDTC(firstByte b0: Int, secondByte b1: Int) -> String {
        let systems = ["P", "C", "B", "U"]
        let system = systems[(b0 >> 6) & 0x3]
        let secondDigit = (b0 >> 4) & 0x3
        return String(format: "%@%d%X%02X", system, secondDigit, b0 & 0xF, b1)
    }
}

// MARK: - CoreBluetooth delegates

extension ELM327Client: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if state == .starting || state == .bluetoothOff {
                state = .idle
            }
        case .poweredOff:
            state = .bluetoothOff
        case .unauthorized:
            state = .unauthorized
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name
        guard let name, !name.isEmpty else { return }
        if let index = adapters.firstIndex(where: { $0.peripheral.identifier == peripheral.identifier }) {
            adapters[index] = DiscoveredAdapter(peripheral: peripheral,
                                                name: name,
                                                rssi: RSSI.intValue)
        } else {
            adapters.append(DiscoveredAdapter(peripheral: peripheral,
                                              name: name,
                                              rssi: RSSI.intValue))
        }
        adapters.sort { $0.rssi > $1.rssi }
    }

    func centralManager(_ central: CBCentralManager,
                        didConnect peripheral: CBPeripheral) {
        adapterName = peripheral.name ?? "your adapter"
        statusMessage = "Connected — waking the adapter up…"
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        state = .failed("Couldn't connect to that adapter.")
        statusMessage = "The connection didn't go through. Stay close "
            + "to the vehicle and try again."
        cleanupConnection()
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        stopLivePolling()
        cleanupConnection()
        if state != .idle {
            state = .idle
            statusMessage = "The adapter disconnected. If it went to "
                + "sleep, unplug it and plug it back in, then scan again."
        }
    }
}

extension ELM327Client: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverServices error: Error?) {
        guard let services = peripheral.services, !services.isEmpty else {
            state = .failed("That device has no data services this app can use.")
            return
        }
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard writeCharacteristic == nil,
              let profile = Self.uartProfiles.first(where: { $0.service == service.uuid }),
              let characteristics = service.characteristics,
              let write = characteristics.first(where: { $0.uuid == profile.write }),
              let notify = characteristics.first(where: { $0.uuid == profile.notify }),
              write.properties.contains(.write) || write.properties.contains(.writeWithoutResponse),
              notify.properties.contains(.notify) || notify.properties.contains(.indicate)
        else { return }
        writeCharacteristic = write
        notifyCharacteristic = notify
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard characteristic == notifyCharacteristic, characteristic.isNotifying else {
            return
        }
        Task { @MainActor in
            await runInitSequence()
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard characteristic == notifyCharacteristic,
              let data = characteristic.value,
              let chunk = String(data: data, encoding: .utf8) else { return }
        responseBuffer += chunk
        if responseBuffer.contains(">"), let pending = pendingResponse {
            pendingResponse = nil
            let raw = responseBuffer
            responseBuffer = ""
            pending.resume(returning: raw)
        }
    }
}
