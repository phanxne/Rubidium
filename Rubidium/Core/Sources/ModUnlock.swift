//
//  ModUnlock.swift
//  Rubidium
//
//  What a modified build actually gives you.
//
//  Repositories describe this in free text on the version rather than in any
//  structured field - "Injected with Premium", "Injected with Subscription
//  Unlocked", and the Vietnamese equivalents from TTJB Team's listings. It is
//  the single most useful axis in a sideloading catalogue and the one thing no
//  App Store surface has, so it is worth normalising: roughly 9,700 of the
//  15,500 listings in the repositories this app ships against declare one.
//
//  Deliberately derived rather than persisted: it is a pure function of text
//  already stored on CDAppVersion, and adding a column would change the Core
//  Data entity hash. The model here is built in code with no .momd to migrate
//  from, so a schema change means a failed store load and a wiped library.
//

import Foundation

/// The tier a modified build unlocks, as declared by whoever published it.
///
/// Not a promise: this reflects the repository's own words, which are
/// occasionally wrong or aspirational. It is a browsing axis, not a guarantee,
/// and nothing in signing or installation reads it.
enum ModUnlock: String, CaseIterable, Identifiable, Hashable {
    case subscription = "Subscription"
    case premium      = "Premium"
    case pro          = "Pro"
    case iap          = "IAP"
    case plus         = "Plus"
    case gold         = "Gold"
    case unlocked     = "Unlocked"

    var id: String { rawValue }

    /// What the rail or filter chip calls it.
    var title: String {
        switch self {
        case .subscription: return "Subscription Unlocked"
        case .premium:      return "Premium Unlocked"
        case .pro:          return "Pro Unlocked"
        case .iap:          return "In-App Purchases Unlocked"
        case .plus:         return "Plus Unlocked"
        case .gold:         return "Gold Unlocked"
        case .unlocked:     return "Unlocked"
        }
    }

    /// The line under the rail's title.
    var subtitle: String {
        switch self {
        case .subscription: return "Subscriptions without the subscription"
        case .premium:      return "Premium features, already unlocked"
        case .pro:          return "Pro features, already unlocked"
        case .iap:          return "In-app purchases, already unlocked"
        case .plus:         return "Plus features, already unlocked"
        case .gold:         return "Gold features, already unlocked"
        case .unlocked:     return "Locked features, open"
        }
    }

    var symbolName: String {
        switch self {
        case .subscription: return "arrow.triangle.2.circlepath"
        case .premium:      return "crown.fill"
        case .pro:          return "star.circle.fill"
        case .iap:          return "cart.fill"
        case .plus:         return "plus.circle.fill"
        case .gold:         return "medal.fill"
        case .unlocked:     return "lock.open.fill"
        }
    }

    /// Ordered most specific first: a listing saying "Subscription mở khoá"
    /// also contains "khoá"/"unlocked", and one saying "Premium" often also
    /// says "Pro". First match wins, so the more precise claim has to come
    /// before the more generic one.
    private static let matchers: [(unlock: ModUnlock, needles: [String])] = [
        (.subscription, ["subscription"]),
        (.premium,      ["premium"]),
        (.pro,          ["pro"]),
        (.iap,          ["iap", "in-app", "in app purchase", "mua hàng"]),
        (.plus,         ["plus"]),
        (.gold,         ["gold"]),
        (.unlocked,     ["unlocked", "mở khoá", "mo khoa"])
    ]

    /// Reads the tier out of a repository's own description of the build.
    ///
    /// "pro" is matched on a word boundary because it is a substring of
    /// far too much ordinary English - "provides", "protection", "profile" -
    /// and matching it loosely put half the catalogue in the Pro bucket.
    static func detect(in text: String?) -> ModUnlock? {
        guard let text, !text.isEmpty else { return nil }
        let haystack = text.lowercased()

        for matcher in matchers {
            for needle in matcher.needles {
                if needle == "pro" {
                    if haystack.matchesWord("pro") { return matcher.unlock }
                } else if haystack.contains(needle) {
                    return matcher.unlock
                }
            }
        }
        return nil
    }

    /// The tier for a listing, read from its newest version's notes.
    static func detect(in app: AltApp) -> ModUnlock? {
        for version in app.versions {
            if let unlock = detect(in: version.localizedDescription) { return unlock }
        }
        return detect(in: app.subtitle) ?? detect(in: app.localizedDescription)
    }
}

private extension String {
    /// Whether the word appears delimited by something other than a letter,
    /// so "pro" matches "injected with pro" and "pro unlocked" but not
    /// "provides" or "improved".
    func matchesWord(_ word: String) -> Bool {
        var searchRange = startIndex..<endIndex
        while let found = range(of: word, range: searchRange) {
            let beforeOK = found.lowerBound == startIndex
                || !self[index(before: found.lowerBound)].isLetter
            let afterOK = found.upperBound == endIndex
                || !self[found.upperBound].isLetter
            if beforeOK && afterOK { return true }
            guard found.upperBound < endIndex else { return false }
            searchRange = found.upperBound..<endIndex
        }
        return false
    }
}
