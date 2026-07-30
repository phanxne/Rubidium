//
//  IPAIconReader.swift
//  Crucible
//
//  Pulls a loose icon PNG out of an IPA, for the Library rows' thumbnails.
//
//  This only finds icons stored as loose files in the app bundle, which is
//  common but not universal - apps built with an asset catalog pack their
//  icon into Assets.car instead, a compiled binary format this project has
//  no parser for. Returning nil there is the correct, expected outcome; the
//  caller falls back to a placeholder rather than treating it as an error.
//

import Foundation
import UIKit

enum IPAIconReader {

    static func iconData(ipa url: URL, candidates: [String]) -> Data? {
        for base in candidates {
            var bytes: UnsafeMutableRawPointer?
            var length = 0

            let status = base.withCString { cBase in
                crucible_copy_app_icon(url.path, cBase, &bytes, &length)
            }
            guard status == CRZOk.rawValue, let bytes, length > 0 else { continue }
            defer { crucible_free(bytes) }

            let data = Data(bytes: bytes, count: length)
            // Validate it actually decodes before trusting it - the bridge
            // only matches by filename, not by inspecting file contents.
            if UIImage(data: data) != nil { return data }
        }
        return nil
    }
}
