import Foundation

/// What the backend says this installation may do (`GET /v1/access`). The server is authoritative:
/// the app uses this to decide what to *offer*, and every paid request is checked again server-side.
struct AccessSnapshot: Decodable, Equatable, Sendable {
    struct Pro: Decodable, Equatable, Sendable {
        let active: Bool
        let expires_at: String?
        /// False when RevenueCat could not be asked; `active` then reflects only an earlier verified expiry.
        let verified: Bool
    }
    /// The two free AI answers (`backend/access.mjs`). Nil from a backend older than the allowance.
    struct FreeAnswers: Decodable, Equatable, Sendable {
        let limit: Int
        let used: Int
        let remaining: Int
        /// The one-time milestone bonus already inside `limit` (10 once the 3rd draft is used), or 0.
        /// Nil from a backend older than the bonus.
        var bonus: Int? = nil
    }
    struct Preview: Decodable, Equatable, Sendable {
        /// "available", "started" or "ended".
        let state: String
        let answers_left: Int
    }
    /// What this server can do for Pro right now (release 1.5, `backend/tiers.mjs`). Each is true only
    /// when it is usable, and the paywall lists a feature only while its flag is true. Every flag is
    /// false when the field is absent (an older backend), so nothing is advertised by default.
    struct Capabilities: Decodable, Equatable, Sendable {
        var smarter_model = false
        var question_repair = false
        var fix_answer = false
        var steer = false
        var ask_next = false
        var web_search = false

        static let none = Capabilities()

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            smarter_model = try c.decodeIfPresent(Bool.self, forKey: .smarter_model) ?? false
            question_repair = try c.decodeIfPresent(Bool.self, forKey: .question_repair) ?? false
            fix_answer = try c.decodeIfPresent(Bool.self, forKey: .fix_answer) ?? false
            steer = try c.decodeIfPresent(Bool.self, forKey: .steer) ?? false
            ask_next = try c.decodeIfPresent(Bool.self, forKey: .ask_next) ?? false
            web_search = try c.decodeIfPresent(Bool.self, forKey: .web_search) ?? false
        }
        private enum CodingKeys: String, CodingKey {
            case smarter_model, question_repair, fix_answer, steer, ask_next, web_search
        }
    }
    /// The limit the paywall quotes ("up to 100 answers per interview each day").
    struct Limits: Decodable, Equatable, Sendable {
        let per_interview_daily: Int
    }
    let entitlement: String
    let app_user_id: String
    let pro: Pro
    var free_answers: FreeAnswers?
    let preview: Preview
    /// Nil from a backend older than release 1.5: read as `.none`.
    var capabilities: Capabilities? = nil
    var limits: Limits? = nil
    /// True while the backend's hard daily budget has paused free drafts.
    var free_paused: Bool? = nil
}

/// The access endpoints of the Neverblank backend. No content ever travels here.
protocol BackendAccessProviding: Sendable {
    func register() async throws -> InstallationCredential
    func access(_ credential: InstallationCredential, refresh: Bool) async throws -> AccessSnapshot
    func send(event: ProductEvent, credential: InstallationCredential) async
}

enum BackendAccessError: Error, Equatable {
    case http(Int)
    case malformed
}

struct BackendAccessClient: BackendAccessProviding {
    let baseURL: URL
    var session: URLSession = .shared

    func register() async throws -> InstallationCredential {
        var request = URLRequest(url: baseURL.appending(path: "v1/installations"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let (data, response) = try await session.data(for: request)
        try Self.check(response, expecting: 201)
        guard let credential = try? JSONDecoder().decode(InstallationCredential.self, from: data) else { throw BackendAccessError.malformed }
        return credential
    }

    func access(_ credential: InstallationCredential, refresh: Bool) async throws -> AccessSnapshot {
        var components = URLComponents(url: baseURL.appending(path: "v1/access"), resolvingAgainstBaseURL: false)
        if refresh { components?.queryItems = [URLQueryItem(name: "refresh", value: "1")] }
        var request = URLRequest(url: components?.url ?? baseURL)
        request.setValue(credential.authorizationHeader, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try Self.check(response, expecting: 200)
        guard let snapshot = try? JSONDecoder().decode(AccessSnapshot.self, from: data) else { throw BackendAccessError.malformed }
        return snapshot
    }

    /// Fire-and-forget. An event that cannot be sent is dropped; it never delays or fails anything.
    func send(event: ProductEvent, credential: InstallationCredential) async {
        var request = URLRequest(url: baseURL.appending(path: "v1/events"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(credential.authorizationHeader, forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONEncoder().encode(event)
        _ = try? await session.data(for: request)
    }

    private static func check(_ response: URLResponse, expecting status: Int) throws {
        guard let http = response as? HTTPURLResponse else { throw BackendAccessError.malformed }
        guard http.statusCode == status else { throw BackendAccessError.http(http.statusCode) }
    }
}

/// The funnel events, and nothing else. Every field is an enumerated value, so no transcript, answer,
/// file, note or personal detail can be put in one; the backend refuses anything outside this list.
struct ProductEvent: Encodable, Equatable, Sendable {
    enum Name: String, Encodable, Sendable {
        case trialStarted = "trial_started"
        case freeAnswersExhausted = "free_answers_exhausted"
        case paywallViewed = "paywall_viewed"
        case weeklySelected = "weekly_selected"
        case monthlySelected = "monthly_selected"
        case purchaseStarted = "purchase_started"
        case purchaseCompleted = "purchase_completed"
        case purchaseFailed = "purchase_failed"
        case purchaseRestored = "purchase_restored"
        case paywallDismissed = "paywall_dismissed"
    }
    enum Reason: String, Encodable, Sendable {
        case cancelled, network, pending, unavailable
        case storeError = "store_error"
        case notEntitled = "not_entitled"
    }

    let name: Name
    var plan: PlanKind?
    var trigger: PaywallTrigger?
    var reason: Reason?
}
