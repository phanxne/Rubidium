//
//  SectionHeaderLabel.swift
//  Rubidium
//
//  A section heading that reads as a heading.
//
//  A stock `Section` header is small, grey and shouty - the caps treatment
//  iOS has used since Settings existed. This is the other convention: the
//  section's name at title weight in ink, with its count, when it has one,
//  beside it as a capsule rather than trailing text.
//

import SwiftUI

struct SectionHeaderLabel: View {

    let title: String
    /// Shown as a capsule beside the title. Nil for sections that are not
    /// counting anything.
    var count: Int?

    var body: some View {
        HStack {
            Text(title)
                .font(.title2)
                .fontWeight(.bold)
                // An explicit colour, not `.primary`: a header resolves the
                // hierarchical styles against its own secondary default and
                // the heading comes out grey.
                .foregroundColor(.primary)
            Spacer()
            if let count {
                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.4)
                    .background(Capsule().fill(Color(.quaternarySystemFill)))
            }
        }
        .textCase(nil)
        .offset(y: 2)
    }
}

/// The one action a sheet exists for, sitting at the bottom of it.
///
/// The system's prominent button - Liquid Glass on iOS 26, a filled capsule
/// before it - so the press state, the disabled look and Dynamic Type are the
/// OS's own.
struct SheetActionButton: View {

    let title: String
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .prominentCapsuleButton()
        .disabled(!isEnabled)
    }
}

/// The fade the sheet button sits on.
///
/// A stand-in for a real variable blur - clear at the top, solid at the
/// bottom - built by masking a material with a gradient. It cannot vary blur
/// radius per pixel the way the Core Image filter does, but it puts the same
/// soft edge between a scrolling form and the control pinned over it.
struct FadingBlur: View {

    var height: CGFloat = 80

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .mask(
                LinearGradient(colors: [.clear, .black, .black],
                               startPoint: .top,
                               endPoint: .bottom)
            )
            .frame(height: height)
            .allowsHitTesting(false)
    }
}
