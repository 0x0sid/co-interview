import Foundation
import Observation
import SwiftUI
import InfluTo
#if canImport(RevenueCat)
import RevenueCat
#endif

/// Creator referral tracking (InfluTo), tied to the RevenueCat customer.
///
/// A creator's link or code is recorded by InfluTo and written to the RevenueCat customer as the
/// `influto_code` / `influto_referral` attributes, so a later purchase can be credited. RevenueCat
/// reports the purchase to InfluTo through its webhook (set in the RevenueCat dashboard, not here).
///
/// - **The key is configuration, never source:** `INFLUTO_API_KEY` in the git-ignored
///   `Local-*.xcconfig`, expanded into the `InfluToKey` Info.plist entry (the plists may not have a
///   key named "api_key": `InfoPlistConfigurationTests`). With no key — or the `it_REPLACE_ME` placeholder —
///   this is switched off entirely: no request is made and the code field is not shown.
/// - **Only real values are written.** Attributes are set by the SDK when it attributes an install or
///   accepts a code, and re-sent from the SDK's own stored code when the customer id changes. Nothing
///   is ever written as a placeholder.
/// - **No tracking permission:** the SDK uses the vendor identifier, not the advertising one, so
///   there is no App Tracking Transparency prompt.
/// - Purchases are RevenueCat's; the SDK's own StoreKit capture is switched off.
@MainActor
@Observable
final class CreatorReferral {
    static let shared = CreatorReferral()

    enum State: Equatable { case off, starting, ready, failed }

    enum ApplyOutcome: Equatable {
        case applied(code: String)
        case rejected(message: String)
    }

    private(set) var state: State = .off
    /// The creator code on this installation, once InfluTo has accepted or attributed one.
    private(set) var appliedCode: String?
    private var appUserID: String?

    /// This build's InfluTo key, or nil when it has none it may use.
    static var apiKey: String? {
        resolveKey(Bundle.main.object(forInfoDictionaryKey: "InfluToKey") as? String)
    }

    /// An `it_…` key; empty, unsubstituted and placeholder values count as absent.
    static func resolveKey(_ raw: String?) -> String? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.hasPrefix("it_"), key.count > 3,
              !key.uppercased().contains("REPLACE"), !key.contains("$(") else { return nil }
        return key
    }

    /// Neverblank's App Store id, for Apple's offer-code page.
    static let appStoreID = "6817500016"

    /// The creator discount, in percent, from the build (`CREATOR_DISCOUNT_PERCENT`); nil when 0, absent
    /// or not a number from 1 to 90.
    static var discountPercent: Int? { resolveDiscount(Bundle.main.object(forInfoDictionaryKey: "CreatorDiscountPercent") as? String) }

    static func resolveDiscount(_ raw: String?) -> Int? {
        guard let value = raw.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), (1...90).contains(value) else { return nil }
        return value
    }

    /// Apple's offer-code redemption page with the creator's code filled in (2026-12-21). The App Store
    /// applies the discount and the subscription starts there; RevenueCat records it, and its webhook
    /// credits the creator. Only letters and digits are sent.
    static func offerCodeURL(for code: String) -> URL? {
        let clean = code.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard !clean.isEmpty, clean.count <= 64 else { return nil }
        return URL(string: "https://apps.apple.com/redeem?ctx=offercodes&id=\(appStoreID)&code=\(clean)")
    }

    /// Whether creator referrals exist in this build at all (the field is shown only then).
    static var isConfigured: Bool { apiKey != nil }

    /// Starts InfluTo — after RevenueCat is configured — checks whether this install came from a
    /// creator's link, and tells InfluTo which RevenueCat customer this is. Safe to call again: a
    /// start that failed (offline) is retried, one that worked is not repeated.
    func start(appUserID: String?) async {
        if let appUserID { self.appUserID = appUserID }
        guard let key = Self.apiKey, state == .off || state == .failed else { return }
        state = .starting
        var config = InfluToConfig(
            apiKey: key,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            autoCapture: false
        )
        config.revenueCatAttributeSetter = { attributes in Self.setRevenueCatAttributes(attributes) }
        do {
            try await InfluTo.initialize(config)
        } catch {
            state = .failed
            return
        }
        state = .ready
        _ = await InfluTo.checkAttribution()
        if let id = self.appUserID ?? Self.revenueCatAppUserID { await InfluTo.identifyUser(id) }
        await syncStoredCode()
    }

    /// RevenueCat moved to another customer id (the backend-issued `nb_…` on the first launch): tell
    /// InfluTo, and put the stored code — if there is one — on that customer too.
    func identify(_ appUserID: String) async {
        self.appUserID = appUserID
        guard state == .ready else { return }
        await InfluTo.identifyUser(appUserID)
        await syncStoredCode()
    }

    /// Validates a typed code and, when InfluTo accepts it, records it for this customer.
    func apply(_ code: String) async -> ApplyOutcome {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .rejected(message: Self.message(forErrorCode: "INVALID_FORMAT")) }
        if state != .ready { await start(appUserID: Self.revenueCatAppUserID) }
        guard state == .ready else { return .rejected(message: Self.message(forErrorCode: "NETWORK_ERROR")) }
        let result = await InfluTo.applyCode(trimmed, appUserId: Self.revenueCatAppUserID ?? appUserID)
        if result.applied == true {
            let accepted = await InfluTo.getReferralCode() ?? result.code ?? trimmed.uppercased()
            appliedCode = accepted
            return .applied(code: accepted)
        }
        return .rejected(message: Self.message(forErrorCode: result.valid ? nil : result.errorCode))
    }

    /// What the user reads for each of InfluTo's error codes.
    static func message(forErrorCode code: String?) -> String {
        switch code {
        case "INVALID_FORMAT": "That doesn't look like a creator code. Check it and try again."
        case "CODE_NOT_FOUND": "We couldn't find that code. Check it and try again."
        case "CODE_EXPIRED": "That code has expired."
        case "NETWORK_ERROR": "The code couldn't be checked. Check your connection and try again."
        default: "The code couldn't be applied. Please try again."
        }
    }

    /// The code InfluTo holds for this install, shown as applied and written to the current RevenueCat
    /// customer (the SDK wrote it to whichever customer was current when it was accepted).
    private func syncStoredCode() async {
        guard let code = await InfluTo.getReferralCode(), !code.isEmpty else { return }
        appliedCode = code
        Self.setRevenueCatAttributes(["influto_code": code, "influto_referral": "true"])
    }

    private nonisolated static func setRevenueCatAttributes(_ attributes: [String: String]) {
        #if canImport(RevenueCat)
        guard Purchases.isConfigured else { return }
        Purchases.shared.attribution.setAttributes(attributes)
        #endif
    }

    private static var revenueCatAppUserID: String? {
        #if canImport(RevenueCat)
        Purchases.isConfigured ? Purchases.shared.appUserID : nil
        #else
        nil
        #endif
    }
}

/// "Have a creator code?" — a quiet line that opens a field. On the first-run consent screen and on
/// the paywall. Not shown at all in a build without an InfluTo key.
struct CreatorCodeField: View {
    private let referral = CreatorReferral.shared
    @State private var isOpen = false
    @State private var code = ""
    @State private var isApplying = false
    @State private var error: String?
    @FocusState private var isFocused: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        if CreatorReferral.isConfigured {
            VStack(alignment: .leading, spacing: 8) {
                if let applied = referral.appliedCode {
                    Label("Code applied · \(applied)", systemImage: "checkmark.circle.fill")
                        .font(Typography.body(13, weight: .medium))
                        .foregroundStyle(Theme.Color.action)
                        .accessibilityIdentifier("creator-code-applied")
                    // The creator discount (2026-12-21): Apple's own offer-code page, code filled in.
                    if let percent = CreatorReferral.discountPercent, let url = CreatorReferral.offerCodeURL(for: applied) {
                        Button {
                            openURL(url)
                        } label: {
                            Label("Get \(percent)% off with \(applied)", systemImage: "tag.fill")
                                .font(Typography.body(15, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(Theme.Color.paper)
                                .background(Theme.Color.action, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("creator-discount")
                        Text("Opens the App Store to apply your code. You can cancel anytime in Settings.")
                            .font(Typography.body(12))
                            .foregroundStyle(Theme.Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if isOpen {
                    HStack(spacing: 8) {
                        TextField("Creator code", text: $code)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .focused($isFocused)
                            .onSubmit { submit() }
                            .font(Typography.body(15))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(Theme.Color.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.Color.hairline, lineWidth: 1))
                            .accessibilityIdentifier("creator-code-field")
                        Button(isApplying ? "Checking…" : "Apply") { submit() }
                            .font(Typography.body(14, weight: .semibold))
                            .frame(minHeight: 44)
                            .disabled(isApplying || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("creator-code-apply")
                    }
                    if let error {
                        Text(error)
                            .font(Typography.body(12.5))
                            .foregroundStyle(Theme.Color.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("creator-code-error")
                    }
                } else {
                    Button("Have a creator code?") {
                        isOpen = true
                        isFocused = true
                    }
                    .font(Typography.body(13, weight: .medium))
                    .accessibilityIdentifier("creator-code-open")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func submit() {
        guard !isApplying else { return }
        isApplying = true
        error = nil
        Task {
            switch await referral.apply(code) {
            case .applied: isFocused = false
            case .rejected(let message): error = message
            }
            isApplying = false
        }
    }
}
