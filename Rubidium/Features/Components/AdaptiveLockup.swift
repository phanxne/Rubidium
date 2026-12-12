//
//  AdaptiveLockup.swift
//  Rubidium
//
//  Icon, text and an action on one line, the way the App Store lays out a
//  lockup - until the text is set to one of the accessibility sizes. There is
//  no room for all three across the screen then: names were cut to three
//  letters and button labels broke mid-word. So the three stack, and the text
//  gets the full width.
//

import SwiftUI

struct AdaptiveLockup<Icon: View, Label: View, Accessory: View>: View {

    /// The gap between icon, text and action when they share a line.
    var spacing: CGFloat = 18
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var label: () -> Label
    @ViewBuilder var accessory: () -> Accessory

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                icon()
                label()
                accessory()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: spacing) {
                icon()
                label()
                Spacer(minLength: 2)
                accessory()
            }
        }
    }
}

extension AdaptiveLockup where Accessory == EmptyView {
    init(spacing: CGFloat = 18,
         @ViewBuilder icon: @escaping () -> Icon,
         @ViewBuilder label: @escaping () -> Label) {
        self.init(spacing: spacing, icon: icon, label: label, accessory: { EmptyView() })
    }
}

private struct LockupLineLimit: ViewModifier {
    let limit: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.lineLimit(typeSize.isAccessibilitySize ? nil : limit)
    }
}

extension View {
    /// `lineLimit(limit)` at the standard sizes, and no limit at the
    /// accessibility sizes, where `AdaptiveLockup` gives the text the whole
    /// width and a cut-off name would say nothing.
    func lockupLineLimit(_ limit: Int) -> some View {
        modifier(LockupLineLimit(limit: limit))
    }
}

extension Text {
    /// A dotted identifier, such as a bundle identifier or an app ID, that
    /// wraps only after its dots.
    ///
    /// At the accessibility sizes an identifier no longer fits on one line,
    /// and Text hyphenated it like a word: `com.example.app` came out as
    /// `com.exam-` / `ple.ap-` / `p`, which reads as an identifier with hyphens
    /// in it. Word joiners keep each part whole and a zero-width space after
    /// each dot gives the line somewhere to break. VoiceOver reads the plain
    /// identifier.
    init(identifier: String) {
        self = Text(verbatim: Self.wrappingAtDots(identifier))
            .accessibilityLabel(Text(verbatim: identifier))
    }

    /// `identifier` with a word joiner between the characters of each part
    /// and a zero-width space after each dot, so a line can break only there.
    static func wrappingAtDots(_ identifier: String) -> String {
        identifier.split(separator: ".", omittingEmptySubsequences: false)
            .map { $0.map(String.init).joined(separator: "\u{2060}") }
            .joined(separator: "\u{2060}.\u{200B}")
    }
}

/// A row's title with its current value at the trailing edge, the way a
/// settings row shows what something is set to.
///
/// At the accessibility sizes the value goes under the title instead. Side by
/// side, the two split the width between them: "Certificate" broke into three
/// pieces and the value was cut to its first few letters.
struct ValueRowLabel<Value: View>: View {

    let title: String
    @ViewBuilder var value: () -> Value

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                value()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                value()
            }
        }
    }
}
