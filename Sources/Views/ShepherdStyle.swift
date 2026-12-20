import SwiftUI

enum ShepherdPalette {
    static let midnight = Color(red: 0.067, green: 0.087, blue: 0.151)
    static let cream = Color(red: 1, green: 0.949, blue: 0.853)
    static let sunset = Color(red: 1, green: 0.514, blue: 0.311)
    static let canvas = adaptive(0xF6F5F1, 0x141925)
    static let surface = adaptive(0xFFFFFF, 0x1D2433)
    static let ink = adaptive(0x171D30, 0xF6F3ED)
    static let secondary = adaptive(0x60697A, 0xB3BCCD)
    static let rule = adaptive(0xE4E4E3, 0x343D50)
    static let accent = adaptive(0xBB3F12, 0xFF925E)
    static let inflow = adaptive(0x177562, 0x6ED1B2)

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

extension View {
    func shepherdPanel(padding: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return self.padding(padding)
            .background(ShepherdPalette.surface, in: shape)
            .overlay(shape.strokeBorder(ShepherdPalette.rule, lineWidth: 1).allowsHitTesting(false))
    }
}

struct PageHeader<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 30, weight: .semibold, design: .serif))
                .foregroundStyle(ShepherdPalette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            actions
        }
        .frame(minHeight: 40)
    }
}

struct LedgerPlaceholder<Actions: View>: View {
    let artwork: Image
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            artwork.resizable().scaledToFit()
                .frame(width: 140, height: 140)
                .accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold))
            Text(detail)
                .foregroundStyle(ShepherdPalette.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 345)
                .fixedSize(horizontal: false, vertical: true)
            actions.padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .shepherdPanel()
    }
}

struct ShepherdActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 15)
            .frame(minHeight: 35)
            .background(Color(red: 0.75, green: 0.235, blue: 0.075),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .brightness(configuration.isPressed ? -0.09 : hovered && enabled ? 0.04 : 0)
            .opacity(enabled ? 1 : 0.52)
            .onHover { hovered = $0 }
    }
}
