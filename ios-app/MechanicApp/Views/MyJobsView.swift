import SwiftUI
import UIKit
import PhotosUI

/// My Jobs — this phone's case list. Every ask (photo or OBD)
/// lands here with its verdict state. A case with "No verdict
/// yet" still owes the learning loop its answer; tapping in
/// lets the user close it out whenever the job actually ends —
/// which is often hours after the ask, out in the yard.
struct MyJobsView: View {
    @EnvironmentObject private var jobStore: JobStore

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Group {
                    if jobStore.jobs.isEmpty {
                        ContentUnavailableView(
                            "No jobs yet",
                            systemImage: "wrench.and.screwdriver",
                            description: Text("Ask about a machine in the Ask "
                                              + "tab, or read a vehicle in the "
                                              + "OBD tab — the case lands here "
                                              + "so you can report how it ended."))
                    } else {
                        List(jobStore.jobs) { job in
                            NavigationLink(value: job.id) {
                                jobRow(job)
                            }
                        }
                        .listStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                PoweredByLine()
                    .padding(.vertical, 4)
            }
            .background(Theme.cream)
            .navigationTitle("My Jobs")
            .navigationDestination(for: String.self) { caseId in
                JobDetailView(caseId: caseId)
            }
        }
    }


    private func jobRow(_ job: JobCase) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(job.machineLabel)
                    .font(.subheadline.bold())
                Spacer()
                Text(job.date, style: .date)
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
            }
            Text(job.question)
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
                .lineLimit(2)
            if !job.parts.isEmpty {
                Text("\(job.parts.count) part\(job.parts.count == 1 ? "" : "s") installed")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
            }
            HStack(spacing: 6) {
                Image(systemName: job.outcome == nil
                      ? "clock.badge.questionmark"
                      : "checkmark.circle.fill")
                Text(job.outcomeLabel)
            }
            .font(.caption.bold())
            .foregroundStyle(job.outcome == nil
                             ? Theme.warnAmber
                             : Theme.fixedGreen)
        }
        .padding(.vertical, 4)
    }
}

/// One case, whole: the question, Torque's answer, what
/// the bank knew, and — until it's reported — the verdict
/// buttons. The record here reads live from the store, so a
/// verdict posted anywhere (Ask, OBD, or here) shows the same.
///
/// The case is NOT a dead end (Field Find 18, Daniel,
/// 2026-11-25): the chat box under the answer continues THIS
/// case — Torque asks for a photo, you don't have it yet, you
/// come back here later and send it. Before this, a saved job
/// could be read but never answered back.
struct JobDetailView: View {
    let caseId: String
    @EnvironmentObject private var jobStore: JobStore
    @EnvironmentObject private var dealerStore: DealerStore
    @EnvironmentObject private var proStore: ProStore
    @EnvironmentObject private var accountStore: AccountStore
    private let api = APIClient()
    @State private var isPosting = false
    @State private var errorText: String?
    /// Job chat (Field Find 18): follow-ups on THIS case,
    /// photos included — the same ride-in-context pattern the
    /// answer card's follow-up box uses (Field Find 9/14).
    @State private var chatText = ""
    @State private var chatBusy = false
    @State private var chatError: String?
    @State private var chatPhotos: [StagedPhoto] = []
    @State private var chatPhotoChoice = false
    @State private var chatShowCamera = false
    @State private var chatShowLibrary = false
    @State private var chatLibrarySelection: [PhotosPickerItem] = []
    /// Voice notes in the job chat (Daniel, 2026-11-25,
    /// riding Field Find 18): "a voice recorder in the box
    /// so you don't have to type if you don't want to." The
    /// same AudioRecorder the Ask tab's listen uses — Torque
    /// hears the note and answers it like a typed follow-up.
    @StateObject private var chatRecorder = AudioRecorder()
    @State private var partDraft: PartDraft?
    /// Merge jobs (Field Find 25): pull other jobs into
    /// this one from the job screen.
    @State private var showMergeSheet = false
    @State private var laborText = ""
    @State private var markupText = ""
    @State private var pricingLoaded = false
    @State private var estimateText: String?
    @State private var estimateBusy = false
    @State private var estimateError: String?
    @State private var showInvoice = false
    @State private var invoiceCopied = false
    @State private var stripeBusy = false
    @State private var stripeInvoice: MechInvoiceResponse?
    @State private var stripeError: String?

    private var job: JobCase? { jobStore.job(caseId: caseId) }

    var body: some View {
        ScrollView {
            if let job {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.machineLabel)
                            .font(.title3.bold())
                            .foregroundStyle(Theme.steel)
                        Text(job.date, style: .date)
                            .font(.caption)
                            .foregroundStyle(Theme.inkSoft)
                        Text("Case \(job.id)")
                            .font(.caption2)
                            .foregroundStyle(Theme.inkSoft)
                        // Field Find 24: the job shows the
                        // vehicle it remembers — VIN and the
                        // latest scan, when a scan stamped it.
                        if let vin = job.machine?.vin, !vin.isEmpty {
                            Text("VIN \(vin)")
                                .font(.caption2)
                                .foregroundStyle(Theme.inkSoft)
                        }
                        if let scan = job.machine?.lastScan, !scan.isEmpty {
                            Text(scan)
                                .font(.caption2)
                                .foregroundStyle(Theme.inkSoft)
                        }
                    }
                    section("You asked", job.question)
                    answerSection(job)
                    if job.mode == "online" {
                        chatSection(job)
                    }
                    if !job.filedPhotos.isEmpty {
                        filedPhotosSection(job)
                    }
                    Text(job.mode == "online"
                         ? "Powered by Meta Muse Ember 1.0"
                         : "Answered by the offline scaffold (Torque not "
                            + "wired yet) — the case still logged and the "
                            + "bank was still consulted.")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSoft)
                    Text(job.patternsConsulted == 0
                         ? "Pattern bank consulted first: nothing banked "
                            + "matched this one."
                         : "Pattern bank consulted first: \(job.patternsConsulted) "
                            + "banked pattern(s) matched.")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSoft)
                    partsSection(job)
                    // Job Pricing is a Pro extra (Daniel's
                    // decision, 2026-11-26): the pricing card
                    // lives behind Pro — off Pro, the job shows
                    // a locked note instead of the tools.
                    if proStore.isProOn {
                        pricingSection(job)
                    } else {
                        pricingLockedSection
                    }
                    verdictSection(job)
                    mergeSection(job)
                    if let errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(Theme.warnAmber)
                    }
                }
                .padding()
            } else {
                Text("That case isn't on this phone anymore.")
                    .foregroundStyle(Theme.inkSoft)
                    .padding()
            }
        }
        .background(Theme.cream)
        .navigationTitle("Job")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showMergeSheet) {
            if let job {
                MergeJobsSheet(keeper: job)
                    .environmentObject(jobStore)
            }
        }
    }

    /// Merge jobs (Field Find 25, Daniel, 2026-11-26):
    /// the same repair split across cases — parts on one,
    /// the updated scan on another — folds into THIS case,
    /// the one the mechanic is standing on. This case keeps
    /// its number; the folded jobs' threads, parts, and
    /// stamps join it, and the folded jobs leave the list.
    private func mergeSection(_ job: JobCase) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Merge jobs")
                .font(.headline)
                .foregroundStyle(Theme.steel)
            Text("Same repair, more than one case? Merge the "
                 + "other jobs into this one — their "
                 + "conversations, parts, and scans join this "
                 + "case, and this case keeps its number. "
                 + "Nothing gets re-typed.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            Button {
                showMergeSheet = true
            } label: {
                Label("Merge another job into this one",
                      systemImage: "arrow.triangle.merge")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            .disabled(jobStore.jobs.count < 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.steel)
            Text(text)
                .font(.body)
                .foregroundStyle(Theme.steel)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// The answer, rendered the way the answer card renders
    /// it — Torque writes markdown, and plain Text here used
    /// to show the raw ** and ### (spotted in Daniel's own
    /// screen recording, 2026-11-25, alongside Field Find 18).
    private func answerSection(_ job: JobCase) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("The answer")
                .font(.headline)
                .foregroundStyle(Theme.steel)
            MarkdownReply(text: job.reply)
                .font(.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// Photos Torque filed into this case from another
    /// chat (build 27, Brain Code §14 — FF35): the plate
    /// he was handed in an Info chat, living here on the
    /// case where it belongs.
    private func filedPhotosSection(_ job: JobCase) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Filed into this case")
                .font(.headline)
                .foregroundStyle(Theme.steel)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(job.filedPhotos.enumerated()),
                            id: \.offset) { _, data in
                        if let ui = UIImage(data: data) {
                            Image(uiImage: ui)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 120, height: 120)
                                .clipShape(RoundedRectangle(
                                    cornerRadius: 10))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Job chat (Field Find 18)

    /// Keep talking to Torque about THIS job. Every send
    /// carries the case id, the machine, the original
    /// question, and the last answer as context — the
    /// middleman has no thread memory of its own, so the
    /// context rides in the ask, exactly like the answer
    /// card's follow-up box. Photos attach the same way:
    /// Torque asked for a picture you didn't have yet, you
    /// come back to the job and send it here.
    @ViewBuilder
    private func chatSection(_ job: JobCase) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Talk to Torque about this job")
                .font(.headline)
                .foregroundStyle(Theme.steel)
            Text("Torque asked for a photo and you didn't have "
                 + "it yet? Send it here — it lands on this "
                 + "same case.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            // Field Find 20: the thread shown here is the
            // job's SAVED conversation (every surface's
            // turns, in order) — not this screen's memory.
            ForEach(Array(job.thread.enumerated()), id: \.offset) { _, turn in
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
            if !chatPhotos.isEmpty { chatStagingBar }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask about this job, or send the photo…",
                          text: $chatText, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .toolbar {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") { dismissKeyboard() }
                        }
                    }
                Button {
                    chatPhotoChoice = true
                } label: {
                    Image(systemName: "camera.fill")
                        .font(.title3)
                }
                .disabled(chatBusy
                          || chatPhotos.count >= Config.maxPhotos)
                Button {
                    sendChat(job)
                } label: {
                    if chatBusy {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                }
                .disabled(chatBusy
                          || (chatText.trimmingCharacters(
                                in: .whitespacesAndNewlines).isEmpty
                              && chatPhotos.isEmpty
                              && chatRecorder.recordedAudio == nil))
            }
            if chatRecorder.isRecording {
                Button(role: .destructive) {
                    chatRecorder.stop()
                } label: {
                    Label("Stop — \(Int(chatRecorder.elapsed))s",
                          systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else if chatRecorder.recordedAudio != nil {
                HStack(spacing: 10) {
                    Label("Voice note attached — it'll ride "
                          + "with your message",
                          systemImage: "waveform.circle.fill")
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.fixedGreen)
                    Spacer()
                    Button("Clear") { chatRecorder.clear() }
                        .font(.footnote)
                }
            } else {
                Button {
                    chatRecorder.start()
                } label: {
                    Label("Record a voice note — no typing",
                          systemImage: "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
                .disabled(chatBusy)
            }
            if let voiceError = chatRecorder.errorText {
                Text(voiceError)
                    .font(.caption)
                    .foregroundStyle(Theme.warnAmber)
            }
            if let chatError {
                Text(chatError)
                    .font(.caption)
                    .foregroundStyle(Theme.warnAmber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .confirmationDialog("Add photos",
                            isPresented: $chatPhotoChoice) {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Take Photo") { chatShowCamera = true }
            }
            Button("Choose from Library") { chatShowLibrary = true }
            Button("Cancel", role: .cancel) {}
        }
        .photosPicker(isPresented: $chatShowLibrary,
                      selection: $chatLibrarySelection,
                      maxSelectionCount: Config.maxPhotos,
                      matching: .images,
                      photoLibrary: .shared())
        .onChange(of: chatLibrarySelection) { _, items in
            Task { await stageChatLibraryItems(items) }
        }
        .fullScreenCover(isPresented: $chatShowCamera) {
            CameraPicker { image in
                stageChatCameraImage(image)
            }
            .ignoresSafeArea()
        }
    }

    private var chatStagingBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(chatPhotos) { photo in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: photo.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Button {
                            chatPhotos.removeAll { $0.id == photo.id }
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

    private func sendChat(_ job: JobCase) {
        let asked = chatText.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let photos = chatPhotos
        let audio = chatRecorder.recordedAudio
        guard !asked.isEmpty || !photos.isEmpty
                || audio != nil else { return }
        chatBusy = true
        chatError = nil
        let lastReply = job.thread.last?.reply ?? job.reply
        let excerpt = String(lastReply.prefix(1200))
        var followUp = asked
        if followUp.isEmpty, audio != nil {
            followUp = "I recorded a voice note instead of "
                + "typing — listen to it and answer what "
                + "I'm asking."
        }
        var text = "Follow-up on the same job (case \(job.id)) — "
            + "\(job.machineLabel). The original question was: "
            + "\"\(job.question)\" Your last answer was:\n\n"
            + "\"\(excerpt)\"\n\nThe follow-up: " + followUp
        if !photos.isEmpty {
            text += "\n\n(\(photos.count) photo(s) attached — "
                + "look at them; they are part of this follow-up.)"
        }
        if audio != nil, !asked.isEmpty {
            text += "\n\n(A voice note is attached too — listen "
                + "to it; it's part of this follow-up.)"
        }
        var label = asked
        if label.isEmpty {
            var bits: [String] = []
            if audio != nil { bits.append("voice note") }
            if !photos.isEmpty {
                bits.append("\(photos.count) photo(s)")
            }
            label = "(sent \(bits.joined(separator: " + ")))"
        } else if audio != nil {
            label += " (with a voice note)"
        }
        Task {
            do {
                let result = try await api.ask(
                    text: text, machine: job.machine,
                    symptom: "follow-up",
                    photos: photos.map(\.jpeg), audio: audio,
                    obd: nil)
                // Field Find 20: the turn saves onto the
                // job itself — leave and come back, it's
                // still here.
                jobStore.appendTurn(caseId: job.id,
                                    question: label,
                                    reply: result.reply)
                chatText = ""
                chatPhotos = []
                chatRecorder.clear()
            } catch {
                chatError = "That message didn't go through — "
                    + "check your connection and tap again."
            }
            chatBusy = false
        }
    }

    private func stageChatLibraryItems(
        _ items: [PhotosPickerItem]) async {
        for item in items {
            if let raw = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: raw),
               let jpeg = PhotoPrep.jpegForUpload(image),
               chatPhotos.count < Config.maxPhotos {
                chatPhotos.append(StagedPhoto(jpeg: jpeg,
                                              image: image))
            }
        }
        chatLibrarySelection = []
    }

    private func stageChatCameraImage(_ image: UIImage) {
        if let jpeg = PhotoPrep.jpegForUpload(image),
           chatPhotos.count < Config.maxPhotos {
            chatPhotos.append(StagedPhoto(jpeg: jpeg, image: image))
        }
    }

    @ViewBuilder
    // MARK: Job Pricing

    private var laborValue: Double? {
        Double(laborText.trimmingCharacters(in: .whitespaces))
    }

    private var markupValue: Double? {
        Double(markupText.trimmingCharacters(in: .whitespaces))
    }

    /// What the customer pays for the parts: cost marked up
    /// by the mechanic's own percentage (blank markup = cost
    /// as-is; the field is his call, never the app's).
    /// Each part's billed price is rounded to the cent FIRST
    /// and the total is the sum of those rounded lines — so
    /// the total always matches the printed lines AND the
    /// Stripe charge to the penny (build 20's first live
    /// invoice showed $419.87 in-app vs $419.89 at Stripe:
    /// four parts had rounded up a cent or two each).
    private func customerPartsPrice(_ job: JobCase) -> Double? {
        let priced = job.parts.filter { $0.unitPrice != nil }
        guard !priced.isEmpty else { return nil }
        let factor = 1 + (markupValue ?? 0) / 100
        return priced.reduce(0) { sum, part in
            let billed = (part.unitPrice! * factor * 100).rounded() / 100
            return sum + billed * Double(part.quantity)
        }
    }

    /// What a job shows instead of the pricing tools while
    /// Pro is off (Daniel, 2026-11-26: "The pricing needs to
    /// be in the pro section only. That will be the extra
    /// paid add on feature.").
    private var pricingLockedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Job pricing", systemImage: "crown.fill")
                .font(.headline)
                .foregroundStyle(Theme.steel)
            Text("Pricing is a Pro extra — markups, labor, "
                 + "totals, and the invoice live there. Turn "
                 + "on Pro in the Pro tab and this card opens "
                 + "right here on the job.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// Job Pricing (Daniel, 2026-11-22): the card adds up
    /// his charge plus the parts cost, with a markup option
    /// on the parts. Every field starts BLANK — the app
    /// shows a SUGGESTED charge, the mechanic types his own
    /// numbers. Estimates pull live part pricing through the
    /// brain; the invoice builds right here, copy-paste
    /// ready for his own invoice or usable as-is.
    private func pricingSection(_ job: JobCase) -> some View {
        let cost = partsTotal(job.parts)
        let customerParts = customerPartsPrice(job)
        let total: Double? = (customerParts != nil || laborValue != nil)
            ? (customerParts ?? 0) + (laborValue ?? 0) : nil
        // The suggestion: parts at a standard 40% shop markup
        // plus his labor as typed. A suggestion only — the
        // fields above stay blank until he fills them.
        let suggestedParts = cost.map { $0 * 1.40 }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Job pricing")
                .font(.headline)
                .foregroundStyle(Theme.steel)
            pricingRow("Parts cost (your cost)",
                       cost.map { String(format: "$%.2f", $0) }
                        ?? "Add prices on the parts above")
            HStack {
                Text("Parts markup %")
                    .font(.subheadline)
                    .foregroundStyle(Theme.steel)
                Spacer()
                TextField("blank", text: $markupText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .textFieldStyle(.roundedBorder)
            }
            pricingRow("Parts at your markup",
                       customerParts.map { String(format: "$%.2f", $0) }
                        ?? "—")
            HStack {
                Text("Your labor charge $")
                    .font(.subheadline)
                    .foregroundStyle(Theme.steel)
                Spacer()
                TextField("blank", text: $laborText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .textFieldStyle(.roundedBorder)
            }
            if let suggestedParts {
                Text("Suggested charge: "
                     + String(format: "$%.2f", suggestedParts)
                     + " for the parts (standard 40% markup)"
                     + (laborValue != nil
                        ? String(format: " + your $%.2f labor = $%.2f",
                                 laborValue!,
                                 suggestedParts + laborValue!)
                        : " — plus your labor. The fields stay "
                          + "blank; the suggestion is just a "
                          + "yardstick."))
                    .font(.footnote.bold())
                    .foregroundStyle(Theme.accent)
            }
            if let total {
                Text(String(format: "Job total: $%.2f", total))
                    .font(.headline)
                    .foregroundStyle(Theme.steel)
            }
            Divider()
            if estimateBusy {
                ProgressView("Pulling live part prices for the estimate…")
            } else {
                Button {
                    pullEstimate(job)
                } label: {
                    Label("Estimate — pull live part prices",
                          systemImage: "dollarsign.magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
                .disabled(job.parts.isEmpty)
            }
            if let estimateError {
                Text(estimateError)
                    .font(.caption)
                    .foregroundStyle(Theme.warnAmber)
            }
            if let estimateText {
                Text(estimateText)
                    .font(.footnote)
                    .foregroundStyle(Theme.steel)
                    .textSelection(.enabled)
                Text("Live prices move — type the prices you're "
                     + "billing into the parts above; your numbers "
                     + "are the invoice's numbers.")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
            }
            Button {
                showInvoice.toggle()
            } label: {
                Label(showInvoice ? "Hide the invoice"
                                  : "Make the invoice",
                      systemImage: "doc.text")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            if showInvoice {
                let invoice = invoiceText(job)
                Text(invoice)
                    .font(.footnote.monospaced())
                    .foregroundStyle(Theme.steel)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Theme.cream)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = invoice
                        invoiceCopied = true
                    } label: {
                        Label(invoiceCopied ? "Copied ✓"
                                            : "Copy the invoice",
                              systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    ShareLink(item: invoice) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Divider()
                if stripeBusy {
                    ProgressView("Creating the payable invoice…")
                } else if let stripeInvoice,
                          let urlText = stripeInvoice.hostedInvoiceURL,
                          let url = URL(string: urlText) {
                    Label("Payable invoice "
                          + "\(stripeInvoice.number ?? "") is live",
                          systemImage: "checkmark.circle.fill")
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.fixedGreen)
                    HStack(spacing: 10) {
                        Link(destination: url) {
                            Label("Open it", systemImage: "safari")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        ShareLink(item: url) {
                            Label("Send to customer",
                                  systemImage: "paperplane")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    Text("A real invoice on your Stripe account — "
                         + "the customer pays it online and Stripe "
                         + "handles the rest.")
                        .font(.caption)
                        .foregroundStyle(Theme.inkSoft)
                } else {
                    Button {
                        createStripeInvoice(job)
                    } label: {
                        Label("Create payable invoice",
                              systemImage: "link.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(stripeItems(job).isEmpty)
                    Text("Turns the numbers above into a real Stripe "
                         + "invoice with a pay-online link you can "
                         + "send the customer.")
                        .font(.caption)
                        .foregroundStyle(Theme.inkSoft)
                }
                if let stripeError {
                    Text(stripeError)
                        .font(.caption)
                        .foregroundStyle(Theme.warnAmber)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear {
            if !pricingLoaded {
                laborText = job.laborCharge.map {
                    String(format: "%.2f", $0) } ?? ""
                markupText = job.partsMarkupPercent.map {
                    String(format: "%.0f", $0) } ?? ""
                pricingLoaded = true
            }
        }
        .onChange(of: laborText) { _, _ in savePricing(job) }
        .onChange(of: markupText) { _, _ in savePricing(job) }
    }

    private func pricingRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Theme.steel)
            Spacer()
            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(Theme.steel)
        }
    }

    private func savePricing(_ job: JobCase) {
        guard pricingLoaded else { return }
        jobStore.setPricing(caseId: job.id, laborCharge: laborValue,
                            partsMarkupPercent: markupValue)
    }

    /// The estimate dig: one brain call pricing the whole
    /// parts list at current prices (the same §5 shelf
    /// knowledge the part offer uses), rendered on the card.
    private func pullEstimate(_ job: JobCase) {
        estimateBusy = true
        estimateError = nil
        let list = job.parts.map { part in
            var line = "- \(part.name)"
            if let number = part.partNumber, !number.isEmpty {
                line += " (part # \(number))"
            }
            if part.quantity != 1 {
                line += " × \(part.quantity)"
            }
            return line
        }.joined(separator: "\n")
        let text = "Estimate pricing for a job on \(job.machineLabel). "
            + "Parts list:\n\(list)\n\nFor EACH part give the current "
            + "typical price (part only, USD) and where that price "
            + "comes from (dealer, O'Reilly, AutoZone, NAPA, Advance, "
            + "or online), then a parts subtotal for the quantities "
            + "listed. These prices feed a customer estimate, so use "
            + "real current shelf prices where you know them and say "
            + "plainly when a price is a range or uncertain — never "
            + "invent a precise price you don't have."
        Task {
            do {
                let result = try await api.ask(text: text,
                                               machine: job.machine,
                                               symptom: "estimate",
                                               photos: [], obd: nil)
                estimateText = result.reply
            } catch {
                estimateError = "The estimate dig didn't go through — "
                    + "check your connection and tap again."
            }
            estimateBusy = false
        }
    }

    /// The invoice, built from HIS numbers: parts at his
    /// markup, his labor, the total. Plain text on purpose —
    /// it pastes clean into his own invoice system, or it
    /// stands as the invoice itself.
    private func invoiceText(_ job: JobCase) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        var lines: [String] = []
        lines.append("INVOICE — AnyMech job")
        lines.append("Date: \(formatter.string(from: job.date))")
        lines.append("Machine: \(job.machineLabel)")
        lines.append("Case: \(job.id)")
        lines.append("")
        lines.append("Work: \(job.question)")
        lines.append("")
        if job.parts.isEmpty {
            lines.append("Parts: none logged")
        } else {
            lines.append("Parts:")
            for part in job.parts {
                var line = "  \(part.name)"
                if let number = part.partNumber, !number.isEmpty {
                    line += " (#\(number))"
                }
                if let price = part.unitPrice {
                    let billed = price * (1 + (markupValue ?? 0) / 100)
                    line += String(format: " × %d @ $%.2f = $%.2f",
                                   part.quantity, billed,
                                   billed * Double(part.quantity))
                } else {
                    line += " × \(part.quantity) — price not set"
                }
                lines.append(line)
            }
            if let customerParts = customerPartsPrice(job) {
                lines.append(String(format: "Parts total: $%.2f",
                                    customerParts))
            }
        }
        if let labor = laborValue {
            lines.append(String(format: "Labor: $%.2f", labor))
        }
        let total = (customerPartsPrice(job) ?? 0) + (laborValue ?? 0)
        if customerPartsPrice(job) != nil || laborValue != nil {
            lines.append(String(format: "TOTAL: $%.2f", total))
        }
        return lines.joined(separator: "\n")
    }

    /// The priced lines of this job in Stripe shape: parts
    /// at the CUSTOMER price (his markup folded in — his
    /// cost and markup never leave the phone as separate
    /// numbers), plus his labor as one line.
    private func stripeItems(_ job: JobCase) -> [MechInvoiceItem] {
        var items: [MechInvoiceItem] = []
        for part in job.parts {
            guard let price = part.unitPrice else { continue }
            let billed = price * (1 + (markupValue ?? 0) / 100)
            var desc = part.name
            if let number = part.partNumber, !number.isEmpty {
                desc += " (#\(number))"
            }
            items.append(MechInvoiceItem(
                description: desc, quantity: part.quantity,
                unitAmountCents: Int((billed * 100).rounded())))
        }
        if let labor = laborValue, labor > 0 {
            items.append(MechInvoiceItem(
                description: "Labor", quantity: 1,
                unitAmountCents: Int((labor * 100).rounded())))
        }
        return items
    }

    /// Build 20: fire the priced job at the middleman,
    /// which mints the real Stripe invoice server-side.
    private func createStripeInvoice(_ job: JobCase) {
        let items = stripeItems(job)
        guard !items.isEmpty else { return }
        stripeBusy = true
        stripeError = nil
        let desc = "AnyMech job — \(job.machineLabel)"
        Task {
            do {
                stripeInvoice = try await api.createInvoice(
                    items: items, description: desc, caseId: job.id,
                    token: accountStore.token)
            } catch let error as APIError {
                // Build 21: show the server's real words (the
                // build-20 generic line hid Stripe's actual
                // reason — the no-email lesson, 2026-11-27).
                stripeError = error.errorDescription
            } catch {
                stripeError = "The invoice didn't go through — "
                    + "check your connection and tap again."
            }
            stripeBusy = false
        }
    }

    private func verdictSection(_ job: JobCase) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if job.outcome != nil {
                Label("Verdict on record: \(job.outcomeLabel). "
                      + "The loop has this one.",
                      systemImage: "checkmark.circle.fill")
                    .font(.footnote.bold())
                    .foregroundStyle(Theme.fixedGreen)
            } else {
                Text("How did this one end? The loop is waiting on it.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                HStack(spacing: 10) {
                    Button {
                        post(.fixed, caseId: job.id)
                    } label: {
                        Label("That fixed it",
                              systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.fixedGreen)
                    Button {
                        post(.notFixed, caseId: job.id)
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
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func post(_ verdict: MechOutcome, caseId: String) {
        isPosting = true
        errorText = nil
        // The parts log as it stands at verdict time rides
        // into the loop with the outcome — that's the record
        // the next same job will recall.
        let parts = jobStore.job(caseId: caseId)?.parts ?? []
        Task {
            do {
                _ = try await api.outcome(
                    caseId: caseId, outcome: verdict,
                    parts: parts.isEmpty ? nil : parts)
                jobStore.recordOutcome(caseId: caseId, outcome: verdict)
            } catch {
                errorText = "The verdict didn't reach the middleman — "
                    + "check it's running and tap again."
            }
            isPosting = false
        }
    }

    // MARK: Parts log

    private func partsSection(_ job: JobCase) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Parts installed")
                    .font(.headline)
                    .foregroundStyle(Theme.steel)
                Spacer()
                if !job.parts.isEmpty {
                    Text("\(job.parts.count)")
                        .font(.caption.bold())
                        .foregroundStyle(Theme.inkSoft)
                }
            }
            if job.parts.isEmpty {
                Text("No parts logged yet. Add them as you install "
                     + "them — the extras you find mid-job too. When "
                     + "you post your verdict, this log rides into "
                     + "the learning loop with it.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
            } else {
                ForEach(job.parts) { part in
                    Button {
                        partDraft = PartDraft(
                            existingId: part.id, name: part.name,
                            partNumber: part.partNumber ?? "",
                            note: part.note ?? "",
                            quantity: part.quantity,
                            priceText: part.unitPrice.map {
                                String(format: "%.2f", $0)
                            } ?? "",
                            source: part.source ?? "")
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(part.name)
                                .font(.subheadline.bold())
                                .foregroundStyle(Theme.steel)
                            if let num = part.partNumber, !num.isEmpty {
                                Text(num)
                                    .font(.caption)
                                    .foregroundStyle(Theme.inkSoft)
                            }
                            let meta = partMeta(part)
                            if !meta.isEmpty {
                                Text(meta)
                                    .font(.caption)
                                    .foregroundStyle(Theme.inkSoft)
                            }
                            if let note = part.note, !note.isEmpty {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(Theme.inkSoft)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    if part.id != job.parts.last?.id {
                        Divider()
                    }
                }
                if let total = partsTotal(job.parts) {
                    Text(String(format: "Parts total: $%.2f", total))
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.steel)
                        .padding(.top, 2)
                }
            }
            Button {
                partDraft = PartDraft(
                    source: dealerStore.profile.isSet
                        ? dealerStore.profile.name : "")
            } label: {
                Label("Add a part", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .sheet(item: $partDraft) { draft in
            PartEditorSheet(draft: draft) { saved in
                savePart(saved, for: job)
            } onDelete: { partId in
                deletePart(partId, for: job)
            }
        }
    }

    /// The work-order line under a part: qty, price, source —
    /// only the bits that are actually on the part.
    private func partMeta(_ part: InstalledPart) -> String {
        var bits: [String] = []
        if part.quantity != 1 {
            bits.append("Qty \(part.quantity)")
        }
        if let price = part.unitPrice {
            bits.append(String(format: "$%.2f ea", price))
            if part.quantity != 1, let total = part.lineTotal {
                bits.append(String(format: "= $%.2f", total))
            }
        }
        if let source = part.source, !source.isEmpty {
            bits.append(source)
        }
        return bits.joined(separator: " · ")
    }

    private func partsTotal(_ parts: [InstalledPart]) -> Double? {
        let totals = parts.compactMap(\.lineTotal)
        return totals.isEmpty ? nil : totals.reduce(0, +)
    }

    private func savePart(_ draft: PartDraft, for job: JobCase) {
        func clean(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        var parts = job.parts
        let existing = parts.first(where: { $0.id == draft.existingId })
        let part = InstalledPart(
            id: draft.existingId ?? UUID().uuidString,
            name: clean(draft.name) ?? draft.name,
            partNumber: clean(draft.partNumber),
            note: clean(draft.note),
            addedAt: existing?.addedAt ?? Date(),
            quantity: max(1, draft.quantity),
            unitPrice: Double(draft.priceText.trimmingCharacters(
                in: .whitespacesAndNewlines)),
            source: clean(draft.source))
        if let idx = parts.firstIndex(where: { $0.id == part.id }) {
            parts[idx] = part
        } else {
            parts.append(part)
        }
        jobStore.setParts(caseId: job.id, parts: parts)
    }

    private func deletePart(_ partId: String, for job: JobCase) {
        jobStore.setParts(caseId: job.id,
                          parts: job.parts.filter { $0.id != partId })
    }
}

/// The add/edit sheet's working copy. `existingId` nil = a
/// new part; set = editing that part (Remove shows too).
struct PartDraft: Identifiable {
    var id: String = UUID().uuidString
    var existingId: String?
    var name: String = ""
    var partNumber: String = ""
    var note: String = ""
    var quantity: Int = 1
    var priceText: String = ""
    var source: String = ""
}

/// Add or edit one installed part. Name is the only required
/// field — the number, price, and note are there when the
/// job allows. With a dealer on file and a part number in
/// hand, the dealer's catalog is one tap away (their site
/// opens with the number copied, ready to paste).
struct PartEditorSheet: View {
    @EnvironmentObject private var proStore: ProStore
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var dealerStore: DealerStore
    @Environment(\.openURL) private var openURL
    @State private var name: String
    @State private var partNumber: String
    @State private var note: String
    @State private var quantity: Int
    @State private var priceText: String
    @State private var source: String
    private let existingId: String?
    private let onSave: (PartDraft) -> Void
    private let onDelete: (String) -> Void

    init(draft: PartDraft,
         onSave: @escaping (PartDraft) -> Void,
         onDelete: @escaping (String) -> Void) {
        _name = State(initialValue: draft.name)
        _partNumber = State(initialValue: draft.partNumber)
        _note = State(initialValue: draft.note)
        _quantity = State(initialValue: draft.quantity)
        _priceText = State(initialValue: draft.priceText)
        _source = State(initialValue: draft.source)
        existingId = draft.existingId
        self.onSave = onSave
        self.onDelete = onDelete
    }

    private var dealerURL: URL? {
        let raw = dealerStore.profile.website
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let withScheme = raw.hasPrefix("http") ? raw : "https://" + raw
        return URL(string: withScheme)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Part — MAF sensor, cabin filter…", text: $name)
                    .textFieldStyle(.roundedBorder)
                TextField("Part number (optional)", text: $partNumber)
                    .textFieldStyle(.roundedBorder)
                Stepper("Qty: \(quantity)", value: $quantity, in: 1...999)
                TextField("Price each (optional)", text: $priceText)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.decimalPad)
                TextField("From (optional) — dealer or store", text: $source)
                    .textFieldStyle(.roundedBorder)
                TextField("Note (optional) — extra find, broke a clip…",
                          text: $note)
                    .textFieldStyle(.roundedBorder)
                if proStore.isProOn, dealerStore.profile.isSet,
                   let url = dealerURL,
                   !partNumber.trimmingCharacters(
                       in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        UIPasteboard.general.string = partNumber
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        openURL(url)
                    } label: {
                        Label("Open \(dealerStore.profile.name) catalog — "
                              + "number copied, paste it in their search",
                              systemImage: "cart.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                    .padding(.top, 4)
                }
                if let existingId {
                    Button(role: .destructive) {
                        onDelete(existingId)
                        dismiss()
                    } label: {
                        Label("Remove this part", systemImage: "trash")
                    }
                    .padding(.top, 6)
                }
                Spacer()
            }
            .padding()
            .background(Theme.cream)
            .navigationTitle(existingId == nil ? "Add a part" : "Edit part")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(PartDraft(existingId: existingId, name: name,
                                         partNumber: partNumber, note: note,
                                         quantity: quantity,
                                         priceText: priceText,
                                         source: source))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(
                        in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                }
            }
        }
    }
}

/// The mechanic's dealer profile: name, catalog website,
/// phone. Saved on the phone; every job's parts point here.
struct DealerEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var dealerStore: DealerStore
    @State private var name = ""
    @State private var website = ""
    @State private var phone = ""
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("Your parts dealer — the shelf you actually "
                     + "buy from. Parts on a job can point at them, "
                     + "and their catalog opens from any part with "
                     + "the number ready to paste.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                TextField("Dealer — NAPA on Hwy 18, Worldpac…", text: $name)
                    .textFieldStyle(.roundedBorder)
                TextField("Catalog website (optional)", text: $website)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Phone (optional)", text: $phone)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.phonePad)
                if dealerStore.profile.isSet {
                    Button(role: .destructive) {
                        dealerStore.save(DealerProfile())
                        dismiss()
                    } label: {
                        Label("Remove dealer", systemImage: "trash")
                    }
                    .padding(.top, 6)
                }
                Spacer()
            }
            .padding()
            .background(Theme.cream)
            .navigationTitle("My parts dealer")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if !loaded {
                    name = dealerStore.profile.name
                    website = dealerStore.profile.website
                    phone = dealerStore.profile.phone
                    loaded = true
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        dealerStore.save(DealerProfile(
                            name: name.trimmingCharacters(
                                in: .whitespacesAndNewlines),
                            website: website.trimmingCharacters(
                                in: .whitespacesAndNewlines),
                            phone: phone.trimmingCharacters(
                                in: .whitespacesAndNewlines)))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(
                        in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                }
            }
        }
    }
}

/// The merge picker (Field Find 25): every other job on
/// the phone, multi-select, folded into the keeper the
/// mechanic opened. Jobs carrying the same VIN as the
/// keeper wear a badge — those are the natural folds —
/// but any job can be picked; the mechanic points the
/// merge, the app does the carrying.
struct MergeJobsSheet: View {
    let keeper: JobCase
    @EnvironmentObject private var jobStore: JobStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var confirmMerge = false

    private var candidates: [JobCase] {
        jobStore.jobs
            .filter { $0.id != keeper.id }
            .sorted { $0.date > $1.date }
    }

    private func sameVin(_ job: JobCase) -> Bool {
        let a = (keeper.machine?.vin ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let b = (job.machine?.vin ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !a.isEmpty && a == b
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(candidates) { job in
                        Button {
                            if selected.contains(job.id) {
                                selected.remove(job.id)
                            } else {
                                selected.insert(job.id)
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: selected.contains(job.id)
                                      ? "checkmark.circle.fill"
                                      : "circle")
                                    .foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(job.machineLabel)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(Theme.steel)
                                        if sameVin(job) {
                                            Text("SAME VIN")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Theme.fixedGreen)
                                                .foregroundStyle(.white)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text(job.question)
                                        .font(.footnote)
                                        .foregroundStyle(Theme.inkSoft)
                                        .lineLimit(2)
                                    Text(job.date, style: .date)
                                        .font(.caption2)
                                        .foregroundStyle(Theme.inkSoft)
                                    if !job.parts.isEmpty {
                                        Text("\(job.parts.count) part(s) on this job")
                                            .font(.caption2)
                                            .foregroundStyle(Theme.fixedGreen)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Jobs to merge into \(keeper.machineLabel)")
                } footer: {
                    Text("The picked jobs fold into case \(keeper.id) — "
                         + "their conversations, parts, and scans join "
                         + "it, and they leave the list. This case keeps "
                         + "its number.")
                }
            }
            .navigationTitle("Merge jobs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge \(selected.count)") {
                        confirmMerge = true
                    }
                    .disabled(selected.isEmpty)
                    .bold()
                }
            }
            .alert("Merge \(selected.count) job(s) into this case?",
                   isPresented: $confirmMerge) {
                Button("Merge", role: .destructive) {
                    jobStore.merge(sourceIds: Array(selected),
                                   into: keeper.id)
                    dismiss()
                }
                Button("Not yet", role: .cancel) {}
            } message: {
                Text("The picked jobs fold into case \(keeper.id) and "
                     + "leave the list. Their parts and conversations "
                     + "come with them — nothing is re-typed.")
            }
        }
    }
}
