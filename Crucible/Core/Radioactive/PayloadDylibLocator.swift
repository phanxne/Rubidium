//
//  PayloadDylibLocator.swift
//  Crucible
//
//  Resolves the on-disk path of RadioactivePayloadKit.dylib, the same way
//  TweakStore resolves an imported tweak's dylib: as a plain file URL to
//  hand zsign, never loaded into Crucible's own process.
//

import Foundation

enum PayloadDylibLocator {
    static var url: URL? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("RadioactivePayloadKit.dylib")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
