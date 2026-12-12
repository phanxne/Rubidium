//
//  EmptyStateView.swift
//  Rubidium
//
//  ContentUnavailableView where the system has it (iOS 17+), and a look-alike
//  below that.
//

import SwiftUI

struct EmptyStateView<Actions: View>: View {

    /// The glyph is deliberately larger than any text style, so it cannot be
    /// one - but it still has to grow with the rest of the interface. Anchored
    /// to Large Title so it scales in step with a heading rather than at its
    /// own rate.
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 46

    let icon: String
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    init(icon: String,
         title: String,
         message: String,
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.icon = icon
        self.title = title
        self.message = message
        self.actions = actions
    }

    @ViewBuilder var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label(title, systemImage: icon)
            } description: {
                Text(message)
            } actions: {
                actions()
            }
        } else {
            fallback
        }
    }

    private var fallback: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                // Regular rather than Light: weights below Regular are
                // discouraged, most of all at small sizes.
                .font(.system(size: iconSize))
                .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            actions()
                .padding(.top, 4)
        }
        .frame(maxWidth: 340)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Badges

/// Red / amber / green pill for certificate expiry.
struct ExpiryBadge: View {

    let status: StoredCertificate.Status

    var body: some View {
        // One line, always: "3d left" broken over two lines read as "3d"
        // and "left" at the accessibility sizes.
        Text(label)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var label: String {
        switch status {
        case .expired:                    return "Expired"
        case .expiringSoon(let days):     return days <= 0 ? "Expires today" : "\(days)d left"
        case .valid(let days):            return "\(days)d left"
        case .unknown:                    return "Unknown"
        }
    }

    private var color: Color {
        switch status {
        case .expired:      return .red
        case .expiringSoon: return .orange
        case .valid:        return .green
        case .unknown:      return .secondary
        }
    }
}

/// Key/value row used throughout the detail screens.
struct DetailRow: View {
    let label: String
    let value: String
    var monospaced = false

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            // Side by side, the value's priority squeezed the label to one
            // letter a line at these sizes. Stacked, both get the full width.
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(monospaced ? .callout.monospaced() : .callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(value)
                    .multilineTextAlignment(.trailing)
                    .font(monospaced ? .callout.monospaced() : .callout)
                    // A long value (a bundle identifier, a repository name) wraps
                    // onto a second line and may shrink a little, instead of being
                    // cut to "com.readdle.ReaddleD…" with the rest unreadable.
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .textSelection(.enabled)
            }
        }
    }
}
