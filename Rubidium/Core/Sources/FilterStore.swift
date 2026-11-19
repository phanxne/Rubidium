//
//  FilterStore.swift
//  Rubidium
//
//  Where saved filters are kept: a JSON file of the user's presets, every one
//  of which can be edited, copied, reordered and deleted - the starter set
//  included, since it is only a starting point.
//

import Foundation

@MainActor
final class FilterStore: ObservableObject {

    @Published private(set) var presets: [AppFilter] = []

    private let url: URL
    private let defaults: UserDefaults
    private static let seededKey = "filters.starterSetAdded"

    init(url: URL = Paths.options.appendingPathComponent("filters.json"),
         defaults: UserDefaults = .standard) {
        self.url = url
        self.defaults = defaults
        load()
        // The starter set goes in once. Deleting all of it must stay deleted;
        // `restoreStarterSet` is how it comes back on request.
        if !defaults.bool(forKey: Self.seededKey) {
            presets = Self.starterSet
            defaults.set(true, forKey: Self.seededKey)
            save()
        }
    }

    // MARK: Editing

    func add(_ filter: AppFilter) {
        presets.append(filter)
        save()
    }

    func update(_ filter: AppFilter) {
        guard let index = presets.firstIndex(where: { $0.id == filter.id }) else {
            add(filter)
            return
        }
        presets[index] = filter
        save()
    }

    func delete(at offsets: IndexSet) {
        presets.remove(atOffsets: offsets)
        save()
    }

    func delete(_ filter: AppFilter) {
        presets.removeAll { $0.id == filter.id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        presets.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func duplicate(_ filter: AppFilter) {
        var copy = filter
        copy.id = UUID()
        copy.name = "\(filter.name) Copy"
        copy.rules = filter.rules.map { rule in
            var rule = rule
            rule.id = UUID()
            return rule
        }
        add(copy)
    }

    /// Puts back any starter filter that is no longer in the list, by name.
    func restoreStarterSet() {
        for starter in Self.starterSet where !presets.contains(where: { $0.name == starter.name }) {
            presets.append(starter)
        }
        save()
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([AppFilter].self, from: data) else { return }
        presets = decoded
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(presets) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Starter set

    static var starterSet: [AppFilter] {
        [
            AppFilter(name: "Unlocked Builds",
                      rules: [FilterRule(field: .unlock, op: .notEquals, value: "None")],
                      sortKey: .updated),
            AppFilter(name: "Updated Recently",
                      rules: [FilterRule(field: .updated, op: .withinDays, value: "30")],
                      sortKey: .updated),
            AppFilter(name: "Runs on This Device",
                      rules: [FilterRule(field: .compatible, op: .isTrue)]),
            AppFilter(name: "Small Apps",
                      rules: [FilterRule(field: .size, op: .lessThan, value: "50")],
                      sortKey: .size, ascending: true),
            AppFilter(name: "Highly Rated",
                      rules: [FilterRule(field: .rating, op: .greaterThan, value: "4.5"),
                              FilterRule(field: .ratingCount, op: .greaterThan, value: "10000")],
                      sortKey: .rating),
            AppFilter(name: "Has Screenshots",
                      rules: [FilterRule(field: .hasScreenshots, op: .isTrue)])
        ]
    }
}
