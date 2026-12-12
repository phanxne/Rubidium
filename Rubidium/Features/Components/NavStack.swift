//
//  NavStack.swift
//  Rubidium
//
//  A navigation container that works on iOS 15: NavigationStack where the
//  system has it, NavigationView below.
//
//  `NavigationStack` is iOS 16, and iOS 16 dropped the iPhone 6s, 7, SE (1st
//  generation) and iPod touch 7 - a meaningful share of the devices people
//  sideload onto, since a phone Apple stopped updating is exactly the phone
//  someone wants to run unsigned code on. iOS 15 supports every device iOS 14
//  did, so this is the lowest target that costs nothing in reach.
//
//  `NavigationView` without an explicit style silently becomes a split view on
//  iPad and on landscape Plus-sized phones, which turns a pushed detail screen
//  into an empty column. `.stack` is what `NavigationStack` already does.
//

import SwiftUI

struct NavStack<Content: View>: View {

    @ViewBuilder var content: () -> Content

    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack {
                content()
            }
        } else {
            NavigationView {
                content()
            }
            .navigationViewStyle(.stack)
        }
    }
}

extension View {

    /// Pushes `destination` while `isPresented` is true: `navigationDestination`
    /// where the system has it, a hidden `NavigationLink` on iOS 15.
    ///
    /// The hidden link alone is not enough from iOS 16. Inside a
    /// `NavigationStack` it pushed in some places and silently did nothing in
    /// others - the Repositories sheet set its selection on every tap and never
    /// opened a repository.
    func pushDestination<Destination: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        modifier(PushDestination(isPresented: isPresented, destination: destination))
    }
}

private struct PushDestination<Destination: View>: ViewModifier {

    @Binding var isPresented: Bool
    let destination: () -> Destination

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.navigationDestination(isPresented: $isPresented, destination: destination)
        } else {
            content.background(
                NavigationLink(isActive: $isPresented, destination: destination) {
                    EmptyView()
                }
                .opacity(0)
            )
        }
    }
}
