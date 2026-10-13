//
//  InstallSafari.swift
//  Rubidium
//
//  Shows the install page in Safari's own view, as Feather does in Semi Local
//  mode.
//
//  The page is served by this app and does one thing: send the browser to the
//  `itms-services://` link. It goes through Safari rather than being opened
//  directly because that is how Feather hands it over, and it is the mode
//  known to work.
//

import SafariServices
import UIKit

@MainActor
enum InstallSafari {

    private static var controller: SFSafariViewController?

    /// Presents `url` over whatever is frontmost. False when there is nothing to
    /// present over.
    @discardableResult
    static func present(_ url: URL) -> Bool {
        dismiss()
        guard let top = topViewController() else { return false }
        let safari = SFSafariViewController(url: url)
        top.present(safari, animated: true)
        controller = safari
        return true
    }

    /// Closes it: the install has started, or ended, and Rubidium's own screen
    /// should be the one in front.
    static func dismiss() {
        controller?.presentingViewController?.dismiss(animated: true)
        controller = nil
    }

    private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
