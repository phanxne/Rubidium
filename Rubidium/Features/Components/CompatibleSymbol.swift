import UIKit

/// SF Symbols that are newer than iOS 15, each with a stand-in iOS 15 has.
///
/// A symbol the running iOS doesn't have draws nothing at all, not even a
/// placeholder: on iOS 17 the Discover tab showed its label with no icon above
/// it, and the empty Discover screen had a gap where its picture belongs.
/// Write any symbol newer than iOS 15 as `CompatibleSymbol.name("…")` and add
/// it to `standIns`. `CompatibleSymbolTests` fails on an older simulator when a
/// symbol is used bare.
enum CompatibleSymbol {

    /// Symbol, the iOS version that added it in a comment, and what older
    /// versions draw instead.
    static let standIns: [String: String] = [
        "text.rectangle.page": "doc.text.image",        // iOS 18
        "iphone.gen1": "iphone.homebutton",             // iOS 16.1
        "iphone.gen2": "iphone",                        // iOS 16.1
        "iphone.gen3": "iphone",                        // iOS 16.1
        "globe.desk": "globe.americas",                 // iOS 16
        "globe.desk.fill": "globe.americas.fill",       // iOS 16
        "medal.fill": "rosette",                        // iOS 16
        "syringe": "puzzlepiece.extension",             // iOS 16
        "figure.and.child.holdinghands": "person.2.fill", // iOS 16
    ]

    /// `name` where this iOS has it, otherwise its stand-in.
    static func name(_ name: String) -> String {
        guard let standIn = standIns[name], UIImage(systemName: name) == nil else {
            return name
        }
        return standIn
    }
}
