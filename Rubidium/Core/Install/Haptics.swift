//
//  Haptics.swift
//  Rubidium
//
//  The three system haptic categories, named after what they mean.
//
//  Each one has a documented meaning that people already associate with
//  standard controls, and using a category for something other than its
//  meaning is worse than using none at all - a notification haptic firing for
//  something that is not a task outcome teaches the wrong association, and the
//  same pattern used for both a success and a failure is actively confusing.
//  So this exposes the categories under their meanings rather than their type
//  names, which makes the wrong call harder to write than the right one:
//
//  - `outcome`   the result of a task finished (success, warning, error)
//  - `impact`    a physical metaphor - something landing, snapping into place
//  - `selection` a value changing in a control
//
//  Rubidium has exactly one moment that qualifies as an outcome and it is the
//  important one: an install either reached the system installer or it did
//  not, and that is the point at which the user has usually put the phone down
//  or looked away. This is the feedback that reaches them there.
//
//  Haptics are switchable, because they should be - and because signing a
//  batch of apps would otherwise buzz once per app with nothing to say.
//

import UIKit

enum Haptics {

    /// Read from the same defaults key the settings toggle writes, matching
    /// how `BackgroundStager` reads its own preference. On by default.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "prefs.haptics") as? Bool ?? true
    }

    /// The result of a task that finished. Not for progress, and not for
    /// anything the user is still waiting on.
    @MainActor
    static func outcome(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard isEnabled else { return }
        let generator = UINotificationFeedbackGenerator()
        // Warming the engine first is what keeps the tap aligned with the
        // moment rather than arriving a beat after it.
        generator.prepare()
        generator.notificationOccurred(type)
    }

    /// Something landing: a sheet settling, an item snapping into place.
    @MainActor
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        guard isEnabled else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    /// A value changing in a control. Standard controls - toggles, sliders,
    /// pickers - already play this themselves, so this is only for a custom
    /// control that behaves like one.
    @MainActor
    static func selection() {
        guard isEnabled else { return }
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }
}
