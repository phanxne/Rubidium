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
