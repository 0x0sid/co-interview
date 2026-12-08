import Foundation

/// When Neverblank asks for an App Store rating.
///
/// The rules, all Apple's or the owner's (2026-12-07):
/// - only after a few **successful** Generates (`threshold`), counted across sessions;
/// - at most once per app version — and iOS itself shows the sheet at most three times a year,
///   whatever the app asks;
/// - **never during a live session**: a successful Generate only makes the app eligible; the request is
///   made on the home screen, after the interview screen has closed (`CopilotStartScreen`);
/// - the system sheet only — no "Do you like the app?" screen before it, and nothing is offered in
///   return for a review.
struct ReviewPrompt {
    /// Successful Generates before the first request.
    static let threshold = 3

    static let countKey = "NeverblankSuccessfulGenerates"
    static let versionKey = "NeverblankReviewRequestedVersion"

    var defaults: UserDefaults = .standard
    /// The running app's version (`CFBundleShortVersionString`).
    var appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var successfulGenerates: Int { defaults.integer(forKey: Self.countKey) }

    /// A Live Generate finished with a usable answer on screen.
    func noteSuccessfulGenerate() {
        defaults.set(successfulGenerates + 1, forKey: Self.countKey)
    }

    /// Enough successful Generates, and this version has not asked yet.
    var shouldRequest: Bool {
        !appVersion.isEmpty
            && successfulGenerates >= Self.threshold
            && defaults.string(forKey: Self.versionKey) != appVersion
    }

    /// Records that this version has asked. Call just before requesting the review.
    func markRequested() {
        defaults.set(appVersion, forKey: Self.versionKey)
    }
}
