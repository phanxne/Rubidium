//
//  AppCategorizer.swift
//  Crucible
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
        ("Tweaked", ["tweaked", "mod menu", "cracked", "premium unlocked", "iap unlocked"]),
    ]

    static let fallback = "Other"

    static func guess(name: String, subtitle: String?, description: String?) -> String {
        let haystack = [name, subtitle ?? "", description ?? ""]
            .joined(separator: " ")
            .lowercased()

        for bucket in buckets where bucket.keywords.contains(where: { haystack.contains($0) }) {
            return bucket.category
        }
        return fallback
    }

    static func guess(_ app: AltApp) -> String {
        guess(name: app.name, subtitle: app.subtitle, description: app.localizedDescription)
    }
}
