import SwiftUI

/// The OBD tab — Brain Code §8. Plug an open ELM327 Bluetooth
/// adapter (the recommended Veepeak OBDCheck BLE+ class) into
/// the vehicle's diagnostic port, and this tab talks to the
/// car: live data off Mode 01, stored trouble codes off
/// Mode 03, and a "Send to Torque" that hands the codes and
/// readings to Ember for the plain-language explanation and
/// the safe-to-drive call. Every state speaks plain language —
/// no adapter, Bluetooth off, vehicle silent: each says what
/// to do next, never a dead end.
struct OBDView: View {
    @EnvironmentObject private var elm: ELM327Client
    @EnvironmentObject private var jobStore: JobStore
    private let api = APIClient()

    @State private var vehicleYear = ""
    @State private var vehicleMake = ""
    @State private var vehicleModel = ""
    @State private var isAskingBrain = false
    @State private var brainAnswer: MechAskResponse?
    @State private var brainOutcome: MechOutcome?
    @State private var brainError: String?
    /// Field Find 25: set when a re-scan filed into an
    /// existing case by VIN instead of spawning a job.
    @State private var brainFiledNote: String?
    /// The case a filed re-scan's verdict belongs to.
    @State private var brainFiledCaseId: String?
    /// OBD chat (Field Find 17, Daniel, 2026-11-25): a chat
    /// box right in the OBD section — ask about THIS reading
    /// and Torque answers with the reading in front of him,
    /// not just the one-shot explanation.
    @State private var obdChatText = ""
    @State private var obdChatBusy = false
    @State private var obdChatError: String?
    @State private var obdChatThread: [(question: String,
                                        reply: String)] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    connectionCard
                    adapterBuyCard
                    if elm.state.isReady {
                        liveDataCard
                        readinessCard
                        driveAlongCard
                        codesCard
                        fullReadCard
                        brainCard
                        if canAskBrain {
                            obdChatCard
                        }
                    }
                    PoweredByLine()
                }
                .padding()
            }
            .background(Theme.cream)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                }
            }
            .navigationTitle("OBD")
            .onChange(of: elm.fullRead) { _, read in
                // The car names itself: a decoded VIN fills the
                // vehicle fields the brain card would otherwise
                // ask the user to type.
                guard let read else { return }
                if vehicleYear.isEmpty, let year = read.decodedYear {
                    vehicleYear = year
                }
                if vehicleMake.isEmpty, let make = read.decodedMake {
                    vehicleMake = make
                }
            }
        }
    }

    // MARK: Full vehicle read

    /// The whole-vehicle read (Daniel, 2026-11-22): one pass
    /// over everything the port offers — VIN and identity,
    /// stored/pending/permanent codes, the freeze frame, every
    /// supported live reading, Mode 06 test results, readiness.
    /// What it finds fills this card AND rides to the brain.
    private var fullReadCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The whole vehicle")
                .font(.headline)
            Text("One pass that reads everything the vehicle "
                 + "offers over OBD — not just the headline codes. "
                 + "Its identity off the VIN, every kind of code, "
                 + "the freeze frame from when the code set, every "
                 + "live reading it supports, and its on-board "
                 + "test results.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            if elm.isReadingFull {
                ProgressView(elm.fullReadStatus ?? "Reading the vehicle…")
            } else if let read = elm.fullRead {
                fullReadSections(read)
            }
            Button {
                Task { await elm.runFullRead() }
            } label: {
                Label(elm.fullRead == nil
                        ? "Read the whole vehicle" : "Read it again",
                      systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(elm.isReadingFull)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func fullReadSections(_ read: OBDFullRead) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let vin = read.vin {
                VStack(alignment: .leading, spacing: 2) {
                    Text("VIN")
                        .font(.caption.bold())
                        .foregroundStyle(Theme.inkSoft)
                    Text(vin)
                        .font(.subheadline.bold())
                        .monospaced()
                    let named = [read.decodedYear, read.decodedMake]
                        .compactMap { $0 }.joined(separator: " ")
                    if !named.isEmpty {
                        Text("Decodes to: \(named) — check the model "
                             + "field below is right, the VIN doesn't "
                             + "carry it plainly.")
                            .font(.caption)
                            .foregroundStyle(Theme.inkSoft)
                    }
                }
            }
            codeLine("Stored codes", read.storedCodes)
            codeLine("Pending codes", read.pendingCodes)
            codeLine("Permanent codes", read.permanentCodes)
            if let dtc = read.freezeFrameDTC {
                Text("Freeze frame — captured when \(dtc) set")
                    .font(.subheadline.bold())
                    .padding(.top, 2)
                ForEach(read.freezeFrame) { reading in
                    liveRow(reading.name, reading.valueText)
                }
            }
            if !read.sweep.isEmpty {
                Text("Every live reading it offers")
                    .font(.subheadline.bold())
                    .padding(.top, 2)
                ForEach(read.sweep) { reading in
                    liveRow(reading.name, reading.valueText)
                }
            }
            if !read.mode06Lines.isEmpty {
                Text("On-board test results (Mode 06)")
                    .font(.subheadline.bold())
                    .padding(.top, 2)
                ForEach(read.mode06Lines, id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .monospaced()
                }
            }
            if !read.calibrationIds.isEmpty || !read.cvnValues.isEmpty
                || !read.iptLines.isEmpty {
                Text("Vehicle records (Mode 09)")
                    .font(.subheadline.bold())
                    .padding(.top, 2)
                if !read.calibrationIds.isEmpty {
                    liveRow("Calibration IDs",
                            read.calibrationIds.joined(separator: ", "))
                }
                if !read.cvnValues.isEmpty {
                    liveRow("Calibration verification (CVN)",
                            read.cvnValues.joined(separator: ", "))
                }
                ForEach(read.iptLines, id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .monospaced()
                }
            }
            Text("All of this rides to Torque with the button "
                 + "below — its explanation works off the whole read.")
                .font(.caption)
                .foregroundStyle(Theme.inkSoft)
        }
    }

    private func codeLine(_ label: String, _ codes: [String]) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.subheadline)
            Spacer()
            Text(codes.isEmpty ? "none" : codes.joined(separator: ", "))
                .font(.subheadline.bold())
                .monospaced()
                .foregroundStyle(codes.isEmpty
                                 ? Theme.fixedGreen : Theme.warnAmber)
        }
    }

    // MARK: Connection

    @ViewBuilder
    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Your adapter", systemImage: "car.fill")
                .font(.headline)
            switch elm.state {
            case .starting:
                ProgressView("Waking Bluetooth up…")
            case .bluetoothOff:
                plainPrompt("Bluetooth is off. Turn it on in Settings, "
                            + "then come back here — the adapter talks "
                            + "to the app over Bluetooth.")
            case .unauthorized:
                plainPrompt("This app doesn't have Bluetooth permission "
                            + "yet. Open Settings, find this app, and turn "
                            + "Bluetooth on — without it, the adapter "
                            + "can't be reached.")
            case .idle, .failed:
                if case .failed(let message) = elm.state {
                    Text(message)
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.warnAmber)
                }
                Text(elm.statusMessage)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                Button {
                    elm.startScan()
                } label: {
                    Label("Scan for my adapter",
                          systemImage: "dot.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                adapterHelp
            case .scanning:
                ProgressView()
                Text(elm.statusMessage)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                if elm.adapters.isEmpty {
                    Text("Nothing yet. The adapter has to be plugged "
                         + "into the port and the ignition ON — most "
                         + "plugs only wake up with the vehicle awake.")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSoft)
                }
                ForEach(elm.adapters) { adapter in
                    Button {
                        elm.connect(to: adapter)
                    } label: {
                        HStack {
                            Image(systemName: "wave.3.right")
                            Text(adapter.name)
                            Spacer()
                            Text("tap to connect")
                                .font(.caption)
                                .foregroundStyle(Theme.inkSoft)
                        }
                    }
                    .buttonStyle(.bordered)
                }
                Button("Stop scanning", role: .cancel) { elm.stopScan() }
            case .connecting(let name), .initializing(let name):
                ProgressView()
                Text(elm.state == .connecting(name)
                     ? "Connecting to \(name)…"
                     : "Connected — setting up the ELM327…")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
            case .ready:
                Label("Connected to \(elm.adapterName ?? "your adapter")",
                      systemImage: "checkmark.circle.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.fixedGreen)
                Text(elm.statusMessage)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                Button("Disconnect", role: .destructive) { elm.disconnect() }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var adapterHelp: some View {
        Text("Works with open ELM327 Bluetooth (BLE) adapters — the "
             + "Veepeak OBDCheck BLE+ is the one this app is built and "
             + "tested around. Plugs that only talk to their own app "
             + "(like BlueDriver's) can't be read here. And if your "
             + "adapter's quick-start guide tells you to download a "
             + "scanner app like Car Scanner — skip that step. "
             + "AnyMech is the app; the plug is just its ears.")
            .font(.caption)
            .foregroundStyle(Theme.inkSoft)
    }

    /// The buy door (Daniel, 2026-11-20): a customer who lands
    /// on the OBD tab without a plug gets pointed at the exact
    /// recommended adapter instead of a dead end. The link
    /// opens the store page in the browser — the app itself
    /// sells nothing and takes no cut of the sale.
    private var adapterBuyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Don't have an adapter yet?", systemImage: "cart")
                .font(.headline)
            Text("AnyMech reads open ELM327 Bluetooth (BLE) adapters. "
                 + "The one it's built and tested around is the "
                 + "Veepeak OBDCheck BLE+.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            Link(destination: Config.recommendedAdapterBuyURL) {
                Label("Get the Veepeak OBDCheck BLE+",
                      systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            Link(destination: Config.recommendedAdapterDirectBuyURL) {
                Label("Or buy it direct from Veepeak",
                      systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Text("Both open in your browser. AnyMech doesn't sell "
                 + "adapters — you buy the plug, the app brings Torque.")
                .font(.caption)
                .foregroundStyle(Theme.inkSoft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func plainPrompt(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.inkSoft)
    }

    // MARK: Live data

    private var liveDataCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Live data")
                .font(.headline)
            liveRow("Engine speed",
                    elm.liveData.rpm.map { "\($0) rpm" })
            liveRow("Coolant temperature",
                    elm.liveData.coolantTempC.map { "\($0) °C" })
            liveRow("Vehicle speed",
                    elm.liveData.speedKmh.map {
                        "\(Int((Double($0) * 0.621371).rounded())) mph"
                    })
            liveRow("Battery voltage",
                    elm.liveData.voltage.map { String(format: "%.1f V", $0) })
            if elm.liveData.speedKmh == nil && !elm.liveData.isEmpty {
                Text("No speed reading while parked is normal on "
                     + "a lot of cars — that sensor reports once "
                     + "the wheels turn. The drive-along below "
                     + "reads it live while you drive.")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
            }
            HStack(spacing: 10) {
                Button {
                    Task { await elm.refreshLiveData() }
                } label: {
                    Label("Read once", systemImage: "gauge.with.dots.needle.33percent")
                }
                .buttonStyle(.bordered)
                Button {
                    elm.isPollingLive ? elm.stopLivePolling() : elm.startLivePolling()
                } label: {
                    Label(elm.isPollingLive ? "Stop live" : "Keep reading live",
                          systemImage: elm.isPollingLive ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.bordered)
                .tint(elm.isPollingLive ? Theme.warnAmber : Theme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func liveRow(_ label: String, _ value: String?) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            Text(value ?? "—")
                .font(.subheadline.bold())
                .monospacedDigit()
        }
    }

    // MARK: Readiness

    /// Inspection readiness (PID 01): what the emissions test
    /// will read. "Not ready" is not a failure — it means the
    /// car hasn't finished its self-checks since the codes
    /// were last cleared, and normal driving finishes them.
    private var readinessCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Inspection readiness")
                .font(.headline)
            if elm.isReadingReadiness {
                ProgressView("Asking the vehicle what it has finished checking…")
            } else if let readiness = elm.readiness {
                Label(readiness.milOn
                        ? "Check-engine light: ON"
                        : "Check-engine light: off",
                      systemImage: readiness.milOn
                        ? "exclamationmark.triangle.fill"
                        : "checkmark.circle.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(readiness.milOn
                                     ? Theme.warnAmber : Theme.fixedGreen)
                Text("Stored codes on the computer: "
                     + "\(readiness.storedCodeCount)")
                    .font(.subheadline)
                ForEach(readiness.monitors, id: \.name) { monitor in
                    HStack {
                        Text(monitor.name)
                            .font(.subheadline)
                        Spacer()
                        Text(monitor.complete ? "Ready" : "Not ready")
                            .font(.subheadline.bold())
                            .foregroundStyle(monitor.complete
                                             ? Theme.fixedGreen
                                             : Theme.warnAmber)
                    }
                }
                if !readiness.notReadyNames.isEmpty {
                    Text("Not ready just means the car hasn't "
                         + "finished that self-check since the codes "
                         + "were last cleared — a few normal trips "
                         + "finish them. It isn't a new fault.")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSoft)
                }
            } else {
                Text("Whether the vehicle's self-checks have all "
                     + "run — the other half of an emissions read, "
                     + "next to the codes themselves.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
            }
            Button {
                Task { await elm.readReadiness() }
            } label: {
                Label(elm.readiness == nil
                        ? "Check readiness" : "Check readiness again",
                      systemImage: "checklist")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            .disabled(elm.isReadingReadiness)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Drive-along

    /// The drive-along (Daniel, 2026-11-22): some monitors
    /// only run while driving, and some codes only set under
    /// load. Start it before pulling out — Torque watches
    /// each monitor check off live and sweeps for pending
    /// codes the whole way. The driver drives; the app reads.
    private var driveAlongCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Drive-along — finish the monitors")
                .font(.headline)
            if elm.isDriveAlongActive {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(elm.liveData.speedKmh.map {
                            "\(Int((Double($0) * 0.621371).rounded())) mph"
                        } ?? "— mph")
                            .font(.title.bold())
                            .monospacedDigit()
                        Text("speed — wakes up when the wheels turn")
                            .font(.caption2)
                            .foregroundStyle(Theme.inkSoft)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(elm.liveData.rpm.map { "\($0)" } ?? "—")
                            .font(.title.bold())
                            .monospacedDigit()
                        Text("rpm")
                            .font(.caption2)
                            .foregroundStyle(Theme.inkSoft)
                    }
                }
                if let readiness = elm.readiness {
                    ForEach(readiness.monitors, id: \.name) { monitor in
                        HStack {
                            Text(monitor.name)
                                .font(.subheadline)
                            Spacer()
                            Text(monitor.complete ? "Ready ✓" : "Not ready")
                                .font(.subheadline.bold())
                                .foregroundStyle(monitor.complete
                                                 ? Theme.fixedGreen
                                                 : Theme.warnAmber)
                        }
                    }
                } else {
                    ProgressView("Asking the vehicle where its checks stand…")
                }
                if !elm.driveCompletedMonitors.isEmpty {
                    Text("Finished on this drive: "
                         + elm.driveCompletedMonitors.joined(separator: ", "))
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.fixedGreen)
                }
                if !elm.drivePendingCodes.isEmpty {
                    Text("Caught while driving: "
                         + elm.drivePendingCodes.joined(separator: ", ")
                         + " — a pending code set under way. Send it "
                         + "to Torque below.")
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.warnAmber)
                }
                Text("Phone in its holder, eyes on the road — "
                     + "Torque reads, you drive.")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
                Button(role: .destructive) {
                    elm.stopDriveAlong()
                } label: {
                    Label("End the drive-along", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                Text("After a fix or a code clear, the car's "
                     + "self-checks have to run again — and some "
                     + "only run while driving, each under its own "
                     + "conditions. Start the drive-along before "
                     + "you pull out: it watches every monitor "
                     + "check off as it finishes, and listens for "
                     + "codes that only set under load.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                Text("A typical cycle: cold start, idle a couple "
                     + "of minutes, a steady cruise around 55 for "
                     + "about five minutes, ease off and coast "
                     + "down, a little stop-and-go, then idle. "
                     + "Your car's exact recipe varies — Torque "
                     + "knows your make's version; ask it. EVAP is "
                     + "famously the last to set.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                if let summary = elm.lastDriveSummary {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Last drive:")
                            .font(.footnote.bold())
                        ForEach(summary, id: \.self) { line in
                            Text(line)
                                .font(.footnote)
                                .foregroundStyle(Theme.inkSoft)
                        }
                    }
                }
                Button {
                    elm.startDriveAlong()
                } label: {
                    Label("Start the drive-along",
                          systemImage: "steeringwheel")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Trouble codes

    private var codesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Trouble codes")
                .font(.headline)
            if elm.isReadingCodes {
                ProgressView("Asking the vehicle for its stored codes…")
            } else if elm.codesRead {
                if elm.troubleCodes.isEmpty {
                    Label("No stored codes. The computer isn't holding any.",
                          systemImage: "checkmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(Theme.fixedGreen)
                } else {
                    ForEach(elm.troubleCodes, id: \.self) { code in
                        Text(code)
                            .font(.headline)
                            .monospaced()
                    }
                    Text("Send them to Torque below — he'll say what "
                         + "each one means, what usually causes it, and "
                         + "whether it's safe to drive.")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSoft)
                }
            } else {
                Text("The codes the vehicle's computer has stored — "
                     + "the check-engine light's reasons, in its own words.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
            }
            Button {
                Task { await elm.readTroubleCodes() }
            } label: {
                Label(elm.codesRead ? "Read the codes again" : "Read trouble codes",
                      systemImage: "list.bullet.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(elm.isReadingCodes)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Send to the brain

    private var canAskBrain: Bool {
        elm.codesRead || !elm.liveData.isEmpty || elm.fullRead != nil
    }

    private var brainCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask Torque about it")
                .font(.headline)
            Text("Optional — the vehicle, if you know it. Run the "
                 + "whole-vehicle read above and the car names "
                 + "itself off its VIN. The codes carry the story "
                 + "either way.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            TextField("Year — 2020, 2023…", text: $vehicleYear)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.numberPad)
            TextField("Make — Ford, Chevy…", text: $vehicleMake)
                .textFieldStyle(.roundedBorder)
            TextField("Model — F-150, Silverado…", text: $vehicleModel)
                .textFieldStyle(.roundedBorder)
            Button {
                sendToBrain()
            } label: {
                Label("Send to Torque", systemImage: "brain")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(!canAskBrain || isAskingBrain)
            if !canAskBrain {
                Text("Read the live data, the trouble codes, or the "
                     + "whole vehicle first — that's what Torque "
                     + "explains.")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
            }
            if isAskingBrain {
                ProgressView("Torque is reading your vehicle…")
            }
            if let brainError {
                Text(brainError)
                    .font(.footnote)
                    .foregroundStyle(Theme.warnAmber)
            }
            if let brainAnswer {
                AnswerCard(response: brainAnswer, outcome: brainOutcome,
                           machine: MachineInfo.from(
                               year: vehicleYear, make: vehicleMake,
                               model: vehicleModel, engine: ""),
                           outcomeCaseId: brainFiledCaseId) { verdict in
                    brainOutcome = verdict
                }
                if let brainFiledNote {
                    Text(brainFiledNote)
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.fixedGreen)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// The OBD chat card (Field Find 17): the conversation
    /// about the reading lives beside the reading. Every ask
    /// carries the full reading context — codes, readiness,
    /// the whole-vehicle read, the drive-along — plus what
    /// Torque already said about it, so a question like "why
    /// is the MAF at 28?" lands on a Torque who can see the
    /// same numbers the user sees.
    private var obdChatCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask Torque about this reading")
                .font(.headline)
            Text("See a number you don't like, or one you don't "
                 + "understand? Ask here — Torque answers with "
                 + "this whole reading in front of him.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            ForEach(Array(obdChatThread.enumerated()),
                    id: \.offset) { _, turn in
                VStack(alignment: .leading, spacing: 6) {
                    Text("You: \(turn.question)")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.steel)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        .padding(8)
                        .background(Theme.cream)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    MarkdownReply(text: turn.reply)
                        .font(.body)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask about this reading…",
                          text: $obdChatText, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                Button {
                    sendOBDChat()
                } label: {
                    if obdChatBusy {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                }
                .disabled(obdChatBusy
                          || obdChatText.trimmingCharacters(
                              in: .whitespacesAndNewlines).isEmpty)
            }
            if let obdChatError {
                Text(obdChatError)
                    .font(.caption)
                    .foregroundStyle(Theme.warnAmber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// The reading as prompt context — the same assembly the
    /// one-shot explanation uses, so the chat and the Send to
    /// Torque answer work off identical testimony.
    private func readingContextText() -> String {
        var text = ""
        if !elm.troubleCodes.isEmpty {
            text += " Stored codes: "
                + elm.troubleCodes.joined(separator: ", ") + "."
        }
        if let readiness = elm.readiness {
            text += " Readiness: "
                + readiness.summaryLines.joined(separator: "; ") + "."
        }
        if let fullRead = elm.fullRead {
            text += "\n\nFull vehicle read (everything the port "
                + "offered):\n"
                + fullRead.reportLines.joined(separator: "\n")
        }
        if let driveSummary = elm.lastDriveSummary {
            text += "\n\nDrive-along results:\n"
                + driveSummary.joined(separator: "\n")
        }
        return text
    }

    private func sendOBDChat() {
        let asked = obdChatText.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { return }
        obdChatBusy = true
        obdChatError = nil
        var text = "Question about the OBD reading on my vehicle."
            + readingContextText()
        if let brainAnswer {
            text += "\n\nYou already explained this read as:\n\n\""
                + String(brainAnswer.reply.prefix(1200)) + "\""
        }
        if let last = obdChatThread.last {
            text += "\n\nYour last chat answer was:\n\n\""
                + String(last.reply.prefix(1200)) + "\""
        }
        text += "\n\nMy question: " + asked
        var machine = MachineInfo.from(year: vehicleYear,
                                       make: vehicleMake,
                                       model: vehicleModel,
                                       engine: "")
        // Field Find 24: the scanned VIN rides the
        // OBD chat too, when a full read has it.
        machine?.vin = elm.fullRead?.vin
        let payload = elm.buildOBDPayload()
        Task {
            do {
                let result = try await api.ask(
                    text: text, machine: machine,
                    symptom: "obd follow-up", photos: [],
                    obd: payload)
                obdChatThread.append((question: asked,
                                      reply: result.reply))
                // Field Find 20: save the turn on the
                // reading's job too, when that job exists.
                if let caseId = brainAnswer?.caseId {
                    jobStore.appendTurn(caseId: caseId,
                                        question: asked,
                                        reply: result.reply)
                }
                obdChatText = ""
            } catch {
                obdChatError = "That question didn't go through — "
                    + "check your connection and tap again."
            }
            obdChatBusy = false
        }
    }

    private func sendToBrain() {
        let payload = elm.buildOBDPayload()
        var machine = MachineInfo.from(year: vehicleYear, make: vehicleMake,
                                       model: vehicleModel, engine: "")
        // Field Find 24: the job remembers its vehicle.
        // The VIN the car itself reported and a one-line
        // summary of this scan ride the machine card into
        // this ask, onto the saved job, and into every
        // follow-up after it — the brain never has to ask
        // for the VIN of a car it already scanned.
        if machine == nil, let vin = elm.fullRead?.vin, !vin.isEmpty {
            machine = MachineInfo(year: nil, make: nil, model: nil,
                                  engine: nil, motor: nil, series: nil,
                                  vin: vin, lastScan: nil)
        }
        machine?.vin = elm.fullRead?.vin
        var scanBits: [String] = [elm.troubleCodes.isEmpty
            ? "no trouble codes"
            : "codes " + elm.troubleCodes.joined(separator: ", ")]
        if let readiness = elm.readiness {
            let ready = readiness.monitors.filter { $0.complete }.count
            scanBits.append("monitors \(ready)/\(readiness.monitors.count) Ready")
        }
        let scanDate = DateFormatter.localizedString(
            from: Date(), dateStyle: .medium, timeStyle: .short)
        machine?.lastScan = "OBD read \(scanDate): "
            + scanBits.joined(separator: "; ")
        var text = "Here are the readings from my vehicle — explain them "
            + "in plain language: what each code means, what usually "
            + "causes it, the likely fix, and whether it's safe to drive."
        if !elm.troubleCodes.isEmpty {
            text += " Stored codes: " + elm.troubleCodes.joined(separator: ", ") + "."
        }
        if let readiness = elm.readiness {
            text += " Readiness: "
                + readiness.summaryLines.joined(separator: "; ") + "."
        }
        if let fullRead = elm.fullRead {
            text += "\n\nFull vehicle read (everything the port "
                + "offered):\n"
                + fullRead.reportLines.joined(separator: "\n")
        }
        if let driveSummary = elm.lastDriveSummary {
            text += "\n\nDrive-along results:\n"
                + driveSummary.joined(separator: "\n")
        }
        let symptom = elm.troubleCodes.isEmpty
            ? "live data check"
            : "trouble codes " + elm.troubleCodes.joined(separator: " ")
        brainError = nil
        brainAnswer = nil
        brainOutcome = nil
        isAskingBrain = true
        Task {
            do {
                let result = try await api.ask(text: text, machine: machine,
                                               symptom: symptom, photos: [],
                                               obd: payload)
                brainAnswer = result
                let labelParts = [vehicleYear, vehicleMake, vehicleModel]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                // Field Find 25: a re-scan of a vehicle with
                // an open case FILES INTO that case — same
                // VIN, same repair, no duplicate job. The
                // scan joins the case's thread, its stamp
                // refreshes, and the fix can confirm on the
                // original case number.
                let filedCaseId: String
                if let vin = machine?.vin,
                   let keeper = jobStore.openJob(withVin: vin) {
                    let scanLabel = "Re-scan — "
                        + (elm.troubleCodes.isEmpty
                           ? "no trouble codes"
                           : "codes "
                            + elm.troubleCodes.joined(separator: ", "))
                    jobStore.appendTurn(caseId: keeper.id,
                                        question: scanLabel,
                                        reply: result.reply)
                    jobStore.refreshScan(caseId: keeper.id,
                                         machine: machine,
                                         codes: elm.troubleCodes)
                    brainFiledNote = "Filed into case \(keeper.id) — "
                        + "same VIN. No duplicate job created; the "
                        + "fix confirms on that case."
                    brainFiledCaseId = keeper.id
                    filedCaseId = keeper.id
                } else {
                    jobStore.add(JobCase(
                        id: result.caseId,
                        date: Date(),
                        question: "OBD read: " + (elm.troubleCodes.isEmpty
                            ? "live data" : elm.troubleCodes.joined(separator: ", ")),
                        machineLabel: labelParts.isEmpty
                            ? "Vehicle (OBD)" : labelParts.joined(separator: " "),
                        reply: result.reply,
                        mode: result.mode,
                        patternsConsulted: result.patternsConsulted.count,
                        outcome: nil,
                        machine: machine,
                        obdCodes: elm.troubleCodes))
                    brainFiledNote = nil
                    brainFiledCaseId = nil
                    filedCaseId = result.caseId
                }
                // Field Find 20: any chat turns from before
                // this job existed join it now, in order.
                for turn in obdChatThread {
                    jobStore.appendTurn(caseId: filedCaseId,
                                        question: turn.question,
                                        reply: turn.reply)
                }
            } catch {
                brainError = (error as? LocalizedError)?.errorDescription
                    ?? "That ask didn't go through — check your "
                        + "connection and try again."
            }
            isAskingBrain = false
        }
    }
}
