import AutoAnalystCore
import SwiftUI

// MARK: - Two-thumb range slider

/// A horizontal slider with two thumbs. Values snap to `step`.
@MainActor
struct RangeSlider: View {
    @Binding var lower: Double
    @Binding var upper: Double
    let bounds: ClosedRange<Double>
    var step: Double? = nil

    private let thumb: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width - thumb, 1)
            let span = max(bounds.upperBound - bounds.lowerBound, .ulpOfOne)
            let xLo = CGFloat((min(max(lower, bounds.lowerBound), bounds.upperBound) - bounds.lowerBound) / span) * width
            let xHi = CGFloat((min(max(upper, bounds.lowerBound), bounds.upperBound) - bounds.lowerBound) / span) * width

            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25)).frame(height: 4).padding(.horizontal, thumb / 2)
                Capsule().fill(Color.accentColor)
                    .frame(width: max(xHi - xLo, 0), height: 4)
                    .offset(x: xLo + thumb / 2)
                knob.offset(x: xLo)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                        lower = min(value(at: g.location.x - thumb / 2, width: width, span: span), upper)
                    })
                knob.offset(x: xHi)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                        upper = max(value(at: g.location.x - thumb / 2, width: width, span: span), lower)
                    })
            }
            .frame(height: geo.size.height)
        }
        .frame(height: 22)
    }

    private var knob: some View {
        Circle()
            .fill(.white)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
            .shadow(radius: 1, y: 1)
            .frame(width: thumb, height: thumb)
    }

    private func value(at x: CGFloat, width: CGFloat, span: Double) -> Double {
        let fraction = Double(min(max(x / width, 0), 1))
        var v = bounds.lowerBound + fraction * span
        let s = step ?? Self.niceStep(span)
        v = (v / s).rounded() * s
        return min(max(v, bounds.lowerBound), bounds.upperBound)
    }

    static func niceStep(_ span: Double) -> Double {
        let raw = span / 200
        let mag = pow(10, floor(log10(raw)))
        for m in [1.0, 2.0, 5.0, 10.0] where raw <= m * mag { return m * mag }
        return 10 * mag
    }
}

// MARK: - Flow layout for chips

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

@MainActor
struct Chip: View {
    let text: String
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(selected ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Small building blocks

@MainActor
struct StatTile: View {
    let title: String
    let value: String
    var detail: String? = nil
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).foregroundStyle(tint).monospacedDigit()
            if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}

@MainActor
struct SectionCard<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

@MainActor
struct DisclaimerBanner: View {
    var body: some View {
        Label("Research and education only. Not financial advice. Projections are hypothetical and can be wrong.",
              systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }
}

@MainActor
struct LoadingOrError<T, Content: View>: View {
    let state: Loadable<T>
    @ViewBuilder var content: (T) -> Content

    var body: some View {
        switch state {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 60)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .loaded(let value):
            content(value)
        }
    }
}

enum Loadable<T> {
    case idle, loading, loaded(T), failed(String)

    var value: T? { if case .loaded(let v) = self { return v }; return nil }
}

// MARK: - Formatting

enum Fmt {
    static func price(_ v: Double?, currency: String? = "USD") -> String {
        guard let v else { return "–" }
        let f = NumberFormatter()
        // Same number style as the rest of the app ("$27.52", not "27,52 USD" on a Polish Mac).
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .currency
        f.currencyCode = currency ?? "USD"
        f.maximumFractionDigits = v < 10 ? 3 : 2
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.2f", v)
    }

    static func percent(_ v: Double?, signed: Bool = true) -> String {
        guard let v else { return "–" }
        return String(format: signed ? "%+.2f%%" : "%.1f%%", v)
    }

    static func bigUSD(_ v: Double?) -> String {
        guard let v else { return "–" }
        return ParameterUnit.millions.format(v / 1_000_000)
    }

    static func date(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }

    static func param(_ id: ParameterID, _ v: Double?) -> String {
        guard let v else { return "–" }
        return id.definition.unit.format(v)
    }

    /// Green for gains, red for losses (same as `Color.change`).
    static func change(_ v: Double?) -> Color { Color.change(v) }
}

extension Color {
    static func change(_ v: Double?) -> Color {
        guard let v else { return .secondary }
        return v >= 0 ? .green : .red
    }
}

extension Loadable: Sendable where T: Sendable {}

enum ChartDomain {
    /// A y-axis range around `values` that is at least `minimumSpan` tall, so a nearly flat series
    /// isn't stretched into a zigzag (and the axis doesn't fall back to scientific notation).
    static func padded(_ values: [Double], minimumSpan: Double) -> ClosedRange<Double> {
        guard let lo = values.min(), let hi = values.max(), lo.isFinite, hi.isFinite else { return 0...1 }
        let span = max(hi - lo, minimumSpan)
        let mid = (lo + hi) / 2
        let pad = span * 0.08
        return (mid - span / 2 - pad)...(mid + span / 2 + pad)
    }
}
