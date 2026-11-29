//
//  AppCategorizer.swift
//  Rubidium
//
//  Guesses an App Store category from an app's name/subtitle/description
//  when nothing better is available - no repo-supplied `category`, and no
//  answer yet (or ever) from AppCategoryLookup's iTunes query. Keyword
//  matching against name/subtitle/description, nothing smarter. Wrong often
//  enough that it must never be treated as authoritative; it exists so a
//  15,000-app repo has *some* structure instead of none.
//

import Foundation

enum AppCategorizer {

    /// Ordered: first bucket whose keywords match wins, so put the more
    /// specific/distinctive buckets before generic catch-alls like
    /// "Utilities" that would otherwise swallow unrelated matches (e.g.
    /// "photo editor" should hit Photo & Video before Utilities' "editor").
    private static let buckets: [(category: String, keywords: [String])] = [
        ("Games", ["game", "gaming", "puzzle", "arcade", "rpg", "casino", "slots",
                   "chess", "solitaire", "trivia", "platformer", "shooter", "racing"]),
        ("Photo & Video", ["photo", "camera", "video editor", "gallery", "filter",
                           "collage", "screenshot", "screen record", "wallpaper"]),
        ("Music", ["music", "song", "audio player", "podcast", "radio", "lyrics",
                  "soundboard", "dj "]),
        ("Social Networking", ["social", "chat", "messenger", "messaging", "dating",
                               "friend", "community"]),
        ("Health & Fitness", ["fitness", "workout", "health", "meditation", "diet",
                              "calorie", "sleep tracker", "yoga"]),
        ("Finance", ["bank", "finance", "wallet", "crypto", "budget", "invest",
                    "payment", "trading"]),
        ("Navigation", ["navigation", "maps", "gps", "compass", "speedometer"]),
        ("Productivity", ["productivity", "notes", "office", "pdf", "document",
                          "calendar", "task manager", "to-do", "todo", "email",
                          "spreadsheet"]),
        ("Education", ["education", "learning", "flashcard", "language learning",
                       "quiz", "tutor"]),
        ("Shopping", ["shopping", "store", "marketplace", "deals", "coupon"]),
        ("Travel", ["travel", "flight", "hotel", "itinerary", "airline"]),
        ("News", ["news", "headline", "newspaper", "magazine"]),
        ("Sports", ["sports", "football", "basketball", "soccer", "espn", "scoreboard"]),
        ("Entertainment", ["streaming", "movie", "tv show", "anime", "iptv", "player"]),
        ("Utilities", ["utility", "toolbox", "unlock", "cleaner", "vpn", "file manager",
                       "unzip", "scanner", "flashlight", "launcher"]),
    ]

    static let fallback = "Other"

    static func guess(name: String, subtitle: String?, description: String?) -> String {
        let haystack = TextMatch.bytes([name, subtitle ?? "", description ?? ""]
            .joined(separator: " "))

        for bucket in byteBuckets
        where bucket.keywords.contains(where: { TextMatch.contains(haystack, $0) }) {
            return bucket.category
        }
        return fallback
    }

    /// `buckets` with each keyword already in the form `TextMatch` searches.
    private static let byteBuckets: [(category: String, keywords: [[UInt8]])] =
        buckets.map { ($0.category, $0.keywords.map(TextMatch.bytes)) }

    static func guess(_ app: AltApp) -> String {
        guess(name: app.name, subtitle: app.subtitle, description: app.localizedDescription)
    }
}

/// Keyword search over UTF-8 bytes.
///
/// `String.contains` compares by grapheme cluster, which is correct and slow:
/// matching a few dozen keywords against every description in an 18,000-listing
/// catalogue took over a second at launch. Lowercasing and normalising once,
/// then searching bytes with `memmem`, gives the same answers for these
/// keywords at a small fraction of the cost.
enum TextMatch {

    /// Lowercased, canonically composed UTF-8, so a keyword and a description
    /// that spell an accented letter differently still compare equal.
    static func bytes(_ text: String) -> [UInt8] {
        Array(text.lowercased().precomposedStringWithCanonicalMapping.utf8)
    }

    static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard haystack.count >= needle.count else { return false }
        return haystack.withUnsafeBytes { hay in
            needle.withUnsafeBytes { word in
                memmem(hay.baseAddress, hay.count, word.baseAddress, word.count) != nil
            }
        }
    }

    /// Whether `word` appears with no letter directly before or after it.
    /// Any non-ASCII byte counts as part of a letter, which errs towards no
    /// match - the safe side for a word as short as "pro".
    static func containsWord(_ haystack: [UInt8], _ word: [UInt8]) -> Bool {
        guard !word.isEmpty, haystack.count >= word.count else { return false }
        func isLetter(_ byte: UInt8) -> Bool {
            byte >= 0x80 || (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x41 && byte <= 0x5A)
        }
        return haystack.withUnsafeBytes { hay -> Bool in
            word.withUnsafeBytes { needle -> Bool in
                guard let base = hay.baseAddress else { return false }
                var offset = 0
                while offset <= hay.count - needle.count,
                      let found = memmem(base + offset, hay.count - offset,
                                         needle.baseAddress, needle.count) {
                    let start = base.distance(to: UnsafeRawPointer(found))
                    let end = start + needle.count
                    let beforeOK = start == 0 || !isLetter(hay[start - 1])
                    let afterOK = end == hay.count || !isLetter(hay[end])
                    if beforeOK && afterOK { return true }
                    offset = start + 1
                }
                return false
            }
        }
    }
}
