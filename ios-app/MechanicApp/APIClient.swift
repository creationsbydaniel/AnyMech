import Foundation
import UIKit

/// Errors the UI can describe honestly. A failed call is never
/// swallowed silently — the user always sees what happened and
/// can try again.
enum APIError: LocalizedError {
    case badURL
    case server(status: Int, message: String)
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "The middleman's address is not valid."
        case .server(_, let message):
            return message
        case .unreachable(let detail):
            return "Couldn't reach the middleman. (\(detail))"
        }
    }
}

/// A small client for the mechanic middleman, matching the
/// server's real API (mechanic_middleman.py):
///
///  • POST /mech/ask      {text, machine?, symptom?, photos?,
///                         obd?} → {reply, mode, case_id,
///                         patterns_consulted, cost_usd, usage}
///  • POST /mech/outcome  {case_id, outcome, fix?, notes?}
///                         → {case_id, outcome, pattern}
///  • GET  /mech/patterns ?make=&model=&symptom= → {patterns,
///                         stats}
///  • GET  /mech/meter                         → {calls,
///                         total_cost_usd}
///  • When a hosted deployment sets MECH_CLIENT_KEY_FILE, the
///    /mech/* routes require the header `X-Demo-Key` (the
///    server's literal contract). Locally the gate is unset
///    and Config.mechGateKey is empty, so no header is sent.
///  • Errors are {"error": "…"} — 401 for a bad gate key, 500
///    with the server's own words when something fails.
struct APIClient {
    var baseURL: URL = Config.middlemanBaseURL

    private func session() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = Config.requestTimeout
        config.timeoutIntervalForResource = Config.requestTimeout
        return URLSession(configuration: config)
    }

    private func makeRequest(path: String, method: String,
                             body: Data? = nil) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw APIError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if !Config.mechGateKey.isEmpty {
            request.setValue(Config.mechGateKey,
                             forHTTPHeaderField: "X-Demo-Key")
        }
        if let body {
            request.setValue("application/json",
                             forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    /// Decode a success body, or turn an error status +
    /// {"error": …} body into an APIError carrying the
    /// server's own words.
    private func decode<T: Decodable>(_ type: T.Type, from data: Data,
                                      status: Int) throws -> T {
        if (200..<300).contains(status) {
            return try JSONDecoder().decode(T.self, from: data)
        }
        let message = (try? JSONDecoder().decode(MechErrorBody.self,
                                                from: data))?.error
            ?? "The middleman answered with status \(status)."
        throw APIError.server(status: status, message: message)
    }

    private func run<T: Decodable>(_ type: T.Type,
                                   request: URLRequest) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session().data(for: request)
        } catch {
            throw APIError.unreachable(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try decode(type, from: data, status: status)
    }

    // MARK: Accounts — sign up / log in (the face of the
    // app). The server stores the accounts; the app keeps
    // the session token it gets back.
    func signup(email: String,
                password: String) async throws -> MechAccountResponse {
        let body = try JSONEncoder().encode(
            MechAccountRequest(email: email, password: password))
        let request = try makeRequest(path: "/mech/signup",
                                      method: "POST", body: body)
        return try await run(MechAccountResponse.self, request: request)
    }

    func login(email: String,
               password: String) async throws -> MechAccountResponse {
        let body = try JSONEncoder().encode(
            MechAccountRequest(email: email, password: password))
        let request = try makeRequest(path: "/mech/login",
                                      method: "POST", body: body)
        return try await run(MechAccountResponse.self, request: request)
    }

    /// Build 20 (2026-11-27): turn a priced job into a real
    /// Stripe invoice through the middleman — the Stripe key
    /// lives on the server, never in the app. Returns the
    /// invoice number and its pay-online page. Build 21: the
    /// session token rides along so the server can route the
    /// invoice onto the mechanic's OWN connected Stripe
    /// account (Connect) once they've set up payments.
    func createInvoice(items: [MechInvoiceItem], description: String,
                       caseId: String,
                       token: String?) async throws -> MechInvoiceResponse {
        let body = try JSONEncoder().encode(
            MechInvoiceRequest(items: items, description: description,
                               caseId: caseId, token: token))
        let request = try makeRequest(path: "/mech/invoice",
                                      method: "POST", body: body)
        return try await run(MechInvoiceResponse.self, request: request)
    }

    /// Build 21 (2026-11-27): Stripe Connect — begin (or
    /// resume) the mechanic's own payment setup. The server
    /// creates their connected account and returns Stripe's
    /// hosted onboarding link; Stripe collects their bank
    /// and identity, the app never sees either.
    func connectStart(token: String) async throws -> MechConnectStartResponse {
        let body = try JSONEncoder().encode(
            MechTokenRequest(token: token))
        let request = try makeRequest(path: "/mech/connect/start",
                                      method: "POST", body: body)
        return try await run(MechConnectStartResponse.self, request: request)
    }

    /// Build 21: where the mechanic's payment setup stands —
    /// not started, in progress, or ready to be paid.
    func connectStatus(token: String) async throws -> MechConnectStatusResponse {
        let body = try JSONEncoder().encode(
            MechTokenRequest(token: token))
        let request = try makeRequest(path: "/mech/connect/status",
                                      method: "POST", body: body)
        return try await run(MechConnectStatusResponse.self, request: request)
    }

    /// Field Find 11 (2026-11-24): a full-size phone photo
    /// base64-inflated past the middleman's body cap and the
    /// ask bounced "request too large".
    ///
    /// Field Find 13 (2026-11-25): the first shrinker lied —
    /// UIGraphicsImageRenderer's default format renders at
    /// the phone's screen scale (3x), so a "1568 px" photo
    /// really came out ~4704 px and even ONE photo could
    /// blow the middleman's 3 MB door (proven on a real shop
    /// job: a 3-photo ask bounced, the case logged 0 photos).
    /// The renderer is pinned to scale 1 now, and the whole
    /// set is stepped down a ladder until its base64 fits a
    /// hard budget — photos fit, at any count up to the max.
    private static func resizedJPEG(_ data: Data, maxEdge: CGFloat,
                                    quality: CGFloat) -> Data {
        guard let image = UIImage(data: data) else { return data }
        let longEdge = max(image.size.width, image.size.height)
        guard longEdge > maxEdge else {
            return image.jpegData(compressionQuality: quality) ?? data
        }
        let scale = maxEdge / longEdge
        let target = CGSize(width: image.size.width * scale,
                            height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target,
                                              format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: quality) ?? data
    }

    /// Encode the whole photo set under a base64 budget:
    /// ~2.4 MB of photo payload keeps the full request
    /// (text + machine + a 30 s WAV listen) safely under
    /// the middleman's 3 MB door.
    private static func encodePhotos(_ photos: [Data]) -> [MechPhoto] {
        let budget = 2_400_000
        let ladder: [(edge: CGFloat, quality: CGFloat)] = [
            (1568, 0.8), (1280, 0.7), (1024, 0.65),
            (896, 0.55), (768, 0.5)
        ]
        var encoded: [MechPhoto] = []
        for step in ladder {
            encoded = photos.map {
                MechPhoto(imageBase64: Self.resizedJPEG(
                              $0, maxEdge: step.edge,
                              quality: step.quality)
                              .base64EncodedString(),
                          mime: "image/jpeg")
            }
            let total = encoded.reduce(0) { $0 + $1.imageBase64.count }
            if total <= budget { break }
        }
        return encoded
    }

    // MARK: POST /mech/ask — one full mechanic turn. The
    // server consults the pattern bank BEFORE answering
    // (Brain Code §12), logs the case, and returns its id —
    // the outcome later posts against that id. `audio` is the
    // Enhanced Hearing listen (§3): raw .wav off the recorder
    // (WAV/MP3 are the only formats the brain's door takes —
    // Field Find 12, 2026-11-24).
    func ask(text: String, machine: MachineInfo?, symptom: String?,
             photos: [Data], audio: Data? = nil,
             obd: OBDPayload?, mode: String? = nil,
             fileTargets: [MechFileTarget]? = nil) async throws -> MechAskResponse {
        // Build 25 / FF34: the account session token rides every
        // ask, read from the same UserDefaults key AccountStore
        // writes — one place, so every surface (Ask, OBD, job
        // chat, part dig) tells the server who is asking and
        // Torque's memory of the user applies everywhere, not
        // just where a call site remembered to pass it.
        let token = UserDefaults.standard.string(
            forKey: "mechanicapp.account.token")
        let payload = MechAskRequest(
            text: text,
            machine: machine,
            symptom: symptom,
            photos: photos.isEmpty ? nil : Self.encodePhotos(photos),
            audio: audio.map {
                MechAudio(audioBase64: $0.base64EncodedString(),
                          format: "wav")
            },
            obd: obd,
            token: (token?.isEmpty == false) ? token : nil,
            mode: mode,
            fileTargets: fileTargets)
        let body = try JSONEncoder().encode(payload)
        let request = try makeRequest(path: "/mech/ask", method: "POST",
                                      body: body)
        return try await run(MechAskResponse.self, request: request)
    }

    // MARK: The Home shelf (build 27) — log an item once
    // (a photo of it + a photo of its sticker), then tap
    // it for help. The server keeps the shelf per account;
    // the photos themselves stay on the phone.

    func homeAdd(tab: String, name: String, facts: MechHomeFacts,
                 hasItemPhoto: Bool,
                 hasPlatePhoto: Bool) async throws -> MechHomeAddResponse {
        let token = UserDefaults.standard.string(
            forKey: "mechanicapp.account.token")
        let body = try JSONEncoder().encode(
            MechHomeAddRequest(
                token: (token?.isEmpty == false) ? token : nil,
                tab: tab, name: name, facts: facts,
                itemPhoto: hasItemPhoto, platePhoto: hasPlatePhoto))
        let request = try makeRequest(path: "/mech/home/add",
                                      method: "POST", body: body)
        return try await run(MechHomeAddResponse.self, request: request)
    }

    func homeList() async throws -> MechHomeListResponse {
        let token = UserDefaults.standard.string(
            forKey: "mechanicapp.account.token")
        let body = try JSONEncoder().encode(
            MechTokenRequest(token: token ?? ""))
        let request = try makeRequest(path: "/mech/home/list",
                                      method: "POST", body: body)
        return try await run(MechHomeListResponse.self, request: request)
    }

    // MARK: POST /mech/outcome — the learning loop's other
    // half: how the case ended. A "fixed" verdict can bank a
    // pattern; a "not_fixed" verdict lowers its record.
    func outcome(caseId: String, outcome: MechOutcome,
                 fix: String? = nil,
                 notes: String? = nil,
                 parts: [InstalledPart]? = nil) async throws -> MechOutcomeResponse {
        let payload = MechOutcomeRequest(caseId: caseId, outcome: outcome,
                                         fix: fix, notes: notes, parts: parts)
        let body = try JSONEncoder().encode(payload)
        let request = try makeRequest(path: "/mech/outcome", method: "POST",
                                      body: body)
        return try await run(MechOutcomeResponse.self, request: request)
    }

    // MARK: GET /mech/patterns — what the bank already knows
    // about a machine + symptom. Read-only; costs nothing.
    func patterns(machine: MachineInfo?,
                  symptom: String) async throws -> MechPatternsResponse {
        var components = URLComponents()
        components.path = "/mech/patterns"
        var query: [URLQueryItem] = []
        if let machine {
            for (name, value) in [("make", machine.make),
                                  ("model", machine.model),
                                  ("engine", machine.engine),
                                  ("motor", machine.motor),
                                  ("series", machine.series)] {
                if let value, !value.isEmpty {
                    query.append(URLQueryItem(name: name, value: value))
                }
            }
        }
        if !symptom.isEmpty {
            query.append(URLQueryItem(name: "symptom", value: symptom))
        }
        components.queryItems = query.isEmpty ? nil : query
        let path = components.string ?? "/mech/patterns"
        let request = try makeRequest(path: path, method: "GET")
        return try await run(MechPatternsResponse.self, request: request)
    }

    // MARK: GET /mech/meter — the server's running totals.
    // Read-only; costs nothing.
    func meter() async throws -> MechMeterResponse {
        let request = try makeRequest(path: "/mech/meter", method: "GET")
        return try await run(MechMeterResponse.self, request: request)
    }
}
