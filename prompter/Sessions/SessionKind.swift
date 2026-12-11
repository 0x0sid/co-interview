import Foundation

/// What kind of conversation a new Live session is, chosen on Home before starting. It is a label
/// only: it names the session in the interview header ("Live interview", "Live sales call", "Live
/// meeting") and changes nothing about listening or answers. Interview is the default.
enum SessionKind: String, CaseIterable, Identifiable, Sendable {
    case salesCall = "sales-call"
    case interview
    case meeting

    static let storageKey = "NeverblankSessionKind"
    static let `default` = SessionKind.interview

    var id: String { rawValue }

    /// The picker's label.
    var label: String {
        switch self {
        case .salesCall: "Sales call"
        case .interview: "Interview"
        case .meeting: "Meeting"
        }
    }

    /// The header of a new Live session of this kind.
    var liveTitle: String {
        switch self {
        case .salesCall: "Live sales call"
        case .interview: "Live interview"
        case .meeting: "Live meeting"
        }
    }

    /// The start screen's primary button, which follows the picker (owner, 2026-12-11): "Start sales
    /// call", not "Start interview", when a sales call is selected.
    var startTitle: String {
        switch self {
        case .salesCall: "Start sales call"
        case .interview: "Start interview"
        case .meeting: "Start meeting"
        }
    }

    /// The button while speech is unavailable and the session can only listen.
    var startTitleListeningOnly: String { "\(startTitle) (listening only)" }

    static func from(stored raw: String?) -> SessionKind {
        raw.flatMap(SessionKind.init(rawValue:)) ?? .default
    }
}
