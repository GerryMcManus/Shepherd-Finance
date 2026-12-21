import SwiftUI

/// Only the inline dog redraws at animation speed.
struct ShepherdFetch: View {
    let start: ContinuousClock.Instant

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            let duration = start.duration(to: .now).components
            let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
            Canvas { context, size in
                context.scaleBy(x: size.width / 375, y: size.height / 87.5)
                FetchScene(time: seconds.truncatingRemainder(dividingBy: 4.8)).draw(in: context)
            }
        }
        .background { WashingtonPark() }
    }
}

/// Transparent sky and feathered shores let the window supply the background.
private struct WashingtonPark: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { c, size in
            c.scaleBy(x: size.width / 375, y: size.height / 87.5)
            let sage = Color(red: 0.33, green: 0.61, blue: 0.52)
            let water = Color(red: 0.36, green: 0.64, blue: 0.76)
            let ink = ShepherdPalette.secondary

            c.oval(105, 32, 17, 17, ShepherdPalette.sunset.opacity(0.68))
            var ridge = Path()
            ridge.move(to: CGPoint(x: 30, y: 50))
            ridge.addCurve(to: CGPoint(x: 152, y: 22),
                           control1: CGPoint(x: 102, y: 48), control2: CGPoint(x: 112, y: 32))
            ridge.addQuadCurve(to: CGPoint(x: 185, y: 32), control: CGPoint(x: 169, y: 34))
            ridge.addQuadCurve(to: CGPoint(x: 339, y: 51), control: CGPoint(x: 204, y: 24))
            c.fill(ridge, with: .linearGradient(Gradient(colors: [ink.opacity(0.37), .clear]),
                                              startPoint: CGPoint(x: 152, y: 22), endPoint: CGPoint(x: 152, y: 51)))

            // Smith Lake, distant tree line and a few slivers of reflected light.
            c.oval(188, 52, 172, 10, water.opacity(0.23))
            for (x, radius) in [(52.0, 29.0), (83, 19), (151, 42), (197, 24), (303, 38), (332, 25)] {
                c.oval(x, 46, radius, radius * 0.22, sage.opacity(0.42))
                c.oval(x + 7, 43, radius * 0.42, radius * 0.28, sage.opacity(0.35))
            }
            c.oval(110, 54, 16, 1.4, ShepherdPalette.sunset.opacity(0.65))
            c.oval(98, 59, 9, 0.9, ShepherdPalette.sunset.opacity(0.5))
            c.oval(197, 57, 35, 1, water.opacity(0.45))

            // Boathouse roof and open columns, with the surface showing through.
            c.polygon([(215,34),(232,26),(263,26),(279,34)],
                      ShepherdPalette.accent.opacity(0.68))
            for x in stride(from: 224.0, through: 270, by: 11.5) {
                c.oval(x, 41, 1.6, 8, ink.opacity(0.72))
            }
            c.oval(247, 49, 40, 1.8, ink.opacity(0.62))
            c.oval(248, 53, 27, 1.1, ShepherdPalette.accent.opacity(0.34))
            c.oval(192, 79, 178, 3, sage.opacity(0.32))
        }
        .mask {
            LinearGradient(colors: [.clear, .black, .black, .black, .black, .clear],
                           startPoint: .leading, endPoint: .trailing)
        }
        .opacity(scheme == .dark ? 0.85 : 0.75)
    }
}

private struct FetchScene {
    let time: Double
    let ink = ShepherdPalette.midnight
    let white = ShepherdPalette.cream
    let copper = Color(red: 0.85, green: 0.34, blue: 0.12)
    let sun = Color(red: 0.97, green: 0.25, blue: 0.08)

    func progress(_ a: Double, _ b: Double) -> Double {
        min(1, max(0, (time - a) / (b - a)))
    }

    func draw(in canvas: GraphicsContext) {
        let chase = progress(0.18, 1.8)
        let back = progress(2.5, 4.2)
        let x = 70 + 235 * (chase - back)
        let jump = 13 * sin(.pi * progress(1.5, 2.1))
        let stride = (chase + back) * 8 * Double.pi
        let y = 58 - jump - 4 * abs(sin(stride))
        let direction: Double = time >= 2.32 && time < 4.58 ? -1 : 1

        canvas.oval(x, 83, 35 - jump, 2, ShepherdPalette.secondary.opacity(0.25))
        var dog = canvas
        dog.translateBy(x: x, y: y)
        dog.scaleBy(x: direction, y: 1)
        drawDog(in: dog, stride: stride)

        let ball: CGPoint
        if time < 1.8 {
            let toss = progress(0, 1.25)
            let bounce = progress(1.25, 1.8)
            ball = CGPoint(x: 16 + 338 * time / 1.8,
                           y: 74 - 252 * toss * (1 - toss) - 40 * bounce * (2 - bounce))
        } else if time < 4.2 {
            ball = CGPoint(x: x + direction * 49, y: y - 11)
        } else {
            let drop = progress(4.2, 4.5)
            ball = CGPoint(x: 21 - 5 * drop, y: 47 + 27 * drop * drop)
        }
        canvas.oval(ball.x, ball.y, 9, 9, ink)
        canvas.oval(ball.x, ball.y, 7, 7, sun)
        canvas.oval(ball.x - 2, ball.y - 2, 2.3, 2.3, white)
    }

    func drawDog(in c: GraphicsContext, stride: Double) {
        let running = (time > 0.18 && time < 1.8) || (time > 2.5 && time < 4.2)
        if running {
            c.polygon([(-69,6),(-31,3),(-34,6)], sun)
            c.polygon([(-54,11),(-39,9),(-41,11)], copper)
        }

        var tail = c
        tail.translateBy(x: -21, y: -5)
        tail.rotate(by: .radians(0.2 * sin(11 * time)))
        tail.polygon([(2,-4),(-18,-6),(-44,-16),(-34,-5),(-40,-6),(-23,3),(1,5)], ink)
        tail.polygon([(1,-2),(-18,-3),(-32,-9),(-23,0),(0,2)], copper)
        tail.polygon([(-35,-10),(-19,-4),(-24,-4),(-19,0),(-29,-4)], white)

        // Stagger the two sides of the gallop, folding the paws under the body on recovery.
        for side in [-1.0, 1.0] {
            for hip in [-19.0, 18.0] {
                let phase = stride + side * 0.55
                let swing = running ? sin(phase) : 0
                let reach = swing * (hip < 0 ? -1 : 1)
                let foot = hip + 23 * reach + 4 * side
                let height = 22 - 11 * abs(swing) - 5 * max(0, -swing)
                let knee = hip + 10 * reach + (hip < 0 ? 4 : -4)
                var limb = Path()
                limb.move(to: CGPoint(x: hip, y: 1))
                limb.addLine(to: CGPoint(x: knee, y: 12))
                limb.addLine(to: CGPoint(x: foot, y: height))
                limb.addLine(to: CGPoint(x: foot + 4, y: height))
                let fur = side < 0 ? Color(red: 0.41, green: 0.44, blue: 0.63) : white
                for (width, color) in [(7.5, ink), (3.5, fur)] {
                    c.stroke(limb, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                }
            }
        }

        // Angular ink shadows, tucked waist, white ruff and a swept-back ear.
        c.polygon([(-29,-3),(-21,-11),(-4,-10),(13,-12),(27,-19),(31,-7),(22,9),
                   (12,10),(-6,4),(-15,6),(-23,11)], ink)
        c.polygon([(-26,-2),(-20,-8),(14,-9),(18,6),(-6,1),(-17,2),(-22,7)], copper)
        c.polygon([(-14,-3),(11,1),(14,6),(-2,2)], ink)
        c.polygon([(9,-10),(26,-19),(30,-7),(21,7),(15,9),(16,4),(10,4),(14,-2)], white)
        c.polygon([(18,-17),(29,-27),(37,-24),(41,-17),(49,-15),(45,-8),(29,-5),(24,-8)], ink)
        c.polygon([(22,-16),(30,-24),(36,-21),(39,-15),(46,-14),(42,-10),(29,-8)], white)
        c.polygon([(22,-17),(30,-24),(36,-21),(38,-15),(30,-12)], copper)
        c.oval(35, -18, 2.5, 2.3, ink)
        c.oval(46, -15, 3, 2.3, ink)
        var ear = c
        ear.translateBy(x: 28, y: -23)
        ear.rotate(by: .radians(0.22 * sin(stride)))
        ear.polygon([(3,0),(-6,-5),(-20,-4),(-12,0),(-15,2),(-2,7)], ink)
        ear.polygon([(0,0),(-12,-2),(-5,3)], copper)
    }
}

private extension GraphicsContext {
    func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ color: Color) {
        fill(Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)), with: .color(color))
    }

    func polygon(_ points: [(Double, Double)], _ color: Color) {
        var path = Path()
        path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        fill(path, with: .color(color))
    }
}
