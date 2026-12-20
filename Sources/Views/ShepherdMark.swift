import SwiftUI

struct ShepherdMark: View {
    let size: CGFloat

    private var logo: Image {
        #if SWIFT_PACKAGE
        Image("Shepherd", bundle: .module)
        #else
        Image("Shepherd")
        #endif
    }

    var body: some View {
        logo.resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
