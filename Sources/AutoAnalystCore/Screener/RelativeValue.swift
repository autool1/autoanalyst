import Foundation

/// How a company's valuation compares with peers' given its fundamentals: a regression of the (log)
/// multiple on growth and margins across the sector; the gap is how far the company sits from the fit.
public enum RelativeValue {
    public struct Fit: Hashable, Sendable {
        /// log(multiple) = intercept + slope × x.
        public let intercept: Double
        public let slope: Double
        public let rSquared: Double
        public let count: Int
        public func fitted(_ x: Double) -> Double { exp(intercept + slope * x) }
    }

    public struct Point: Hashable, Sendable, Identifiable {
        public var id: String { ticker }
        public let ticker: String
        public let name: String
        public let x: Double
        public let y: Double
        public let fitted: Double
        /// % above (+) or below (−) the multiple the fit predicts.
        public var gapPercent: Double { (y / fitted - 1) * 100 }
    }

    /// Fewer peers than this in a sector → the whole universe is used instead.
    public static let minimumPeers = 12

    /// Values clipped to the 5th–95th percentile, so a few extremes don't steer the line.
    static func winsorized(_ values: [Double]) -> (lo: Double, hi: Double)? {
        guard values.count >= 5 else { return nil }
        let s = values.sorted()
        return (s[Int(Double(s.count - 1) * 0.05)], s[Int(Double(s.count - 1) * 0.95)])
    }

    static func ols(_ xs: [Double], _ ys: [Double]) -> (intercept: Double, slope: Double, r2: Double)? {
        let n = Double(xs.count)
        guard xs.count >= 3, xs.count == ys.count else { return nil }
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        let sxx = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        guard sxx > 1e-12 else { return nil }
        let sxy = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }
        let slope = sxy / sxx, intercept = my - slope * mx
        let sst = ys.reduce(0) { $0 + ($1 - my) * ($1 - my) }
        let sse = zip(xs, ys).reduce(0) { $0 + pow($1.1 - (intercept + slope * $1.0), 2) }
        return (intercept, slope, sst > 0 ? 1 - sse / sst : 0)
    }

    /// Ordinary least squares with an intercept and two regressors (normal equations).
    static func ols2(_ x1: [Double], _ x2: [Double], _ y: [Double]) -> (b0: Double, b1: Double, b2: Double)? {
        let n = Double(y.count)
        guard y.count >= 5 else { return nil }
        let m1 = x1.reduce(0, +) / n, m2 = x2.reduce(0, +) / n, my = y.reduce(0, +) / n
        var s11 = 0.0, s22 = 0.0, s12 = 0.0, s1y = 0.0, s2y = 0.0
        for i in y.indices {
            let a = x1[i] - m1, b = x2[i] - m2, c = y[i] - my
            s11 += a * a; s22 += b * b; s12 += a * b; s1y += a * c; s2y += b * c
        }
        let det = s11 * s22 - s12 * s12
        guard abs(det) > 1e-12 else { return nil }
        let b1 = (s1y * s22 - s2y * s12) / det, b2 = (s2y * s11 - s1y * s12) / det
        return (my - b1 * m1 - b2 * m2, b1, b2)
    }

    /// The scatter for one sector (or all, with nil): multiple `y` against fundamental `x`, with its fitted line.
    public static func map(_ universe: [UniverseEntry], sector: String?, x: ParameterID, y: ParameterID) -> (fit: Fit, points: [Point])? {
        let rows = universe.filter { sector == nil || $0.sector == sector }.compactMap { e -> (UniverseEntry, Double, Double)? in
            guard let xv = e.value(x), let yv = e.value(y), xv.isFinite, yv.isFinite, yv > 0 else { return nil }
            return (e, xv, yv)
        }
        guard let xr = winsorized(rows.map(\.1)), let yr = winsorized(rows.map(\.2)) else { return nil }
        let clipped = rows.map { ($0.0, min(max($0.1, xr.lo), xr.hi), min(max($0.2, yr.lo), yr.hi)) }
        guard let f = ols(clipped.map(\.1), clipped.map { log($0.2) }) else { return nil }
        let fit = Fit(intercept: f.intercept, slope: f.slope, rSquared: f.r2, count: clipped.count)
        let points = rows.map { e, xv, yv in
            Point(ticker: e.ticker, name: e.name, x: xv, y: yv, fitted: fit.fitted(min(max(xv, xr.lo), xr.hi)))
        }
        return (fit, points)
    }

    /// Writes `relativeValueGap` for every company with EV/Sales, revenue growth and operating margin:
    /// its EV/Sales against what growth and margin predict among sector peers (the whole universe when a
    /// sector has fewer than `minimumPeers` companies with data).
    public static func annotate(_ universe: [UniverseEntry]) -> [UniverseEntry] {
        let key = ParameterID.relativeValueGap.rawValue
        func usable(_ e: UniverseEntry) -> (g: Double, m: Double, v: Double)? {
            guard let g = e.value(.revenueGrowth3Y) ?? e.value(.revenueGrowthYoY), let m = e.value(.operatingMargin),
                  let v = e.value(.evToSales), v > 0, g.isFinite, m.isFinite, v.isFinite else { return nil }
            return (g, m, v)
        }
        struct Model { let b0, b1, b2: Double; let g, m: (lo: Double, hi: Double) }
        func model(_ entries: [UniverseEntry]) -> Model? {
            let rows = entries.compactMap(usable)
            guard rows.count >= minimumPeers, let gr = winsorized(rows.map(\.g)), let mr = winsorized(rows.map(\.m)),
                  let vr = winsorized(rows.map(\.v)) else { return nil }
            let g = rows.map { min(max($0.g, gr.lo), gr.hi) }, m = rows.map { min(max($0.m, mr.lo), mr.hi) }
            let v = rows.map { log(min(max($0.v, vr.lo), vr.hi)) }
            guard let b = ols2(g, m, v) else { return nil }
            return Model(b0: b.b0, b1: b.b1, b2: b.b2, g: gr, m: mr)
        }
        let overall = model(universe)
        var bySector: [String: Model] = [:]
        for (sector, entries) in Dictionary(grouping: universe, by: { $0.sector ?? "" }) where !sector.isEmpty {
            if let m = model(entries) { bySector[sector] = m }
        }
        return universe.map { e in
            var c = e
            c.values[key] = nil
            guard let u = usable(e), let m = bySector[e.sector ?? ""] ?? overall else { return c }
            let predicted = exp(m.b0 + m.b1 * min(max(u.g, m.g.lo), m.g.hi) + m.b2 * min(max(u.m, m.m.lo), m.m.hi))
            c.values[key] = max(-95, min(500, (u.v / predicted - 1) * 100))
            return c
        }
    }

    /// Fundamentals and multiples offered on the map.
    public static let xChoices: [ParameterID] = [.revenueGrowth3Y, .revenueGrowthYoY, .epsGrowth3Y, .operatingMargin, .grossMargin, .roe, .roi]
    public static let yChoices: [ParameterID] = [.evToSales, .evToEBITDA, .peTTM, .priceToFCF, .priceToBook]
}
