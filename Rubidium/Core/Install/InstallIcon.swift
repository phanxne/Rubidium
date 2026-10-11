//
//  InstallIcon.swift
//  Rubidium
//
//  The two placeholder images an install manifest points at.
//
//  The manifest lists a display image and a full-size image alongside the
//  package, and the installer fetches them to draw its prompt. They are not
//  the app's icon - the installed app brings its own - so each is a flat square
//  of the accent colour, which is what Feather serves too. Omitting them leaves
//  the installer to carry on without, and Feather's manifests, which are known
//  to install on the same devices, never omit them.
//

import UIKit

enum InstallIcon {

    /// The sizes the manifest names: 57pt for the display image, 512pt for the
    /// full-size one.
    static let displaySide: CGFloat = 57
    static let fullSide: CGFloat = 512

    static func png(side: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        // Exactly side x side pixels, not scaled up by the screen.
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side),
                                               format: format)
        let image = renderer.image { context in
            UIColor.tintColor.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        return image.pngData() ?? Data()
    }
}
