import Foundation
import SwiftUI

// MARK: - Workshop Steel theme — DARK (Build 19)
// Daniel's call, 2026-11-26: "Do Dark Theme with White Font
// for this one." The light cream theme is retired: deep
// charcoal surfaces, cards a step lighter, WHITE primary
// font, soft light-gray secondary, and the workshop orange /
// wrench green / caution amber brightened to read on dark.
// Token names stay the same so every screen follows at once:
// `cream` is now the dark app background, `paper` the dark
// card, `steel` the white font.
enum Theme {
    static let cream = Color(red: 0.070, green: 0.080, blue: 0.095)      // dark background
    static let paper = Color(red: 0.135, green: 0.150, blue: 0.175)      // dark card
    static let accent = Color(red: 0.950, green: 0.450, blue: 0.140)     // workshop orange, lifted
    static let steel = Color(red: 1.000, green: 1.000, blue: 1.000)      // WHITE font
    static let inkSoft = Color(red: 0.720, green: 0.740, blue: 0.780)    // secondary text, light gray
    static let fixedGreen = Color(red: 0.320, green: 0.780, blue: 0.440) // confirmed fix, lifted
    static let warnAmber = Color(red: 0.960, green: 0.660, blue: 0.200)  // not fixed / caution, lifted
}

// MARK: - Wire models — POST /mech/ask
// Mirror mechanic_middleman.py EXACTLY (read from the server
// source, 2026-11-20). Extra keys in responses are ignored.

/// The machine block: the server builds its identity string
/// from make + model + engine/motor + series (learning_loop.
/// machine_signature). All fields optional — photo-first means
/// the picture is the door; typed machine info only helps.
struct MachineInfo: Codable {
    var year: String?
    var make: String?
    var model: String?
    var engine: String?
    var motor: String?
    var series: String?
    /// Field Find 24: the vehicle's VIN and a one-line
    /// summary of its latest OBD scan, when the job has
    /// them. They ride into every ask on the job so the
    /// brain remembers the car instead of asking for the
    /// VIN it already read.
    var vin: String? = nil
    var lastScan: String? = nil

    enum CodingKeys: String, CodingKey {
        case year, make, model, engine, motor, series, vin
        case lastScan = "last_scan"
    }

    /// Nil when every field is blank, so the request omits the
    /// machine block entirely rather than sending empty strings.
    static func from(year: String, make: String, model: String, engine: String) -> MachineInfo? {
        func clean(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let info = MachineInfo(year: clean(year), make: clean(make),
                               model: clean(model), engine: clean(engine),
                               motor: nil, series: nil)
        return (info.year == nil && info.make == nil && info.model == nil
                && info.engine == nil)
            ? nil : info
    }
}

/// One photo for /mech/ask: the server reads each entry's
/// `image_base64` and `mime` (default "image/jpeg").
struct MechPhoto: Codable {
    let imageBase64: String
    let mime: String

    enum CodingKeys: String, CodingKey {
        case imageBase64 = "image_base64"
        case mime
    }
}

/// One listen for /mech/ask: the Enhanced Hearing capture
/// (Brain Code §3). The middleman hands it to Ember as an
/// audio input part; only its presence lands in the case log,
/// never the sound itself.
struct MechAudio: Codable {
    let audioBase64: String
    let format: String

    enum CodingKeys: String, CodingKey {
        case audioBase64 = "audio_base64"
        case format
    }
}

/// The OBD payload that rides in /mech/ask's `obd` field and
/// lands in the case log verbatim: the codes, the live
/// readings, the inspection-readiness summary lines, and
/// which adapter read them.
struct OBDPayload: Codable {
    let codes: [String]
    let live: OBDLiveSnapshot?
    let adapter: String?
    let readiness: [String]?
}

struct OBDLiveSnapshot: Codable {
    let rpm: Int?
    let coolantC: Int?
    let speedKmh: Int?
    let voltage: Double?

    enum CodingKeys: String, CodingKey {
        case rpm
        case coolantC = "coolant_c"
        case speedKmh = "speed_kmh"
        case voltage
    }
}

/// POST /mech/ask request: {text, machine?, symptom?, photos?,
/// audio?, obd?}. The server also accepts manual_source,
/// crosses_offered and fix_attempted — the app doesn't send
/// those (noted in BUILD-NOTES).
/// Build 25 / FF34 (Daniel, 2026-11-29): `token` (the account
/// session) and `mode` ("job" / "info") ride along — the token
/// is how the server knows WHO is asking, so Torque's memory
/// of this user can ride into the answer; the mode is recorded
/// with the memory, never used to gate it. Remembering is not
/// gated on the ask being a Job.
struct MechAskRequest: Codable {
    let text: String
    let machine: MachineInfo?
    let symptom: String?
    let photos: [MechPhoto]?
    let audio: MechAudio?
    let obd: OBDPayload?
    var token: String? = nil
    var mode: String? = nil
    /// Build 27 / §14 (FF35): the filing targets Torque can
    /// see — this phone's job cases, by id + plain label —
    /// so when the user asks him to file a photo into a case,
    /// he can name the real case and the server can record
    /// the filing against it.
    var fileTargets: [MechFileTarget]? = nil

    enum CodingKeys: String, CodingKey {
        case text, machine, symptom, photos, audio, obd, token, mode
        case fileTargets = "file_targets"
    }
}

/// One filing target the app offers the brain: a job case
/// on this phone (id = the server case_id the job carries).
struct MechFileTarget: Codable {
    let id: String
    let label: String
}

/// One banked pattern, as the server returns it in
/// patterns_consulted and in the outcome response. The record
/// IS the confidence (§12): confirmations raise it, failures
/// lower it.
struct BankedPattern: Codable, Identifiable {
    let patternId: String?
    let machineSignature: String
    let symptomSignature: [String]?
    let symptomExample: String?
    let manualSource: String?
    let fix: String?
    let confirmations: Int
    let failures: Int
    let confidence: Double
    let matchScore: Double?

    var id: String { patternId ?? machineSignature }

    enum CodingKeys: String, CodingKey {
        case machineSignature = "machine_signature"
        case symptomSignature = "symptom_signature"
        case symptomExample = "symptom_example"
        case manualSource = "manual_source"
        case fix, confirmations, failures, confidence
        case patternId = "pattern_id"
        case matchScore = "match_score"
    }
}

/// The brain's usage block ({} while the transport is off).
struct MechUsage: Codable {
    let promptTokens: Int?
    let completionTokens: Int?
    let totalTokens: Int?

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }
}

/// A reference photo Torque asked the app to show (build 22,
/// Brain Code §3 — "photo-first in reverse"): a real photo of
/// the vehicle whose year/body is in question, with its source
/// credit. The customer taps "That's mine" or "Not mine," and
/// the answer rides back as a follow-up.
struct ReferencePhoto: Codable {
    let url: String
    let label: String
    let credit: String?
}

/// POST /mech/ask response: {reply, mode, case_id,
/// patterns_consulted, cost_usd, usage, reference_photo}.
/// `mode` is "online" with a live brain, "offline" for the
/// scaffold's answer.
struct MechAskResponse: Codable {
    let reply: String
    let mode: String
    let caseId: String
    let patternsConsulted: [BankedPattern]
    let costUSD: Double
    let usage: MechUsage?
    let referencePhoto: ReferencePhoto?
    /// Build 27 / §14: filings Torque made during this ask
    /// (he moved his own files). Optional — an older server
    /// simply doesn't send the key.
    let filings: [MechFiling]?

    enum CodingKeys: String, CodingKey {
        case reply, mode, usage, filings
        case caseId = "case_id"
        case patternsConsulted = "patterns_consulted"
        case costUSD = "cost_usd"
        case referencePhoto = "reference_photo"
    }
}

/// One filing the server recorded for an ask (Brain Code
/// §14): what was filed, and where it lives now. When the
/// target is one of this phone's job cases, the app
/// attaches the ask's photos to that job on its side —
/// the photo bytes live in the app; the server keeps
/// the record.
struct MechFiling: Codable {
    let what: String
    let targetType: String?
    let targetId: String
    let targetLabel: String
    let unresolved: Bool?

    enum CodingKeys: String, CodingKey {
        case what, unresolved
        case targetType = "target_type"
        case targetId = "target_id"
        case targetLabel = "target_label"
    }
}

// MARK: - Wire models — the Home shelf (build 27, 2026-12-01)

/// The plate facts on a Home item — read off the item's
/// sticker when it's logged, then pinned to every ask
/// about that item from then on.
struct MechHomeFacts: Codable {
    var make: String = ""
    var model: String = ""
    var serial: String = ""
    var notes: String = ""
}

/// One item on the Home shelf, as the server keeps it:
/// logged once (a photo of the item + a photo of its
/// sticker), tapped for help from then on.
struct MechHomeItem: Codable, Identifiable {
    let id: String
    let tab: String
    let name: String
    let facts: MechHomeFacts?
    let hasItemPhoto: Bool?
    let hasPlatePhoto: Bool?

    enum CodingKeys: String, CodingKey {
        case id, tab, name, facts
        case hasItemPhoto = "has_item_photo"
        case hasPlatePhoto = "has_plate_photo"
    }

    /// The machine card an ask about this item rides in
    /// with — the plate facts, pinned (FF30's rule, at
    /// home: the item is pinned forever).
    var machineInfo: MachineInfo {
        func clean(_ s: String?) -> String? {
            let t = (s ?? "").trimmingCharacters(
                in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        return MachineInfo(year: nil, make: clean(facts?.make),
                           model: clean(facts?.model),
                           engine: nil, motor: nil, series: nil)
    }
}

struct MechHomeListResponse: Codable {
    let ok: Bool
    let items: [MechHomeItem]
    let filings: [MechFiling]?
}

struct MechHomeAddRequest: Encodable {
    var token: String?
    var tab: String
    var name: String
    var facts: MechHomeFacts
    var itemPhoto: Bool
    var platePhoto: Bool

    enum CodingKeys: String, CodingKey {
        case token, tab, name, facts
        case itemPhoto = "item_photo"
        case platePhoto = "plate_photo"
    }
}

struct MechHomeAddResponse: Codable {
    let ok: Bool
    let item: MechHomeItem
}

// MARK: - Wire models — POST /mech/outcome

/// The loop's verdicts, exactly the server's words
/// (learning_loop.record_outcome). The app's two buttons use
/// "fixed" and "not_fixed".
enum MechOutcome: String, Codable {
    case fixed = "fixed"
    case notFixed = "not_fixed"
    case partial = "partial"
    case routed = "routed"
}

/// POST /mech/outcome request: {case_id, outcome, fix?,
/// notes?}. `fix` carries what actually worked when the user
/// knows it — that text is what the bank learns.
struct MechOutcomeRequest: Codable {
    let caseId: String
    let outcome: MechOutcome
    let fix: String?
    let notes: String?
    /// The job's installed-parts log at verdict time — the
    /// loop banks it with the pattern.
    let parts: [InstalledPart]?

    enum CodingKeys: String, CodingKey {
        case outcome, fix, notes, parts
        case caseId = "case_id"
    }
}

/// POST /mech/outcome response: {case_id, outcome, pattern}.
/// `pattern` is the banked pattern the outcome fed, or null
/// when the case couldn't birth one (the bank only births
/// patterns from a proven fix on an identified machine).
struct MechOutcomeResponse: Codable {
    let caseId: String
    let outcome: String
    let pattern: BankedPattern?

    enum CodingKeys: String, CodingKey {
        case outcome, pattern
        case caseId = "case_id"
    }
}

// MARK: - Wire models — GET /mech/patterns, GET /mech/meter

/// The learning loop's own counters, from learning_loop.stats().
struct LoopStats: Codable {
    let casesLogged: Int
    let outcomesRecorded: Int
    let patternsBanked: Int
    let totalConfirmations: Int
    let totalFailures: Int

    enum CodingKeys: String, CodingKey {
        case casesLogged = "cases_logged"
        case outcomesRecorded = "outcomes_recorded"
        case patternsBanked = "patterns_banked"
        case totalConfirmations = "total_confirmations"
        case totalFailures = "total_failures"
    }
}

/// GET /mech/patterns response: {patterns, stats} — the same
/// lookup /mech/ask performs before answering.
struct MechPatternsResponse: Codable {
    let patterns: [BankedPattern]
    let stats: LoopStats
}

/// GET /mech/meter response: {calls, total_cost_usd}.
struct MechMeterResponse: Codable {
    let calls: Int
    let totalCostUSD: Double

    enum CodingKeys: String, CodingKey {
        case calls
        case totalCostUSD = "total_cost_usd"
    }
}

/// Every middleman error body is {"error": "…"}.
struct MechErrorBody: Codable {
    let error: String
}

/// Sign-up / login exchange (the face of the app,
/// 2026-11-22): the server answers with the account's
/// email and a session token.
struct MechAccountRequest: Codable {
    let email: String
    let password: String
}

struct MechAccountResponse: Codable {
    let ok: Bool
    let email: String
    let token: String
}

// MARK: - Local job record (My Jobs)

/// One case as this phone remembers it: the ask, the answer,
/// and the verdict once the user reports it. The server's
/// case_id is the identity — the outcome posts against it.
/// One part installed on a job, logged by the customer or
/// mechanic while the job is being worked (Daniel, 2026-11-22):
/// the planned parts, and the extras found mid-install too.
/// Name is the only required field — a part number is gold
/// for the pattern bank but a job in the yard can't stop for it.
struct InstalledPart: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var partNumber: String?
    var note: String?
    var addedAt: Date = Date()
    /// Work-order line fields (Daniel, 2026-11-22): a job's
    /// parts log IS the work order — how many, what each
    /// cost, and whose shelf it came off (the mechanic's
    /// own parts dealer).
    var quantity: Int = 1
    var unitPrice: Double?
    var source: String?

    enum CodingKeys: String, CodingKey {
        case id, name, note, quantity, source
        case partNumber = "part_number"
        case addedAt = "added_at"
        case unitPrice = "unit_price"
    }

    /// Line total when a price is on the part.
    var lineTotal: Double? {
        unitPrice.map { $0 * Double(quantity) }
    }
}

// MARK: - Stripe invoice (build 20, 2026-11-27) — the Pro
// invoice goes live: the middleman turns a priced job into
// a real, payable Stripe invoice on the mechanic's own
// Stripe account. The Stripe key lives on the server only.

struct MechInvoiceItem: Encodable {
    var description: String
    var quantity: Int
    var unitAmountCents: Int

    enum CodingKeys: String, CodingKey {
        case description, quantity
        case unitAmountCents = "unit_amount_cents"
    }
}

struct MechInvoiceRequest: Encodable {
    var items: [MechInvoiceItem]
    var description: String
    var caseId: String
    var token: String?

    enum CodingKeys: String, CodingKey {
        case items, description, token
        case caseId = "case_id"
    }
}

struct MechInvoiceResponse: Decodable {
    var ok: Bool
    var invoiceId: String
    var number: String?
    var status: String?
    var amountDueCents: Int?
    var hostedInvoiceURL: String?
    var invoicePDF: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case invoiceId = "invoice_id"
        case number, status
        case amountDueCents = "amount_due_cents"
        case hostedInvoiceURL = "hosted_invoice_url"
        case invoicePDF = "invoice_pdf"
    }
}

// MARK: - Stripe Connect (build 21, 2026-11-27) — every Pro
// mechanic connects their OWN Stripe account and gets paid
// to their OWN bank (Daniel: "not just for me — for
// everyone's use when they create and link to be paid").

struct MechTokenRequest: Encodable {
    var token: String
}

struct MechConnectStartResponse: Decodable {
    var ok: Bool
    var url: String
    var accountId: String

    enum CodingKeys: String, CodingKey {
        case ok, url
        case accountId = "account_id"
    }
}

struct MechConnectStatusResponse: Decodable {
    var ok: Bool
    var stage: String
    var connected: Bool
    var chargesEnabled: Bool
    var payoutsEnabled: Bool
    var detailsSubmitted: Bool
    var accountId: String

    enum CodingKeys: String, CodingKey {
        case ok, stage, connected
        case chargesEnabled = "charges_enabled"
        case payoutsEnabled = "payouts_enabled"
        case detailsSubmitted = "details_submitted"
        case accountId = "account_id"
    }
}

/// The mechanic's own parts dealer (Daniel, 2026-11-22):
/// set once, then every job's parts can point at their
/// shelf — the app opens their catalog with the part
/// number in hand. A live in-app catalog (stock, account
/// pricing) is the partner phase, not this.
struct DealerProfile: Codable, Equatable {
    var name: String = ""
    var website: String = ""
    var phone: String = ""

    var isSet: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// One turn of a job's extended conversation (Field
/// Find 20, Daniel, 2026-11-26): a follow-up the user
/// asked on the case — from the answer card, the part
/// dig, the OBD chat, or the job's own chat box — and
/// Torque's answer to it. Turns are SAVED on the job as
/// they happen, so the whole conversation is still
/// there when the job is opened later.
struct JobTurn: Codable, Equatable {
    let question: String
    let reply: String
}

struct JobCase: Identifiable, Codable {
    let id: String // the server's case_id
    let date: Date
    let question: String
    let machineLabel: String
    let reply: String
    let mode: String
    /// A var, not a let (build 19 fix): merging jobs adds
    /// the folded jobs' consulted counts into the keeper.
    var patternsConsulted: Int
    var outcome: MechOutcome?
    /// The job's installed-parts log — editable in My Jobs
    /// for as long as the job is being worked.
    var parts: [InstalledPart] = []
    /// Job Pricing (Daniel, 2026-11-22): the mechanic's own
    /// numbers — his labor charge and his parts markup.
    /// Both start BLANK (nil) on purpose: the card suggests,
    /// the mechanic decides. Never pre-filled by the app.
    var laborCharge: Double?
    var partsMarkupPercent: Double?
    /// The extended conversation (Field Find 20): every
    /// follow-up turn on this case, in order. Before this,
    /// follow-ups lived only in the answer card's memory
    /// and the saved job kept just the first exchange —
    /// Daniel opened the lamp job and the whole rest of
    /// the conversation was gone.
    var thread: [JobTurn] = []
    /// The job's machine card (Field Find 24): the
    /// structured machine — for OBD jobs, the scanned
    /// vehicle with its VIN and latest scan summary.
    /// Before this, the card was sent with the first ask
    /// and then thrown away; follow-ups from the job
    /// sent no machine at all, and the brain asked for
    /// the VIN of a car it had already scanned. Now the
    /// card lives on the job and rides every ask.
    var machine: MachineInfo?
    /// The trouble codes from the job's OBD scan
    /// (Field Find 25): the merge and the re-scan filing
    /// key off them — a later scan showing these codes
    /// gone is the fix confirming on THIS case.
    var obdCodes: [String] = []
    /// Photos Torque filed into this case from another
    /// chat (build 27, Brain Code §14 — FF35): the user
    /// showed him a plate in an Info chat, asked him to
    /// file it here, and it landed. Before this, that
    /// ask got a refusal; the wall between Info and Jobs
    /// is down.
    var filedPhotos: [Data] = []

    enum CodingKeys: String, CodingKey {
        case id, date, question, machineLabel, reply, mode
        case patternsConsulted, outcome, parts
        case laborCharge, partsMarkupPercent, thread, machine
        case obdCodes
    }

    /// Custom decode so jobs saved before the parts log
    /// existed still load (missing key = empty log, never
    /// a wiped job list).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        date = try c.decode(Date.self, forKey: .date)
        question = try c.decode(String.self, forKey: .question)
        machineLabel = try c.decode(String.self, forKey: .machineLabel)
        reply = try c.decode(String.self, forKey: .reply)
        mode = try c.decode(String.self, forKey: .mode)
        patternsConsulted = try c.decode(Int.self, forKey: .patternsConsulted)
        outcome = try c.decodeIfPresent(MechOutcome.self, forKey: .outcome)
        parts = try c.decodeIfPresent([InstalledPart].self, forKey: .parts) ?? []
        laborCharge = try c.decodeIfPresent(Double.self, forKey: .laborCharge)
        partsMarkupPercent = try c.decodeIfPresent(Double.self,
                                                    forKey: .partsMarkupPercent)
        thread = try c.decodeIfPresent([JobTurn].self, forKey: .thread) ?? []
        machine = try c.decodeIfPresent(MachineInfo.self, forKey: .machine)
        obdCodes = try c.decodeIfPresent([String].self, forKey: .obdCodes) ?? []
    }

    init(id: String, date: Date, question: String, machineLabel: String,
         reply: String, mode: String, patternsConsulted: Int,
         outcome: MechOutcome? = nil, parts: [InstalledPart] = [],
         laborCharge: Double? = nil, partsMarkupPercent: Double? = nil,
         thread: [JobTurn] = [], machine: MachineInfo? = nil,
         obdCodes: [String] = []) {
        self.id = id
        self.date = date
        self.question = question
        self.machineLabel = machineLabel
        self.reply = reply
        self.mode = mode
        self.patternsConsulted = patternsConsulted
        self.outcome = outcome
        self.parts = parts
        self.laborCharge = laborCharge
        self.partsMarkupPercent = partsMarkupPercent
        self.thread = thread
        self.machine = machine
        self.obdCodes = obdCodes
    }

    var outcomeLabel: String {
        switch outcome {
        case .fixed: return "Fixed"
        case .notFixed: return "Didn't fix it"
        case .partial: return "Partly fixed"
        case .routed: return "Routed on"
        case nil: return "No verdict yet"
        }
    }
}
