//
//  DocumentPicker.swift
//  Rubidium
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
//  Rubidium-owned temporary location, so no security-scoped resource access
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
    /// Deletes the picked copies once `onPick` returns.
    ///
    /// `asCopy` writes a full copy of the file into the app's tmp, and nothing
    /// else ever clears it, so every imported IPA would leave a second
    /// multi-GB file behind. Only valid for callers that finish with the URL
    /// synchronously (importing copies it into app storage); a caller that
    /// keeps the path for later, or reads it asynchronously, must leave this
    /// off and call `removeCopies` itself when it is done.
    var removesCopiesAfterPick = false
    let onPick: ([URL]) -> Void

    /// Deletes picked copies. Only ever our own scratch copies; never a
    /// security-scoped URL that points at the user's file.
    static func removeCopies(_ urls: [URL]) {
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        for url in urls where url.standardizedFileURL.path.hasPrefix(tmp) {
            try? FileManager.default.removeItem(at: url)
        }
    }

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
        Coordinator(onPick: onPick, removesCopies: removesCopiesAfterPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        let removesCopies: Bool

        init(onPick: @escaping ([URL]) -> Void, removesCopies: Bool = false) {
            self.onPick = onPick
            self.removesCopies = removesCopies
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
            if removesCopies { DocumentPicker.removeCopies(urls) }
        }
    }
}
