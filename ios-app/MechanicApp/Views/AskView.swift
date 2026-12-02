import SwiftUI
import PhotosUI
import UIKit
import AVFoundation

/// The Ask tab — a real conversation with Torque (build 23,
/// Daniel, 2026-11-28: "the chat box needs some work. It
/// don't flow fluently like this"). Photo-first per Brain
/// Code §3: snap the machine, its data plate, or the part;
/// type what's going on (or don't — the photos can speak
/// first). The thread is a message stream: your asks on the
/// right, Torque's answers as full cards in the stream —
/// the part dig, the reference photo, and the verdict
/// buttons live inside the answer, where they always did.
/// Machine context is a slim set-once bar instead of four
/// form fields. The composer clears the moment an ask
/// sends; New Chat starts a fresh thread; and each ask is
/// filed as a Job or run Info only — Info only saves
/// nothing on the phone, while the ask still runs through
/// the server and banks in the learning loop (§12).
///
/// Build 25 — FF32 + FF34 (Daniel, 2026-11-29): the chat
/// screen is now JUST a chat, modeled on Daniel's own chat
/// with WALL.E — "Needs to look identical": no mascot
/// poster, no welcome card, and ONE typing box. The answer
/// cards no longer carry a follow-up box of their own;
/// talking back happens in the composer, and a composer
/// send while a conversation is live is a follow-up on
/// that conversation — it stays alive the entire time, no
/// upkeep, and it saves when the app closes or the screen
/// clears (Job turns persist to My Jobs as they land;
/// every conversation, Job or Info only, is remembered
/// server-side per FF34).
struct AskView: View {
    @EnvironmentObject private var jobStore: JobStore
    private let api = APIClient()

    /// One exchange in the thread: the mechanic's ask and
    /// Torque's answer (nil while he's still digging).
    /// Build 25: a follow-up exchange continues the live
    /// conversation instead of opening a new case — its
    /// card carries no verdict buttons of its own (the
    /// conversation's lead card holds the verdict).
    private struct Exchange: Identifiable {
        let id = UUID()
        let userText: String
        let userPhotoCount: Int
        let machine: MachineInfo?
        var isFollowUp: Bool = false
        var response: MechAskResponse?
        var outcome: MechOutcome?
        var errorText: String?
    }

    /// Job vs Info only (Daniel, 2026-11-28): "every ask
    /// don't have to be saved it will eat up there storage
    /// as long as it banks in the learning loop it don't
    /// have to stay." Build 25 / FF34 (Daniel, 2026-11-29):
    /// the mode files the ask — or doesn't — but it no
    /// longer decides whether Torque remembers it. Memory
    /// is stored server-side either way.
    private enum FilingMode: String, CaseIterable {
        case job = "Job"
        case infoOnly = "Info only"
    }

    @State private var exchanges: [Exchange] = []
    @State private var filingMode: FilingMode = .job
    /// The live conversation (build 25 / FF32): the lead
    /// case every composer follow-up rides, and the machine
    /// the conversation is about. Nil until the first ask
    /// lands; cleared when the screen clears (New Chat) —
    /// which is the save point, everything already having
    /// persisted as it happened.
    @State private var conversationCaseId: String?
    @State private var conversationMachine: MachineInfo?

    @State private var yearText = ""
    @State private var makeText = ""
    @State private var modelText = ""
    @State private var engineText = ""
    @State private var showMachineSheet = false
    @State private var question = ""

    @State private var stagedPhotos: [StagedPhoto] = []
    @State private var librarySelection: [PhotosPickerItem] = []
    @State private var showPhotoChoice = false
    @State private var showLibraryPicker = false
    @State private var showCamera = false

    @State private var isAsking = false
    @State private var errorText: String?
    @State private var meterText: String?
    @State private var scrollNonce = 0
    /// Build 24 / FF31: the composer's focus, so the thread
    /// can scroll its bottom into view the moment typing
    /// starts (the keyboard no longer hides the frame).
    @FocusState private var composerFocused: Bool

    /// The scope lanes (Daniel, 2026-11-22): the app covers
    /// the house to the heavy equipment. A tapped lane rides
    /// into the ask as context — it aims the brain, it never
    /// gates anything.
    @State private var selectedLane: String?
    private let lanes = ["House", "Auto", "Small Engine", "Heavy Equipment"]

    /// Enhanced Hearing (§3): the mechanic's ears. One listen
    /// per ask, captured by the recorder below.
    @StateObject private var recorder = AudioRecorder()
    @State private var showListen = false

    private let bottomAnchor = "ask-thread-bottom"

    private var canAsk: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !stagedPhotos.isEmpty
            || recorder.recordedAudio != nil
    }

    private var currentMachine: MachineInfo? {
        MachineInfo.from(year: yearText, make: makeText,
                         model: modelText, engine: engineText)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                contextBar
                Divider()
                threadView
                if showListen || recorder.isRecording
                    || recorder.recordedAudio != nil {
                    listenCard
                        .padding(.horizontal)
                        .padding(.top, 8)
                }
                if !stagedPhotos.isEmpty {
                    stagingBar
                        .padding(.horizontal)
                        .padding(.top, 8)
                }
                if let errorText {
                    errorBanner(errorText)
                        .padding(.horizontal)
                        .padding(.top, 8)
                }
            }
            // FF31: the composer does NOT ride in an inset
            // here anymore. Builds 24–25 put it in this
            // VStack's bottom safe-area inset, and on
            // Daniel's phone the keyboard still covered the
            // typing row — the picker and caption lifted,
            // the box itself stayed under the keyboard
            // (his screenshot, 2026-11-30: "Chat box is
            // hidden"). The inset was nested too deep —
            // TabView → NavigationStack → this VStack — and
            // its safe area ends at the tab bar, so the
            // keyboard only lifted it partway. Build 26
            // moves the inset out onto the NavigationStack
            // itself (see the end of body) and hides the
            // tab bar while typing.
            .background(Theme.cream)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newChat()
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                }
            }
            .navigationTitle("Ask")
            .confirmationDialog("Add photos", isPresented: $showPhotoChoice) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Take Photo") { showCamera = true }
                }
                Button("Choose from Library") { showLibraryPicker = true }
                Button("Cancel", role: .cancel) {}
            }
            .photosPicker(isPresented: $showLibraryPicker,
                          selection: $librarySelection,
                          maxSelectionCount: Config.maxPhotos,
                          matching: .images,
                          photoLibrary: .shared())
            .onChange(of: librarySelection) { _, items in
                Task { await stageLibraryItems(items) }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker { image in stageCameraImage(image) }
                    .ignoresSafeArea()
            }
            .sheet(isPresented: $showMachineSheet) {
                machineSheet
            }
            .task { await refreshMeter() }
            .onChange(of: composerFocused) { _, focused in
                // FF31: when typing starts, pull the thread's
                // bottom into view above the raised composer.
                if focused { scrollNonce += 1 }
            }
        }
        // Build 26 / FF31, third fix (Daniel's verdict on
        // build 25, 2026-11-30: "Chat box is hidden"): the
        // composer inset rides on the NavigationStack — the
        // outermost container of this tab, whose safe area
        // reaches the window and tracks the keyboard the
        // whole way — instead of on the inner VStack, where
        // builds 24–25 had it and the keyboard still won.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer
        }
        // And while he's typing, the tab bar steps out of
        // the way: with it showing, this tab's safe area
        // ends at the tab bar and the keyboard inset comes
        // up short by about that much — exactly the slice
        // that hid the typing row. Focused = hidden; the
        // Done button drops the keyboard, focus clears,
        // and the tabs come back.
        .toolbar(composerFocused ? .hidden : .visible,
                 for: .tabBar)
    }

    // MARK: Sections

    /// The slim context bar: the machine, set once per
    /// conversation, plus the lane chips and the meter.
    private var contextBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    showMachineSheet = true
                } label: {
                    Label(machineSummary,
                          systemImage: "wrench.adjustable")
                        .font(.subheadline.bold())
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
                Spacer()
                if let meterText {
                    Text(meterText)
                        .font(.caption2)
                        .foregroundStyle(Theme.inkSoft)
                        .lineLimit(1)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(lanes, id: \.self) { lane in
                        Button {
                            selectedLane = (selectedLane == lane) ? nil : lane
                        } label: {
                            Text(lane)
                                .font(.caption.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)
                        .tint(selectedLane == lane ? Theme.accent : Theme.steel)
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Theme.paper)
    }

    private var machineSummary: String {
        let label = machineLabel(fallback: "")
        return label.isEmpty ? "Add the machine" : label
    }

    /// The machine fields, moved off the main screen into
    /// one set-once sheet (build 23): if you know it, it
    /// sharpens the manual dig; if you don't, the photo
    /// carries it.
    private var machineSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Year — 2020, 2023…", text: $yearText)
                        .keyboardType(.numberPad)
                    TextField("Make — Kohler, Barreto, Ford…", text: $makeText)
                    TextField("Model — 20RTK, F-150…", text: $modelText)
                    TextField("Engine — Confidant EZT740…", text: $engineText)
                } header: {
                    Text("The machine (optional)")
                } footer: {
                    Text("Set it once for this conversation. "
                         + "Every ask rides with it until you "
                         + "change it or start a new chat.")
                }
                if currentMachine != nil {
                    Section {
                        Button("Clear the machine", role: .destructive) {
                            yearText = ""
                            makeText = ""
                            modelText = ""
                            engineText = ""
                        }
                    }
                }
            }
            .navigationTitle("The machine")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showMachineSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    /// The message stream itself.
    private var threadView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Build 25 / FF32: no welcome poster —
                    // an empty thread is an empty chat
                    // screen, like Daniel's chat with
                    // WALL.E. The conversation is the screen.
                    ForEach(exchanges) { exchange in
                        exchangeView(exchange)
                    }
                    PoweredByLine()
                    Color.clear
                        .frame(height: 1)
                        .id(bottomAnchor)
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: scrollNonce) { _, _ in
                withAnimation {
                    proxy.scrollTo(bottomAnchor, anchor: .bottom)
                }
            }
        }
    }

    /// One exchange: the mechanic's bubble, then Torque's
    /// answer card in the stream — or his digging indicator,
    /// or the error, plainly shown.
    @ViewBuilder
    private func exchangeView(_ exchange: Exchange) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(exchange.userText)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Theme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    if exchange.userPhotoCount > 0 {
                        Label(exchange.userPhotoCount == 1
                                ? "1 photo sent"
                                : "\(exchange.userPhotoCount) photos sent",
                              systemImage: "photo")
                            .font(.caption2)
                            .foregroundStyle(Theme.inkSoft)
                    }
                }
            }
            if let response = exchange.response {
                // Build 25 / FF32: on this screen the card
                // carries no follow-up box (the composer is
                // the one box), and a follow-up's card
                // carries no verdict buttons — the lead
                // card holds the conversation's verdict.
                AnswerCard(response: response,
                           outcome: exchange.outcome,
                           machine: exchange.machine,
                           showsFollowUp: false,
                           showsVerdict: !exchange.isFollowUp) { verdict in
                    if let idx = exchanges.firstIndex(
                        where: { $0.id == exchange.id }) {
                        exchanges[idx].outcome = verdict
                    }
                }
            } else if let exchangeError = exchange.errorText {
                errorBanner(exchangeError)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Torque is digging into it…")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSoft)
                }
                .padding()
                .background(Theme.paper)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    /// The pinned composer: photo, listen, the ask box, and
    /// send — with the Job / Info only choice riding above
    /// it, at ask time.
    private var composer: some View {
        VStack(spacing: 8) {
            Picker("Save this ask as", selection: $filingMode) {
                ForEach(FilingMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            if filingMode == .infoOnly {
                Text("Info only — not filed as a job on this phone. "
                     + "Torque still learns from the ask, and "
                     + "remembers what you talked about.")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSoft)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 10) {
                Button {
                    showPhotoChoice = true
                } label: {
                    Image(systemName: "camera.fill")
                        .font(.title3)
                }
                .disabled(stagedPhotos.count >= Config.maxPhotos)
                Button {
                    showListen.toggle()
                } label: {
                    Image(systemName: recorder.recordedAudio != nil
                            ? "waveform.circle.fill" : "mic.fill")
                        .font(.title3)
                }
                TextField("Ask Torque…", text: $question, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .focused($composerFocused)
                Button {
                    ask()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title)
                }
                .disabled(!canAsk || isAsking)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Theme.paper)
    }

    /// Enhanced Hearing (Brain Code §3): when the complaint is
    /// a noise, the mechanic listens. Capture instructions are
    /// Daniel's own words from §3, shortened for the screen.
    /// The hearing is Torque's, by name (naming rule, Daniel,
    /// 2026-11-22 — the name landed the same day: Torque).
    private var listenCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Let Torque listen")
                .font(.headline)
            Text("A knock, a squeal, a grind, a bearing's whine — "
                 + "some clues only sound can carry. Record up to "
                 + "30 seconds of the machine and Torque hears "
                 + "it with your ask.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            Text("In a vehicle: radio OFF so the engine can be "
                 + "heard, phone in its holder while moving — "
                 + "or held near the dash parked, idling, or by "
                 + "a passenger.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            if recorder.isRecording {
                Button(role: .destructive) {
                    recorder.stop()
                } label: {
                    Label("Stop — \(Int(recorder.elapsed))s",
                          systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else if recorder.recordedAudio != nil {
                HStack(spacing: 10) {
                    Label("Listen attached — it'll ride with your ask",
                          systemImage: "waveform.circle.fill")
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.fixedGreen)
                    Spacer()
                    Button("Clear") { recorder.clear() }
                        .font(.footnote)
                }
            } else {
                Button {
                    recorder.start()
                } label: {
                    Label("Record the sound", systemImage: "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
            }
            if let listenError = recorder.errorText {
                Text(listenError)
                    .font(.caption)
                    .foregroundStyle(Theme.warnAmber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var stagingBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(stagedPhotos) { photo in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: photo.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Button {
                            stagedPhotos.removeAll { $0.id == photo.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .padding(2)
                    }
                }
            }
        }
    }

    private func errorBanner(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Theme.warnAmber)
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Actions

    private func stageLibraryItems(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let raw = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: raw),
               let jpeg = PhotoPrep.jpegForUpload(image),
               stagedPhotos.count < Config.maxPhotos {
                stagedPhotos.append(StagedPhoto(jpeg: jpeg, image: image))
            }
        }
        librarySelection = []
        if stagedPhotos.isEmpty && !items.isEmpty {
            errorText = "Those photos couldn't be read. Try again."
        }
    }

    private func stageCameraImage(_ image: UIImage) {
        if let jpeg = PhotoPrep.jpegForUpload(image),
           stagedPhotos.count < Config.maxPhotos {
            stagedPhotos.append(StagedPhoto(jpeg: jpeg, image: image))
        } else {
            errorText = "That photo couldn't be read. Try again."
        }
    }

    /// New Chat (build 23): a fresh thread — the stream, the
    /// machine context, and anything staged all clear. Filed
    /// jobs stay filed in My Jobs; nothing here un-files them.
    /// Build 25 / FF32: clearing the screen is a save point,
    /// not a delete — the live conversation ends here, and
    /// everything it held has already persisted (job turns
    /// in My Jobs as they landed; the conversation itself in
    /// Torque's server-side memory per FF34).
    private func newChat() {
        exchanges = []
        conversationCaseId = nil
        conversationMachine = nil
        yearText = ""
        makeText = ""
        modelText = ""
        engineText = ""
        selectedLane = nil
        question = ""
        stagedPhotos = []
        recorder.clear()
        showListen = false
        errorText = nil
    }

    private func ask() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let photos = stagedPhotos
        let audio = recorder.recordedAudio
        let machine = currentMachine
        let mode = filingMode
        // Build 27 / §14 (FF35): Torque can only file into
        // cases he can see — this phone's jobs ride along
        // as named targets on every ask from this screen.
        let targets = jobStore.jobs.map {
            MechFileTarget(id: $0.id,
                           label: $0.machineLabel.isEmpty
                               ? $0.question : $0.machineLabel)
        }
        var sentText = text
        if sentText.isEmpty {
            sentText = audio != nil
                ? "Listen to the sound I recorded and tell me what "
                    + "you hear — what it usually means and what to check."
                : "Here are photos of the machine. Tell me what "
                    + "I'm looking at and what to do."
        }
        if let lane = selectedLane {
            sentText = "[Lane: \(lane)] " + sentText
        }
        let displayText = text.isEmpty
            ? (audio != nil ? "(Voice listen)" : "(Photos)")
            : text
        // Build 25 / FF32: if a conversation is already live,
        // this send is a follow-up on it — the conversation
        // stays alive the entire time, and talking back is
        // just typing in the one box. The follow-up rides
        // the lead case with the last answer as context (the
        // same composition the answer card's box used to
        // send), and in Job mode the turn lands on the job —
        // no new case, no new job, no upkeep.
        let leadCase = conversationCaseId
        let exchange = Exchange(userText: displayText,
                                userPhotoCount: photos.count,
                                machine: leadCase != nil
                                    ? (conversationMachine ?? machine)
                                    : machine,
                                isFollowUp: leadCase != nil)
        exchanges.append(exchange)
        // The composer clears the moment the ask sends
        // (build 23 — the old form held the text hostage
        // until the answer came back, and then kept it).
        question = ""
        stagedPhotos = []
        recorder.clear()
        showListen = false
        errorText = nil
        isAsking = true
        scrollNonce += 1
        Task {
            do {
                let result: MechAskResponse
                if let leadCase {
                    let lastReply = exchanges
                        .last(where: { $0.response != nil })?
                        .response?.reply ?? ""
                    let excerpt = String(lastReply.prefix(1200))
                    var followText = "Follow-up on the same job (case "
                        + "\(leadCase)), same machine. Your last "
                        + "answer was:\n\n\"\(excerpt)\"\n\nThe "
                        + "follow-up: " + sentText
                    if !photos.isEmpty {
                        followText += "\n\n(\(photos.count) photo(s) "
                            + "attached — look at them; they are "
                            + "part of this follow-up.)"
                    }
                    result = try await api.ask(
                        text: followText,
                        machine: conversationMachine ?? machine,
                        symptom: "follow-up",
                        photos: photos.map(\.jpeg),
                        audio: audio,
                        obd: nil,
                        mode: mode == .job ? "job" : "info",
                        fileTargets: targets)
                    if mode == .job {
                        jobStore.appendTurn(
                            caseId: leadCase,
                            question: displayText,
                            reply: result.reply)
                    }
                } else {
                    result = try await api.ask(
                        text: sentText,
                        machine: machine,
                        symptom: text.isEmpty ? nil : text,
                        photos: photos.map(\.jpeg),
                        audio: audio,
                        obd: nil,
                        mode: mode == .job ? "job" : "info",
                        fileTargets: targets)
                    conversationCaseId = result.caseId
                    conversationMachine = machine
                    if mode == .job {
                        jobStore.add(JobCase(
                            id: result.caseId,
                            date: Date(),
                            question: text.isEmpty ? "Photo ask" : text,
                            machineLabel: machineLabel(
                                fallback: "Machine not named"),
                            reply: result.reply,
                            mode: result.mode,
                            patternsConsulted: result.patternsConsulted.count,
                            outcome: nil,
                            machine: machine))
                    }
                }
                // Build 27 / §14 (FF35): Torque filed files
                // during this ask — land this ask's photos
                // on the job he named. The server recorded
                // the filing; the photo bytes live here.
                for filing in result.filings ?? [] {
                    if filing.targetType == "case",
                       jobStore.job(caseId: filing.targetId) != nil {
                        jobStore.attachFiledPhotos(
                            caseId: filing.targetId,
                            photos: photos.map(\.jpeg),
                            what: filing.what)
                    }
                }
                if let idx = exchanges.firstIndex(
                    where: { $0.id == exchange.id }) {
                    exchanges[idx].response = result
                }
                await refreshMeter()
            } catch {
                if let idx = exchanges.firstIndex(
                    where: { $0.id == exchange.id }) {
                    exchanges[idx].errorText =
                        (error as? LocalizedError)?.errorDescription
                        ?? "That ask didn't go through. Check your "
                            + "connection and try again — Torque "
                            + "answers from the server."
                }
            }
            isAsking = false
            scrollNonce += 1
        }
    }

    private func machineLabel(fallback: String) -> String {
        let parts = [yearText, makeText, modelText, engineText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? fallback : parts.joined(separator: " ")
    }

    private func refreshMeter() async {
        do {
            let meter = try await api.meter()
            meterText = String(format: "Middleman meter · %d calls · $%.2f",
                               meter.calls, meter.totalCostUSD)
        } catch {
            meterText = "Torque not reached yet — check your connection."
        }
    }
}


// MARK: - The answer card (shared by Ask and OBD)

/// One brain answer, whole: the reply, what the pattern bank
/// already knew (Brain Code §12 — consulted BEFORE the
/// answer), the case id, and the verdict buttons that close
/// the loop.
/// Brain replies arrive as markdown — render them as
/// such (Field Find 10, Daniel, 2026-11-22: Torque gave
/// the PlayStation link as raw **url** text — asterisks
/// showing, nothing to tap). Inline markdown renders the
/// bold; bare URLs are wrapped as autolinks first so
/// they come out tappable; heading markers fold into
/// bold lines so no ### litters the answer.
struct MarkdownReply: View {
    let text: String

    var body: some View {
        Text(rendered)
            .textSelection(.enabled)
    }

    private var rendered: AttributedString {
        let linked = Self.autolinked(text)
        let folded = linked
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let rest = line.drop(while: { $0 == "#" })
                if rest.count != line.count, rest.hasPrefix(" ") {
                    return "**" + rest.dropFirst() + "**"
                }
                return String(line)
            }
            .joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: folded,
                                      options: options))
            ?? AttributedString(folded)
    }

    /// Wrap bare https://… runs in <…> so the markdown
    /// parser makes them links — skipping ones already
    /// inside [text](url) or <url>, and leaving trailing
    /// sentence punctuation outside the link.
    private static func autolinked(_ raw: String) -> String {
        let pattern = #"https?://[^\s<>\]\)\*]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern)
        else { return raw }
        let ns = raw as NSString
        var result = ""
        var last = 0
        for match in regex.matches(
            in: raw, range: NSRange(location: 0, length: ns.length)) {
            var url = ns.substring(with: match.range)
            var trailing = ""
            while let tail = url.last, ".,".contains(tail) {
                trailing = String(tail) + trailing
                url.removeLast()
            }
            let before = match.range.location >= 2
                ? ns.substring(with: NSRange(
                    location: match.range.location - 2, length: 2))
                : ""
            result += ns.substring(with: NSRange(
                location: last,
                length: match.range.location - last))
            if before == "](" || before.hasSuffix("<") {
                result += url
            } else {
                result += "<" + url + ">"
            }
            result += trailing
            last = match.range.location + match.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}

struct AnswerCard: View {
    let response: MechAskResponse
    let outcome: MechOutcome?
    /// The machine this answer is about, when the parent
    /// knows it — the "Get the part" dig rides it, so the
    /// part offer is for THIS machine, not a generic one.
    /// (Field find, Daniel, 2026-11-22: the part dig used to
    /// send machine: nil, and its prompt never asked where
    /// to get the part or for options.)
    var machine: MachineInfo? = nil
    /// Build 25 / FF32 (Daniel, 2026-11-29): on the Ask chat
    /// screen there is ONE typing box — the main composer —
    /// so the card's own follow-up box is off there, and a
    /// follow-up's card carries no verdict buttons (the
    /// conversation's lead card holds the verdict). Other
    /// surfaces (the OBD answer) keep the card as it was:
    /// box and buttons on.
    var showsFollowUp: Bool = true
    var showsVerdict: Bool = true
    /// Field Find 25: when this answer was filed into an
    /// existing case (a re-scan merged by VIN), the
    /// verdict belongs to THAT case, not the scan's own
    /// fresh server case — the buttons post here instead.
    var outcomeCaseId: String? = nil
    /// Called after a verdict posts successfully, so the
    /// parent can update its own record (JobStore included).
    let onOutcome: (MechOutcome) -> Void

    @EnvironmentObject private var jobStore: JobStore

    /// The part offer (§5) is a follow-up ask, fired from the
    /// button below — the closing move of the whole flow:
    /// the found problem points at its solution, then the app
    /// asks about getting the part.
    @State private var partReply: String?
    @State private var partBusy = false
    @State private var partError: String?
    /// Follow-up thread (Field Find 9, Daniel, 2026-11-22):
    /// an answer used to be a dead end — no box to answer
    /// back with. Now the conversation continues on the
    /// card: each follow-up rides the last answer as
    /// context, the same way the part dig does.
    @State private var followUpText = ""
    @State private var followUpBusy = false
    @State private var followUpError: String?
    /// Follow-up photos (Field Find 14, Daniel, 2026-11-25):
    /// the conversation box takes pictures too — a follow-up
    /// is often "here, look at this bolt," and words won't do.
    @State private var followUpPhotos: [StagedPhoto] = []
    @State private var followUpPhotoChoice = false
    @State private var followUpShowCamera = false
    @State private var followUpShowLibrary = false
    @State private var followUpLibrarySelection: [PhotosPickerItem] = []
    @State private var thread: [(question: String, reply: String)] = []
    /// Reference photo (build 22, Brain Code §3): Torque can
    /// show a real photo of the vehicle whose year/body is in
    /// question — "Does yours look like this one?" A follow-up
    /// answer can carry a NEW reference (the "not mine" loop),
    /// which replaces the one on this card with fresh buttons.
    @State private var activeRef: ReferencePhoto?
    @State private var activeRefLoaded = false
    @State private var refAnswered: Bool?
    @State private var refBusy = false
    private let api = APIClient()

    private var currentRef: ReferencePhoto? {
        activeRefLoaded ? activeRef : response.referencePhoto
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(response.mode == "online" ? "TORQUE · LIVE" : "OFFLINE SCAFFOLD")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(response.mode == "online"
                                ? Theme.fixedGreen : Theme.steel)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                Spacer()
                Text("Case \(response.caseId)")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSoft)
            }
            if response.mode != "online" {
                Text("Torque (Muse Ember) isn't wired yet, so "
                     + "this is the middleman proving its plumbing — the "
                     + "case is logged and the pattern bank was consulted, "
                     + "exactly like a live answer will be.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
            }
            MarkdownReply(text: response.reply)
                .font(.body)
            if let ref = currentRef {
                refSection(ref)
            }
            // Field Find 21 (Daniel, 2026-11-26): no banked
            // list on the answer card. The completed jobs
            // were piling onto every new answer as "The
            // pattern bank already knew:" clutter — the bank
            // still gets consulted and still learns, it just
            // doesn't show up here anymore.
            if response.mode == "online" {
                partSection
                threadTurns
                if showsFollowUp {
                followUpSection
                    .confirmationDialog("Add photos",
                                        isPresented: $followUpPhotoChoice) {
                        if UIImagePickerController
                            .isSourceTypeAvailable(.camera) {
                            Button("Take Photo") {
                                followUpShowCamera = true
                            }
                        }
                        Button("Choose from Library") {
                            followUpShowLibrary = true
                        }
                        Button("Cancel", role: .cancel) {}
                    }
                    .photosPicker(isPresented: $followUpShowLibrary,
                                  selection: $followUpLibrarySelection,
                                  maxSelectionCount: Config.maxPhotos,
                                  matching: .images,
                                  photoLibrary: .shared())
                    .onChange(of: followUpLibrarySelection) { _, items in
                        Task { await stageFollowUpLibraryItems(items) }
                    }
                    .fullScreenCover(isPresented: $followUpShowCamera) {
                        CameraPicker { image in
                            stageFollowUpCameraImage(image)
                        }
                        .ignoresSafeArea()
                    }
                }
            }
            if showsVerdict {
                OutcomeButtons(caseId: outcomeCaseId ?? response.caseId,
                               outcome: outcome) { verdict in
                    jobStore.recordOutcome(caseId: outcomeCaseId ?? response.caseId,
                                           outcome: verdict)
                    onOutcome(verdict)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// "Get the part" (§5): original number, cross-referenced
    /// numbers, and a cheaper route when one exists — with a
    /// standing order to the brain: never guess a number.
    @ViewBuilder
    private var partSection: some View {
        Divider()
        if let partReply {
            VStack(alignment: .leading, spacing: 6) {
                Label("Getting the part", systemImage: "cart.fill")
                    .font(.footnote.bold())
                MarkdownReply(text: partReply)
                    .font(.body)
            }
        } else {
            Button {
                fetchPartOffer()
            } label: {
                Label(partBusy ? "Digging the part numbers…"
                               : "Get the part",
                      systemImage: "cart")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            .disabled(partBusy)
            if let partError {
                Text(partError)
                    .font(.caption)
                    .foregroundStyle(Theme.warnAmber)
            }
        }
    }

    private func fetchPartOffer() {
        partBusy = true
        partError = nil
        let excerpt = String(response.reply.prefix(1200))
        let text = "Part offer for the job you just diagnosed. Your "
            + "answer was:\n\n\"\(excerpt)\"\n\nNow close with the "
            + "part offer (Brain Code §5), pulled up as options "
            + "the customer can pick from: the part name; the "
            + "ORIGINAL part number if you know it for certain; "
            + "the cross-referenced part numbers that do the same "
            + "job; and for each option, WHERE to get it — the "
            + "dealer, the national parts chains that stock that "
            + "number (O'Reilly, AutoZone, NAPA, Advance), the "
            + "farm/home stores when they carry it, or the online "
            + "route — with the cheaper route labeled as the "
            + "cheaper route. If a number isn't certain, say so "
            + "plainly — never guess a part number."
        Task {
            do {
                let result = try await api.ask(text: text, machine: machine,
                                               symptom: "part offer",
                                               photos: [], obd: nil)
                partReply = result.reply
                // Field Find 20: the part dig is part of the
                // job's conversation too — save it on the job.
                jobStore.appendTurn(caseId: response.caseId,
                                    question: "Get the part",
                                    reply: result.reply)
            } catch {
                partError = "The part dig didn't go through — check "
                    + "your connection and tap again."
            }
            partBusy = false
        }
    }

    /// The reference-photo card (build 22): the photo, what it
    /// is, where it came from, and the two taps that answer
    /// Torque. Photo-first, in reverse.
    @ViewBuilder
    private func refSection(_ ref: ReferencePhoto) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Label("Does yours look like this one?",
                  systemImage: "photo.on.rectangle.angled")
                .font(.footnote.bold())
                .foregroundStyle(Theme.steel)
            if let url = URL(string: ref.url) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit()
                    case .failure:
                        Text("The reference photo didn't load — "
                             + "Torque's description in his answer "
                             + "still stands.")
                            .font(.caption)
                            .foregroundStyle(Theme.inkSoft)
                    default:
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            Text("Reference: \(ref.label)")
                .font(.caption.bold())
            if let credit = ref.credit {
                Text("Photo: \(credit)")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSoft)
            }
            if let answered = refAnswered {
                Text(answered
                     ? "You confirmed: that's your vehicle."
                     : "You said: not mine.")
                    .font(.caption.bold())
                    .foregroundStyle(answered
                                     ? Theme.fixedGreen : Theme.steel)
            } else {
                HStack(spacing: 10) {
                    Button {
                        sendRefAnswer(mine: true)
                    } label: {
                        Label("That's mine",
                              systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.fixedGreen)
                    Button {
                        sendRefAnswer(mine: false)
                    } label: {
                        Label("Not mine",
                              systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.steel)
                }
                .disabled(refBusy)
                if refBusy {
                    ProgressView()
                }
            }
        }
    }

    /// The two taps answer Torque through the same follow-up
    /// machinery as the conversation box: the verdict rides back
    /// with the last answer as context, the turn lands on the
    /// thread and on the job, and a NEW reference photo in
    /// Torque's reply replaces this one with fresh buttons.
    private func sendRefAnswer(mine: Bool) {
        guard let ref = currentRef else { return }
        refBusy = true
        followUpError = nil
        let answer = mine
            ? "Yes — the reference photo you showed (\(ref.label)) "
              + "IS my vehicle. Same grille, headlights and front "
              + "bumper. Go with that year and body."
            : "No — the reference photo you showed (\(ref.label)) "
              + "is NOT my vehicle. My front end looks different. "
              + "Help me narrow down which year/body it actually is."
        let question = mine ? "That's mine (the reference photo)"
                            : "Not mine (the reference photo)"
        let lastReply = thread.last?.reply ?? response.reply
        let excerpt = String(lastReply.prefix(1200))
        let text = "Follow-up on the same job (case "
            + "\(response.caseId)), same machine. Your last "
            + "answer was:\n\n\"\(excerpt)\"\n\nThe follow-up: "
            + answer
        Task {
            do {
                let result = try await api.ask(text: text,
                                               machine: machine,
                                               symptom: "follow-up",
                                               photos: [], obd: nil)
                thread.append((question: question,
                               reply: result.reply))
                jobStore.appendTurn(caseId: response.caseId,
                                    question: question,
                                    reply: result.reply)
                refAnswered = mine
                if let newRef = result.referencePhoto {
                    activeRef = newRef
                    activeRefLoaded = true
                    refAnswered = nil
                }
            } catch {
                followUpError = "That answer didn't go through — "
                    + "check your connection and tap again."
            }
            refBusy = false
        }
    }

    /// The turns this card has collected (reference-photo
    /// answers, and box follow-ups where the box is on),
    /// shown stacked under the answer. Build 25 / FF32:
    /// display is separate from the box — on the Ask chat
    /// screen the turns still show, but the typing happens
    /// in the one main composer.
    @ViewBuilder
    private var threadTurns: some View {
        if !thread.isEmpty {
            Divider()
            ForEach(Array(thread.enumerated()), id: \.offset) { _, turn in
                VStack(alignment: .leading, spacing: 6) {
                    Text("You: \(turn.question)")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.steel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Theme.cream)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    MarkdownReply(text: turn.reply)
                        .font(.body)
                }
            }
        }
        if !showsFollowUp, let followUpError {
            Text(followUpError)
                .font(.caption)
                .foregroundStyle(Theme.warnAmber)
        }
    }

    /// The follow-up box: the conversation doesn't end at
    /// the first answer. Turns stack on the card; each one
    /// sends the last answer along as context (the
    /// middleman has no thread memory of its own, so the
    /// context rides in the ask, like the part dig).
    /// Build 25 / FF32: OFF on the Ask chat screen (one box
    /// there — the composer); still on where this card is
    /// used as a case surface, and the follow-up box proper
    /// lives on a reopened job in My Jobs.
    @ViewBuilder
    private var followUpSection: some View {
        Divider()
        Text("Ask a follow-up")
            .font(.footnote.bold())
            .foregroundStyle(Theme.steel)
        if !followUpPhotos.isEmpty { followUpStagingBar }
        HStack(alignment: .bottom, spacing: 8) {
            // Field Find 22 (Daniel, 2026-11-26): NO keyboard
            // toolbar on this field — the Ask screen already
            // carries one Done button, and a second one here
            // rendered as two floating Done pills.
            TextField("Keep the conversation going…",
                      text: $followUpText, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
            Button {
                followUpPhotoChoice = true
            } label: {
                Image(systemName: "camera.fill")
                    .font(.title3)
            }
            .disabled(followUpBusy
                      || followUpPhotos.count >= Config.maxPhotos)
            Button {
                sendFollowUp()
            } label: {
                if followUpBusy {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
            }
            .disabled(followUpBusy
                      || (followUpText.trimmingCharacters(
                            in: .whitespacesAndNewlines).isEmpty
                          && followUpPhotos.isEmpty))
        }
        if let followUpError {
            Text(followUpError)
                .font(.caption)
                .foregroundStyle(Theme.warnAmber)
        }
    }

    private func sendFollowUp() {
        let asked = followUpText.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let photos = followUpPhotos
        guard !asked.isEmpty || !photos.isEmpty else { return }
        followUpBusy = true
        followUpError = nil
        let lastReply = thread.last?.reply ?? response.reply
        let excerpt = String(lastReply.prefix(1200))
        var text = "Follow-up on the same job (case "
            + "\(response.caseId)), same machine. Your last "
            + "answer was:\n\n\"\(excerpt)\"\n\nThe follow-up: "
            + asked
        if !photos.isEmpty {
            text += "\n\n(\(photos.count) photo(s) attached — "
                + "look at them; they are part of this follow-up.)"
        }
        Task {
            do {
                let result = try await api.ask(text: text, machine: machine,
                                               symptom: "follow-up",
                                               photos: photos.map(\.jpeg),
                                               obd: nil)
                thread.append((question: asked.isEmpty
                                ? "(sent \(photos.count) photo(s))"
                                : asked,
                               reply: result.reply))
                // Build 22: a typed follow-up can also bring a
                // new reference photo — it takes over the card.
                if let newRef = result.referencePhoto {
                    activeRef = newRef
                    activeRefLoaded = true
                    refAnswered = nil
                }
                // Field Find 20: save the turn on the job
                // itself, not just this card's memory — the
                // job is where the conversation must live.
                jobStore.appendTurn(
                    caseId: response.caseId,
                    question: asked.isEmpty
                        ? "(sent \(photos.count) photo(s))"
                        : asked,
                    reply: result.reply)
                followUpText = ""
                followUpPhotos = []
            } catch {
                followUpError = "That follow-up didn't go through — "
                    + "check your connection and tap again."
            }
            followUpBusy = false
        }
    }

    private var followUpStagingBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(followUpPhotos) { photo in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: photo.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Button {
                            followUpPhotos.removeAll { $0.id == photo.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .padding(2)
                    }
                }
            }
        }
    }

    private func stageFollowUpLibraryItems(
        _ items: [PhotosPickerItem]) async {
        for item in items {
            if let raw = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: raw),
               let jpeg = PhotoPrep.jpegForUpload(image),
               followUpPhotos.count < Config.maxPhotos {
                followUpPhotos.append(StagedPhoto(jpeg: jpeg,
                                                  image: image))
            }
        }
        followUpLibrarySelection = []
    }

    private func stageFollowUpCameraImage(_ image: UIImage) {
        if let jpeg = PhotoPrep.jpegForUpload(image),
           followUpPhotos.count < Config.maxPhotos {
            followUpPhotos.append(StagedPhoto(jpeg: jpeg, image: image))
        }
    }

}

// MARK: - The verdict buttons (the loop's closing half)

/// "That fixed it" / "Didn't fix it" — one tap posts
/// POST /mech/outcome against the case. Without this tap the
/// case teaches the bank nothing; the loop is only at max
/// when verdicts come back (Daniel's directive, 2026-11-20).
struct OutcomeButtons: View {
    let caseId: String
    let outcome: MechOutcome?
    let onRecorded: (MechOutcome) -> Void

    @State private var isPosting = false
    @State private var errorText: String?
    private let api = APIClient()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let outcome {
                Label(outcome == .fixed
                        ? "You marked it: fixed. The bank learned from this one."
                        : "You marked it: didn't fix it. The bank's record "
                            + "on that fix just went down — that's learning too.",
                      systemImage: outcome == .fixed
                        ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.footnote.bold())
                    .foregroundStyle(outcome == .fixed
                                     ? Theme.fixedGreen : Theme.warnAmber)
            } else {
                Text("Did that fix it? Your answer teaches the next job.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                HStack(spacing: 10) {
                    Button {
                        post(.fixed)
                    } label: {
                        Label("That fixed it", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.fixedGreen)
                    Button {
                        post(.notFixed)
                    } label: {
                        Label("Didn't fix it", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.warnAmber)
                }
                .disabled(isPosting)
                if isPosting {
                    ProgressView("Sending your verdict…")
                        .font(.caption)
                }
                if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(Theme.warnAmber)
                }
            }
        }
    }

    private func post(_ verdict: MechOutcome) {
        isPosting = true
        errorText = nil
        Task {
            do {
                _ = try await api.outcome(caseId: caseId, outcome: verdict)
                onRecorded(verdict)
            } catch {
                errorText = "The verdict didn't reach Torque — "
                    + "check your connection and tap again."
            }
            isPosting = false
        }
    }
}

// MARK: - Enhanced Hearing recorder (Brain Code §3)

/// The mechanic's ears. A thin wrapper over AVAudioRecorder:
/// 16 kHz mono WAV (linear PCM) — clear enough for a knock,
/// a squeal, or a misfire's rhythm to survive the trip. WAV
/// is not a style choice: the brain's audio input accepts
/// WAV and MP3 only — the old AAC/.m4a capture was rejected
/// at the API door (Field Find 12, 2026-11-24). The capture
/// caps itself at Config.maxListenSeconds; the brain hears
/// the sound, the case log only ever notes that a listen
/// was attached.
@MainActor
final class AudioRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published var recordedAudio: Data?
    @Published var errorText: String?

    private var recorder: AVAudioRecorder?
    private var monitor: Task<Void, Never>?
    private var fileURL: URL?

    func start() {
        errorText = nil
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                if granted {
                    self.beginRecording()
                } else {
                    self.errorText = "The microphone is off for this "
                        + "app. Open Settings, find this app, and "
                        + "turn Microphone on — the mechanic can't "
                        + "listen without it."
                }
            }
        }
    }

    private func beginRecording() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default)
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("anymech-listen.wav")
            fileURL = url
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
            ]
            let rec = try AVAudioRecorder(url: url, settings: settings)
            rec.prepareToRecord()
            guard rec.record(forDuration: Config.maxListenSeconds) else {
                throw NSError(domain: "AudioRecorder", code: 1)
            }
            recorder = rec
            recordedAudio = nil
            elapsed = 0
            isRecording = true
            monitor = Task { @MainActor [weak self] in
                while let self, self.isRecording {
                    self.elapsed = self.recorder?.currentTime ?? self.elapsed
                    if self.recorder?.isRecording == false {
                        self.finish()
                        break
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
        } catch {
            errorText = "Recording didn't start. Try again — if it "
                + "keeps failing, the ask still works without a listen."
        }
    }

    func stop() {
        recorder?.stop()
        finish()
    }

    private func finish() {
        guard isRecording || recorder != nil else { return }
        monitor?.cancel()
        monitor = nil
        recorder = nil
        isRecording = false
        elapsed = 0
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           !data.isEmpty {
            recordedAudio = data
        }
    }

    func clear() {
        recordedAudio = nil
        errorText = nil
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        fileURL = nil
    }
}
