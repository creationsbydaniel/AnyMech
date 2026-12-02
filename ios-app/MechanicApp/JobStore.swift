import CryptoKit
import Foundation

/// The phone's own memory of this session's cases — the
/// in-app half of the learning loop. Every ask lands here
/// with its server case_id; when the user taps "That fixed
/// it" or "Didn't fix it", the verdict posts to the server
/// AND updates the record here, so My Jobs always shows which
/// cases still owe the loop an answer.
///
/// Persisted in UserDefaults (small, local, no account) so
/// the list survives the app closing mid-job — a fix often
/// gets its verdict hours after the ask.
@MainActor
final class JobStore: ObservableObject {
    @Published private(set) var jobs: [JobCase] = []

    private let storageKey = "mechanicapp.jobs.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([JobCase].self, from: data) {
            jobs = saved
        }
    }

    /// Newest first — the job you're standing in front of is
    /// the one at the top.
    func add(_ job: JobCase) {
        jobs.insert(job, at: 0)
        persist()
    }

    /// Replace a job's installed-parts log (add / edit /
    /// remove all funnel through here) and persist.
    func setParts(caseId: String, parts: [InstalledPart]) {
        guard let index = jobs.firstIndex(where: { $0.id == caseId }) else {
            return
        }
        jobs[index].parts = parts
        persist()
    }

    /// Save the job's pricing numbers (labor charge, parts
    /// markup) — the Job Pricing card writes here as the
    /// mechanic types; blanks stay nil.
    func setPricing(caseId: String, laborCharge: Double?,
                    partsMarkupPercent: Double?) {
        guard let index = jobs.firstIndex(where: { $0.id == caseId }) else {
            return
        }
        jobs[index].laborCharge = laborCharge
        jobs[index].partsMarkupPercent = partsMarkupPercent
        persist()
    }

    /// Attach photos Torque filed into this case from
    /// another chat (build 27, Brain Code §14 — FF35)
    /// and note the filing in the case's thread, so the
    /// case itself shows where the photo came from.
    func attachFiledPhotos(caseId: String, photos: [Data],
                           what: String) {
        guard let index = jobs.firstIndex(where: { $0.id == caseId }),
              !photos.isEmpty else {
            return
        }
        jobs[index].filedPhotos.append(contentsOf: photos)
        jobs[index].thread.append(JobTurn(
            question: "Filed from another chat",
            reply: "Torque filed \(what) into this case "
                + "(\(photos.count) photo"
                + (photos.count == 1 ? "" : "s") + ")."))
        persist()
    }

    func recordOutcome(caseId: String, outcome: MechOutcome) {
        guard let index = jobs.firstIndex(where: { $0.id == caseId }) else {
            return
        }
        jobs[index].outcome = outcome
        persist()
    }

    /// Save one turn of a job's extended conversation
    /// (Field Find 20) and persist — called the moment a
    /// follow-up lands, from whichever surface asked it
    /// (answer card, part dig, OBD chat, job chat), so
    /// the conversation is never only in a screen's
    /// memory. A case id with no saved job is a no-op.
    func appendTurn(caseId: String, question: String, reply: String) {
        guard let index = jobs.firstIndex(where: { $0.id == caseId }) else {
            return
        }
        jobs[index].thread.append(JobTurn(question: question,
                                          reply: reply))
        persist()
    }

    func job(caseId: String) -> JobCase? {
        jobs.first(where: { $0.id == caseId })
    }

    /// The open (no verdict yet) job already carrying
    /// this VIN, if one exists (Field Find 25): a re-scan
    /// of the same vehicle files into that case instead
    /// of spawning a duplicate. A case that already has
    /// its verdict is closed — a new problem on the same
    /// car starts a new case.
    func openJob(withVin vin: String) -> JobCase? {
        let target = vin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        return jobs.first {
            $0.outcome == nil
                && ($0.machine?.vin ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    == target
        }
    }

    /// Refresh a job's scan stamp after a re-scan filed
    /// into it (Field Find 25): the newest scan summary
    /// and code list win; the VIN is never overwritten
    /// with a blank.
    func refreshScan(caseId: String, machine: MachineInfo?,
                     codes: [String]) {
        guard let index = jobs.firstIndex(where: { $0.id == caseId })
        else { return }
        if let machine {
            if jobs[index].machine == nil {
                jobs[index].machine = machine
            } else {
                jobs[index].machine?.lastScan = machine.lastScan
                    ?? jobs[index].machine?.lastScan
                if (jobs[index].machine?.vin ?? "").isEmpty {
                    jobs[index].machine?.vin = machine.vin
                }
            }
        }
        jobs[index].obdCodes = codes
        persist()
    }

    /// Merge jobs into a keeper (Field Find 25, Daniel,
    /// 2026-11-26): the keeper keeps its case number and
    /// everything folds into it — each folded job's
    /// opening exchange and its whole thread join the
    /// keeper's thread in date order, its parts append
    /// to the keeper's list (nobody re-types parts), and
    /// its pricing, verdict, machine card, and scan
    /// stamps fill only the keeper's blanks. The folded
    /// jobs leave the list; their server cases remain
    /// scan records on the server. Daniel's Kicks pair —
    /// parts on one case, the updated scan on another —
    /// is why this exists: "a person would get frustrated
    /// if they had to do that every time."
    func merge(sourceIds: [String], into keeperId: String) {
        guard let kIdx = jobs.firstIndex(where: { $0.id == keeperId })
        else { return }
        let sources = jobs
            .filter { sourceIds.contains($0.id) && $0.id != keeperId }
            .sorted { $0.date < $1.date }
        guard !sources.isEmpty else { return }
        var keeper = jobs[kIdx]
        for src in sources {
            keeper.thread.append(JobTurn(
                question: "Merged in from case \(src.id) — \(src.question)",
                reply: src.reply))
            keeper.thread.append(contentsOf: src.thread)
            keeper.parts.append(contentsOf: src.parts)
            keeper.patternsConsulted += src.patternsConsulted
            if keeper.machine == nil {
                keeper.machine = src.machine
            } else if let sm = src.machine {
                if (keeper.machine?.vin ?? "").isEmpty {
                    keeper.machine?.vin = sm.vin
                }
                if keeper.machine?.lastScan == nil {
                    keeper.machine?.lastScan = sm.lastScan
                }
            }
            if keeper.obdCodes.isEmpty { keeper.obdCodes = src.obdCodes }
            if keeper.outcome == nil { keeper.outcome = src.outcome }
            if keeper.laborCharge == nil {
                keeper.laborCharge = src.laborCharge
            }
            if keeper.partsMarkupPercent == nil {
                keeper.partsMarkupPercent = src.partsMarkupPercent
            }
        }
        jobs[kIdx] = keeper
        jobs.removeAll { sourceIds.contains($0.id) && $0.id != keeperId }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(jobs) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

/// The mechanic's parts dealer, kept on the phone. One
/// profile for the shop: name, catalog website, phone.
@MainActor
final class DealerStore: ObservableObject {
    @Published var profile = DealerProfile()

    private let storageKey = "mechanicapp.dealer.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode(DealerProfile.self, from: data) {
            profile = saved
        }
    }

    func save(_ newProfile: DealerProfile) {
        profile = newProfile
        if let data = try? JSONEncoder().encode(newProfile) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

/// The signed-in account (the face of the app, Daniel,
/// 2026-11-22). The server holds the accounts; the phone
/// holds the session — email + token in UserDefaults, so
/// the door opens once and stays open until sign-out.
@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var email: String?

    private let emailKey = "mechanicapp.account.email"
    private let tokenKey = "mechanicapp.account.token"

    init() {
        email = UserDefaults.standard.string(forKey: emailKey)
    }

    var isSignedIn: Bool { email != nil }

    /// The session token, for server calls that need to know
    /// WHO is asking (Connect payment setup, invoice routing).
    var token: String? {
        UserDefaults.standard.string(forKey: tokenKey)
    }

    func signedIn(email: String, token: String) {
        self.email = email
        UserDefaults.standard.set(email, forKey: emailKey)
        UserDefaults.standard.set(token, forKey: tokenKey)
    }

    func signOut() {
        email = nil
        UserDefaults.standard.removeObject(forKey: emailKey)
        UserDefaults.standard.removeObject(forKey: tokenKey)
    }
}

/// AnyMech Pro — the add-on gate (Daniel, 2026-11-22):
/// Pro features don't show up for everyone. Buying Pro
/// brings an access code; entering it in the Pro tab
/// turns Pro on for this phone, and the phone remembers.
/// Codes verify on-device (payload + salted checksum) —
/// Daniel issues them when a customer pays. App Store
/// receipts replace the code when the store phase comes.
@MainActor
final class ProStore: ObservableObject {
    @Published private(set) var isProOn: Bool

    private let storageKey = "mechanicapp.pro.v1"

    init() {
        isProOn = UserDefaults.standard.bool(forKey: storageKey)
    }

    @discardableResult
    func turnOn(code: String) -> Bool {
        guard ProCode.isValid(code) else { return false }
        isProOn = true
        UserDefaults.standard.set(true, forKey: storageKey)
        return true
    }

    func turnOff() {
        isProOn = false
        UserDefaults.standard.set(false, forKey: storageKey)
    }
}

/// Pro access codes: 6 payload characters + 2 checksum
/// characters over a 31-character alphabet (no lookalike
/// characters — no 0/O, 1/I/L). The checksum is the first
/// two bytes of SHA-256(salt + payload), mod 31. The
/// generator Daniel hands codes out from runs the same
/// math (pro-codes file in the project folder).
enum ProCode {
    static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    private static let salt = "anymech-pro-v1"

    static func normalize(_ raw: String) -> String {
        raw.uppercased().filter { alphabet.contains($0) }
    }

    static func isValid(_ raw: String) -> Bool {
        let code = normalize(raw)
        guard code.count == 8 else { return false }
        let payload = String(code.prefix(6))
        return String(code.suffix(2)) == checksum(payload)
    }

    static func checksum(_ payload: String) -> String {
        let digest = SHA256.hash(data: Data((salt + payload).utf8))
        let bytes = Array(digest)
        return String([alphabet[Int(bytes[0]) % alphabet.count],
                       alphabet[Int(bytes[1]) % alphabet.count]])
    }
}
