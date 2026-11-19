//
//  AppFilter.swift
//  Rubidium
//
//  Client-side filtering and sorting of app lists.
//
//  A filter is a list of rules - "description contains X", "size is under 50
//  MB", "updated in the last 30 days" - that either all have to hold or any of
//  which will do, plus a sort. Filters are plain values so they can be saved as
//  presets, edited, copied and deleted, and they are evaluated against what the
//  app already holds: nothing here touches the network or the repositories.
//

import Foundation

// MARK: - Fields

/// What a rule looks at.
enum FilterField: String, Codable, CaseIterable, Identifiable {
    case name, bundleIdentifier, developer, subtitle, description, versionNotes
    case repository, category, unlock
    case size, rating, ratingCount, buildCount
    case updated
    case hasScreenshots, compatible, hasRating

    var id: String { rawValue }

    /// What kind of value it is, which decides the operators on offer.
    enum Kind { case text, choice, number, date, flag }

    var kind: Kind {
        switch self {
        case .name, .bundleIdentifier, .developer, .subtitle, .description,
             .versionNotes, .repository:
            return .text
        case .category, .unlock:
            return .choice
        case .size, .rating, .ratingCount, .buildCount:
            return .number
        case .updated:
            return .date
        case .hasScreenshots, .compatible, .hasRating:
            return .flag
        }
    }

    var title: String {
        switch self {
        case .name:             return "Name"
        case .bundleIdentifier: return "Bundle ID"
        case .developer:        return "Developer"
        case .subtitle:         return "Subtitle"
        case .description:      return "Description"
        case .versionNotes:     return "Version notes"
        case .repository:       return "Repository"
        case .category:         return "Category"
        case .unlock:           return "Unlock"
        case .size:             return "Size (MB)"
        case .rating:           return "Rating"
        case .ratingCount:      return "Number of ratings"
        case .buildCount:       return "Number of builds"
        case .updated:          return "Last updated"
        case .hasScreenshots:   return "Has screenshots"
        case .compatible:       return "Runs on this device"
        case .hasRating:        return "Has an App Store rating"
        }
    }

    var operators: [FilterOperator] {
        switch kind {
        case .text:   return [.contains, .notContains, .equals, .startsWith, .endsWith, .matches]
        case .choice: return [.equals, .notEquals]
        case .number: return [.greaterThan, .lessThan, .equals]
        case .date:   return [.withinDays, .olderThanDays]
        case .flag:   return [.isTrue, .isFalse]
        }
    }

    /// The value a fresh rule on this field starts with.
    var defaultValue: String {
        switch kind {
        case .text, .number: return ""
        case .choice:        return self == .unlock ? ModUnlock.premium.rawValue : ""
        case .date:          return "30"
        case .flag:          return ""
        }
    }
}

enum FilterOperator: String, Codable, Identifiable {
    case contains, notContains, equals, notEquals, startsWith, endsWith, matches
    case greaterThan, lessThan
    case withinDays, olderThanDays
    case isTrue, isFalse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .contains:      return "contains"
        case .notContains:   return "doesn't contain"
        case .equals:        return "is"
        case .notEquals:     return "is not"
        case .startsWith:    return "starts with"
        case .endsWith:      return "ends with"
        case .matches:       return "matches pattern"
        case .greaterThan:   return "is more than"
        case .lessThan:      return "is less than"
        case .withinDays:    return "in the last (days)"
        case .olderThanDays: return "more than (days) ago"
        case .isTrue:        return "yes"
        case .isFalse:       return "no"
        }
    }

    /// Whether the rule needs a value typed or chosen.
    var takesValue: Bool { self != .isTrue && self != .isFalse }
}

// MARK: - Rules

struct FilterRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var field: FilterField = .description
    var op: FilterOperator = .contains
    var value: String = ""

    /// A rule with nothing to compare against is skipped rather than allowed to
    /// empty the list while it is still being typed.
    var isIncomplete: Bool {
        op.takesValue && value.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// A pattern that does not compile matches nothing, and says so in the
    /// editor.
    var isInvalid: Bool {
        guard op == .matches, !isIncomplete else { return false }
        return (try? NSRegularExpression(pattern: value)) == nil
    }
}

enum FilterMatch: String, Codable, CaseIterable, Identifiable {
    case all, any
    var id: String { rawValue }
    var title: String { self == .all ? "All rules" : "Any rule" }
}

enum SortKey: String, Codable, CaseIterable, Identifiable {
    case none, name, updated, size, rating, ratingCount, buildCount
    var id: String { rawValue }

    /// What "descending" and "ascending" mean for this key, in words.
    var orderLabels: (descending: String, ascending: String) {
        switch self {
        case .name:    return ("Z to A", "A to Z")
        case .updated: return ("Newest first", "Oldest first")
        case .size:    return ("Largest first", "Smallest first")
        default:       return ("Highest first", "Lowest first")
        }
    }

    var title: String {
        switch self {
        case .none:        return "Default"
        case .name:        return "Name"
        case .updated:     return "Last updated"
        case .size:        return "Size"
        case .rating:      return "Rating"
        case .ratingCount: return "Number of ratings"
        case .buildCount:  return "Number of builds"
        }
    }
}

// MARK: - Filter

struct AppFilter: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "New Filter"
    var rules: [FilterRule] = []
    var match: FilterMatch = .all
    var sortKey: SortKey = .none
    var ascending = false

    /// Whether applying it changes anything.
    var isEmpty: Bool {
        rules.allSatisfy(\.isIncomplete) && sortKey == .none
    }

    /// A short line saying what it does, for a preset list.
    var summary: String {
        let active = rules.filter { !$0.isIncomplete }
        var parts = active.prefix(2).map(\.phrase)
        if active.count > 2 { parts.append("+\(active.count - 2) more") }
        if sortKey != .none {
            let labels = sortKey.orderLabels
            parts.append("\(sortKey.title.lowercased()), \((ascending ? labels.ascending : labels.descending).lowercased())")
        }
        return parts.isEmpty ? "No rules" : parts.joined(separator: " · ")
    }
}

extension FilterRule {

    /// The rule as a phrase: "Size under 50 MB", "Updated in the last 30 days".
    var phrase: String {
        switch (field.kind, op) {
        case (.date, .withinDays):    return "Updated in the last \(value) days"
        case (.date, .olderThanDays): return "Updated over \(value) days ago"
        case (.number, .greaterThan): return "\(field.title) over \(value)"
        case (.number, .lessThan):    return "\(field.title) under \(value)"
        case (.flag, _):              return op == .isTrue ? field.title : "Not: \(field.title.lowercased())"
        default:                      return "\(field.title) \(op.title) \(value)"
        }
    }
}

// MARK: - Evaluation

/// What a rule needs that the listing alone does not carry.
struct FilterContext {
    var category: (AltApp) -> String
    var metadata: (String) -> AppStoreMetadata?

    static let bare = FilterContext(category: { AppCategorizer.guess($0) }, metadata: { _ in nil })
}

extension AppFilter {

    /// The apps that pass, in the filter's sort order. Pure, so it can run off
    /// the main thread over a large catalogue.
    func apply(to apps: [BrowseApp], context: FilterContext) -> [BrowseApp] {
        let active = rules.filter { !$0.isIncomplete }
        var result = apps
        if !active.isEmpty {
            result = apps.filter { app in
                switch match {
                case .all: return active.allSatisfy { $0.matches(app, context) }
                case .any: return active.contains { $0.matches(app, context) }
                }
            }
        }
        guard sortKey != .none else { return result }
        return result.sorted { lhs, rhs in
            let order = Self.compare(lhs, rhs, by: sortKey, context)
            if order == .orderedSame {
                return lhs.app.name.localizedCaseInsensitiveCompare(rhs.app.name) == .orderedAscending
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private static func compare(_ lhs: BrowseApp, _ rhs: BrowseApp,
                                by key: SortKey, _ context: FilterContext) -> ComparisonResult {
        func number(_ app: BrowseApp) -> Double? {
            switch key {
            case .size:        return FilterRule.size(of: app)
            case .rating:      return context.metadata(app.app.bundleIdentifier)?.averageUserRating
            case .ratingCount: return context.metadata(app.app.bundleIdentifier)?.userRatingCount.map(Double.init)
            case .buildCount:  return Double(app.app.versions.count)
            case .updated:     return app.app.latestVersion?.date?.timeIntervalSince1970
            default:           return nil
            }
        }
        if key == .name {
            return lhs.app.name.localizedCaseInsensitiveCompare(rhs.app.name)
        }
        // Apps with nothing to sort on go last either way.
        switch (number(lhs), number(rhs)) {
        case let (a?, b?): return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
        case (nil, nil):   return .orderedSame
        case (nil, _):     return .orderedAscending
        case (_, nil):     return .orderedDescending
        }
    }
}

extension FilterRule {

    /// Megabytes, of the build a user would get.
    static func size(of app: BrowseApp) -> Double? {
        let version = app.app.latestCompatibleVersion ?? app.app.latestVersion
        return version.map { Double($0.size) / 1_000_000 }
    }

    func matches(_ app: BrowseApp, _ context: FilterContext) -> Bool {
        switch field.kind {
        case .text:   return matchesText(text(of: app))
        case .choice: return matchesChoice(choice(of: app, context))
        case .number: return matchesNumber(number(of: app, context))
        case .date:   return matchesDate(app.app.latestVersion?.date)
        case .flag:   return matchesFlag(flag(of: app, context))
        }
    }

    // MARK: Reading a field

    private func text(of app: BrowseApp) -> String {
        switch field {
        case .name:             return app.app.name
        case .bundleIdentifier: return app.app.bundleIdentifier
        case .developer:        return app.app.developerName ?? ""
        case .subtitle:         return app.app.subtitle ?? ""
        case .description:      return app.app.localizedDescription ?? ""
        case .versionNotes:
            return app.app.versions.compactMap(\.localizedDescription).joined(separator: "\n")
        case .repository:       return app.sourceName
        default:                return ""
        }
    }

    private func choice(of app: BrowseApp, _ context: FilterContext) -> String {
        switch field {
        case .category: return context.category(app.app)
        case .unlock:   return ModUnlock.detect(in: app.app)?.rawValue ?? "None"
        default:        return ""
        }
    }

    private func number(of app: BrowseApp, _ context: FilterContext) -> Double? {
        switch field {
        case .size:        return Self.size(of: app)
        case .rating:      return context.metadata(app.app.bundleIdentifier)?.averageUserRating
        case .ratingCount: return context.metadata(app.app.bundleIdentifier)?.userRatingCount.map(Double.init)
        case .buildCount:  return Double(app.app.versions.count)
        default:           return nil
        }
    }

    private func flag(of app: BrowseApp, _ context: FilterContext) -> Bool {
        switch field {
        case .hasScreenshots:
            return !app.app.screenshots.isEmpty
                || !(context.metadata(app.app.bundleIdentifier)?.screenshotURLs.isEmpty ?? true)
        case .compatible: return app.app.latestCompatibleVersion != nil
        case .hasRating:  return context.metadata(app.app.bundleIdentifier)?.averageUserRating != nil
        default:          return false
        }
    }

    // MARK: Comparing

    private func matchesText(_ haystack: String) -> Bool {
        let needle = value.trimmingCharacters(in: .whitespaces)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        switch op {
        case .contains:    return haystack.range(of: needle, options: options) != nil
        case .notContains: return haystack.range(of: needle, options: options) == nil
        case .equals:      return haystack.compare(needle, options: options) == .orderedSame
        case .startsWith:  return haystack.range(of: needle, options: options.union(.anchored)) != nil
        case .endsWith:
            return haystack.range(of: needle, options: options.union([.anchored, .backwards])) != nil
        case .matches:
            guard let expression = try? NSRegularExpression(pattern: needle, options: [.caseInsensitive])
            else { return false }
            return expression.firstMatch(in: haystack,
                                         range: NSRange(haystack.startIndex..., in: haystack)) != nil
        default:           return false
        }
    }

    private func matchesChoice(_ actual: String) -> Bool {
        let same = actual.compare(value, options: [.caseInsensitive]) == .orderedSame
        return op == .notEquals ? !same : same
    }

    private func matchesNumber(_ actual: Double?) -> Bool {
        guard let actual, let target = Double(value.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)) else { return false }
        switch op {
        case .greaterThan: return actual > target
        case .lessThan:    return actual < target
        case .equals:      return abs(actual - target) < 0.0001
        default:           return false
        }
    }

    private func matchesDate(_ date: Date?) -> Bool {
        guard let date, let days = Double(value.trimmingCharacters(in: .whitespaces)) else { return false }
        let age = Date().timeIntervalSince(date) / 86_400
        return op == .withinDays ? age <= days : age > days
    }

    private func matchesFlag(_ actual: Bool) -> Bool {
        op == .isTrue ? actual : !actual
    }
}
