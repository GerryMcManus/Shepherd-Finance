import SwiftUI

@MainActor
enum ShepherdArtwork {
    static let portrait = image("Shepherd")
    static let overlook = image("Overlook")
    static let analyst = image("Analyst")
    static let statements = image("Statements")
    static let outlook = image("Outlook")
    static let caughtUp = image("CaughtUp")
    static let puzzled = image("Puzzled")
    static let head = image("Head")

    private static func image(_ name: String) -> Image {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        // These are individual PNGs in both builds, outside the asset catalog.
        if let url = bundle.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return Image(nsImage: image)
        }
        return Image(name, bundle: bundle)
    }
}

struct ShepherdMark: View {
    let size: CGFloat

    var body: some View {
        ShepherdArtwork.portrait.resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
