//
//  DocumentPicker.swift
//  Crucible
//
//  UIKit-backed replacement for SwiftUI's .fileImporter.
//
//  .fileImporter has been unreliable in practice: single-selection mode
//  didn't respond to a tap at all, and switching to multi-selection to work
//  around that left the "Open" button doing nothing. Driving
//  UIDocumentPickerViewController directly sidesteps whatever is going wrong
//  in SwiftUI's bridging layer, and as a side benefit gives direct access to
//  set the picker's tint color to the app's accent instead of the system
//  default blue.
//
//  asCopy: true means the URLs handed back are already copies in a
//  Crucible-owned temporary location, so no security-scoped resource access
//  is needed for them (existing call sites still bracket with
//  start/stopAccessingSecurityScopedResource for other URL sources, and
//  those calls are harmless no-ops on a URL that isn't security-scoped).
//

import SwiftUI
import UniformTypeIdentifiers

struct DocumentPicker: UIViewControllerRepresentable {

    let contentTypes: [UTType]
    var allowsMultipleSelection = false
    var tintColor: UIColor?
    let onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        controller.allowsMultipleSelection = allowsMultipleSelection
        controller.delegate = context.coordinator
        if let tintColor { controller.view.tintColor = tintColor }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        if let tintColor { uiViewController.view.tintColor = tintColor }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}
