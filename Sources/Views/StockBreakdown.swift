import SwiftUI

struct StockBreakdown: View {
    let categories: [AllocationSlice]
    @State private var category: String?
    @State private var highlighted: String?
    @State private var pinned: String?

    private var group: AllocationSlice? { categories.first { $0.label == category } }

    var body: some View {
        let slices = group?.members ?? categories
        let total = slices.reduce(Decimal.zero) { $0 + $1.value }
        let parts = segments(slices, total: total)
        let focus = parts.first { $0.id == (highlighted ?? pinned) }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if group != nil {
                    Button("All categories", systemImage: "chevron.left") { navigate(to: nil) }
                        .buttonStyle(.link)
                    Divider().frame(height: 17)
                }
                Text(group?.label ?? "Stocks by sector").font(.title2.weight(.semibold))
                Spacer()
                Text(total.usd).monospacedDigit().font(.headline)
            }
            if parts.isEmpty {
                Text("No stock or fund positions to chart. Cash and fixed income are excluded.")
                    .foregroundStyle(ShepherdPalette.secondary)
            } else {
                Text(group == nil ? "Select a slice or category to see its holdings." :
                        "Holdings by market value, largest first. Percentages are within this category.")
                    .foregroundStyle(ShepherdPalette.secondary).font(.callout)
                HStack(alignment: .top, spacing: 18) {
                    ZStack {
                        ForEach(parts) { part in
                            let wedge = RingSlice(start: part.start, end: part.end)
                            wedge.fill(part.color)
                                .overlay(wedge.stroke(ShepherdPalette.surface, lineWidth: parts.count > 1 ? 1.5 : 0))
                                .opacity(focus == nil || focus?.id == part.id ? 1 : 0.55)
                                .accessibilityHidden(true)
                        }
                        VStack(spacing: 4) {
                            Text(focus?.id ?? (group == nil ? "Categories" : "Holdings"))
                                .font(.callout.weight(.medium)).foregroundStyle(ShepherdPalette.secondary)
                                .multilineTextAlignment(.center).lineLimit(2)
                            Text(focus?.weight.percent ?? String(parts.count))
                                .font(.system(size: 24, weight: .semibold, design: .rounded))
                            if let focus { Text(focus.slice.value.usd).font(.caption) }
                        }
                        .frame(width: 105).minimumScaleFactor(0.7).allowsHitTesting(false)
                    }
                    .frame(width: Self.diameter, height: Self.diameter)
                    .contentShape(Circle())
                    .onTapGesture(coordinateSpace: .local) { point in
                        if let part = hit(point, in: parts) { select(part) }
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point): highlighted = hit(point, in: parts)?.id
                        case .ended: highlighted = nil
                        }
                    }
                    .padding(.vertical, 6)
                    VStack(spacing: 2) {
                        ForEach(parts) { part in
                            Button { select(part) } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(part.color).frame(width: 10, height: 10)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(part.id).fontWeight(.medium).lineLimit(2)
                                        Text(part.slice.detail).font(.caption).lineLimit(1)
                                            .foregroundStyle(ShepherdPalette.secondary)
                                    }
                                    Spacer(minLength: 2)
                                    Text(part.slice.value.usd).monospacedDigit()
                                    Text(part.weight.percent).monospacedDigit()
                                        .foregroundStyle(ShepherdPalette.secondary).frame(width: 52, alignment: .trailing)
                                    if group == nil {
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(7)
                                .background(focus?.id == part.id ? part.color.opacity(0.13) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(part.slice.detail)
                            .onHover { hover(part, $0) }
                        }
                    }.frame(maxWidth: .infinity)
                }
                .id(group?.label)
                if group == nil {
                    Divider()
                    Text("ETFs and mutual funds are grouped separately. Cash and fixed income are excluded.")
                        .font(.caption).foregroundStyle(ShepherdPalette.secondary)
                }
                if slices.contains(where: { $0.label == "Unclassified" }) || group?.label == "Unclassified" {
                    Text("Choose Refresh prices to load available sector classifications.")
                        .font(.callout).foregroundStyle(ShepherdPalette.accent)
                }
            }
        }
        .shepherdPanel()
        .onChange(of: categories.map(\.label)) {
            if group == nil { navigate(to: nil) }
        }
    }

    private static let diameter: CGFloat = 218

    private func hit(_ point: CGPoint, in parts: [Segment]) -> Segment? {
        let bounds = CGRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter)
        return parts.first { RingSlice(start: $0.start, end: $0.end).path(in: bounds).contains(point) }
    }

    private func hover(_ part: Segment, _ inside: Bool) {
        if inside { highlighted = part.id }
        else if highlighted == part.id { highlighted = nil }
    }

    private func select(_ part: Segment) {
        if group == nil { navigate(to: part.id) }
        else { pinned = pinned == part.id ? nil : part.id }
    }

    private func navigate(to label: String?) {
        highlighted = nil
        pinned = nil
        category = label
    }

    private struct Segment: Identifiable {
        var id: String { slice.label }
        let slice: AllocationSlice
        let weight, start, end: Double
        let color: Color
    }

    private func segments(_ slices: [AllocationSlice], total: Decimal) -> [Segment] {
        let colors: [Color] = [ShepherdPalette.inflow, .blue, ShepherdPalette.sunset, .purple,
                               .teal, .pink, .indigo, .yellow, .mint, .brown, .cyan, .red]
        var angle = -90.0
        return slices.enumerated().map { index, slice in
            let weight = (slice.value / total).number
            let start = angle
            angle += weight * 360
            let color = index < colors.count ? colors[index] :
                Color(hue: (Double(index) * 0.618).truncatingRemainder(dividingBy: 1), saturation: 0.55, brightness: 0.78)
            return Segment(slice: slice, weight: weight, start: start, end: angle, color: color)
        }
    }
}

struct RingSlice: Shape {
    let start, end: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(start), endAngle: .degrees(end), clockwise: false)
        path.addArc(center: center, radius: radius * 0.63, startAngle: .degrees(end), endAngle: .degrees(start), clockwise: true)
        path.closeSubpath()
        return path
    }
}
