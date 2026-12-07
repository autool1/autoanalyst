import Foundation

/// Black–Scholes–Merton pricing for European options with a continuous dividend yield.
/// Free data has no option chains, so the app is a calculator: the user enters strike / expiry /
/// a market premium, volatility defaults to historical, and the rate comes from FRED.
public enum OptionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case call = "Call", put = "Put"
    public var id: String { rawValue }
}

public struct OptionInputs: Codable, Hashable, Sendable {
    public var spot: Double
    public var strike: Double
    /// Years to expiry.
    public var years: Double
    /// Annualised, as a fraction (0.25 = 25 %).
    public var volatility: Double
    /// Continuously-compounded risk-free rate, fraction.
    public var rate: Double
    public var dividendYield: Double

    public init(spot: Double, strike: Double, years: Double, volatility: Double, rate: Double, dividendYield: Double = 0) {
        self.spot = spot
        self.strike = strike
        self.years = years
        self.volatility = volatility
        self.rate = rate
        self.dividendYield = dividendYield
    }
}

public struct Greeks: Hashable, Sendable {
    public let price: Double
    public let delta: Double
    /// Per 1.00 move in the underlying.
    public let gamma: Double
    /// Per 1 percentage point of volatility.
    public let vega: Double
    /// Per calendar day.
    public let theta: Double
    /// Per 1 percentage point of rate.
    public let rho: Double
    /// Risk-neutral probability of finishing in the money, N(d2) / N(−d2).
    public let probabilityITM: Double
}

public enum BlackScholes {
    static func normCDF(_ x: Double) -> Double { 0.5 * erfc(-x / 2.0.squareRoot()) }
    static func normPDF(_ x: Double) -> Double { exp(-0.5 * x * x) / (2 * Double.pi).squareRoot() }

    public static func evaluate(_ kind: OptionKind, _ i: OptionInputs) -> Greeks {
        let S = i.spot, K = i.strike, T = max(i.years, 0), r = i.rate, q = i.dividendYield, v = max(i.volatility, 0)
        // At or past expiry, or zero vol: intrinsic value (discounted forward for zero vol).
        if T <= 0 || v <= 0 || S <= 0 || K <= 0 {
            let fwd = S * exp(-q * T), pvK = K * exp(-r * T)
            let intrinsic = kind == .call ? max(0, fwd - pvK) : max(0, pvK - fwd)
            let itm = kind == .call ? fwd > pvK : fwd < pvK
            return Greeks(price: intrinsic, delta: itm ? (kind == .call ? exp(-q * T) : -exp(-q * T)) : 0,
                          gamma: 0, vega: 0, theta: 0, rho: 0, probabilityITM: itm ? 1 : 0)
        }
        let sqrtT = T.squareRoot()
        let d1 = (log(S / K) + (r - q + v * v / 2) * T) / (v * sqrtT)
        let d2 = d1 - v * sqrtT
        let dfq = exp(-q * T), dfr = exp(-r * T)
        let gamma = dfq * normPDF(d1) / (S * v * sqrtT)
        let vega = S * dfq * normPDF(d1) * sqrtT / 100
        let common = -S * dfq * normPDF(d1) * v / (2 * sqrtT)
        switch kind {
        case .call:
            let price = S * dfq * normCDF(d1) - K * dfr * normCDF(d2)
            let theta = (common - r * K * dfr * normCDF(d2) + q * S * dfq * normCDF(d1)) / 365
            return Greeks(price: price, delta: dfq * normCDF(d1), gamma: gamma, vega: vega, theta: theta,
                          rho: K * T * dfr * normCDF(d2) / 100, probabilityITM: normCDF(d2))
        case .put:
            let price = K * dfr * normCDF(-d2) - S * dfq * normCDF(-d1)
            let theta = (common + r * K * dfr * normCDF(-d2) - q * S * dfq * normCDF(-d1)) / 365
            return Greeks(price: price, delta: -dfq * normCDF(-d1), gamma: gamma, vega: vega, theta: theta,
                          rho: -K * T * dfr * normCDF(-d2) / 100, probabilityITM: normCDF(-d2))
        }
    }

    /// Implied volatility from a market premium (bisection on a monotone function; robust for deep ITM/OTM).
    /// Returns nil when the premium is outside no-arbitrage bounds.
    public static func impliedVolatility(_ kind: OptionKind, premium: Double, _ i: OptionInputs) -> Double? {
        guard premium > 0, i.years > 0 else { return nil }
        var x = i
        x.volatility = 1e-6
        let lowerBound = evaluate(kind, x).price
        x.volatility = 5
        let upperBound = evaluate(kind, x).price
        guard premium > lowerBound, premium < upperBound else { return nil }
        var lo = 1e-6, hi = 5.0
        for _ in 0..<200 {
            let mid = (lo + hi) / 2
            x.volatility = mid
            if evaluate(kind, x).price < premium { lo = mid } else { hi = mid }
            if hi - lo < 1e-8 { break }
        }
        return (lo + hi) / 2
    }

    /// Annualised close-to-close volatility from the last `window` daily returns.
    public static func historicalVolatility(_ bars: [PriceBar], window: Int = 63) -> Double? {
        let closes = bars.sorted { $0.date < $1.date }.map(\.close).filter { $0 > 0 }
        guard closes.count > 2 else { return nil }
        let returns = zip(closes.dropFirst(), closes).map { log($0 / $1) }.suffix(window)
        guard returns.count >= 10 else { return nil }
        let mean = returns.reduce(0, +) / Double(returns.count)
        let variance = returns.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(returns.count - 1)
        return (variance * 252).squareRoot()
    }
}

// MARK: - Strategies (payoff at expiry)

public struct OptionLeg: Codable, Hashable, Sendable, Identifiable {
    public enum Instrument: String, Codable, CaseIterable, Sendable { case call = "Call", put = "Put", stock = "Stock" }
    public var id = UUID()
    public var instrument: Instrument
    /// Positive = long, negative = short. Option quantities are in contracts of `multiplier` shares.
    public var quantity: Double
    public var strike: Double
    /// Price paid (long) or received (short) per share. For stock: entry price.
    public var premium: Double

    public init(instrument: Instrument, quantity: Double, strike: Double, premium: Double) {
        self.instrument = instrument
        self.quantity = quantity
        self.strike = strike
        self.premium = premium
    }

    public func payoff(at s: Double, multiplier: Double = 100) -> Double {
        let perShare: Double
        switch instrument {
        case .call: perShare = max(0, s - strike) - premium
        case .put: perShare = max(0, strike - s) - premium
        case .stock: perShare = s - premium
        }
        return perShare * quantity * (instrument == .stock ? 1 : multiplier)
    }
}

public struct PayoffPoint: Hashable, Sendable, Identifiable {
    public var id: Double { price }
    public let price: Double
    public let profit: Double
}

public enum OptionStrategy: String, CaseIterable, Sendable, Identifiable {
    case longCall = "Long call", longPut = "Long put", coveredCall = "Covered call", protectivePut = "Protective put"
    case bullCallSpread = "Bull call spread", bearPutSpread = "Bear put spread", straddle = "Long straddle", strangle = "Long strangle"
    case ironCondor = "Short iron condor"
    public var id: String { rawValue }

    /// Builds legs priced with Black–Scholes around the current spot.
    public func legs(spot: Double, years: Double, volatility: Double, rate: Double, dividendYield: Double) -> [OptionLeg] {
        func k(_ pct: Double) -> Double { Self.roundStrike(spot * (1 + pct / 100)) }
        func price(_ kind: OptionKind, _ strike: Double) -> Double {
            BlackScholes.evaluate(kind, OptionInputs(spot: spot, strike: strike, years: years, volatility: volatility,
                                                     rate: rate, dividendYield: dividendYield)).price
        }
        func call(_ q: Double, _ pct: Double) -> OptionLeg { let s = k(pct); return OptionLeg(instrument: .call, quantity: q, strike: s, premium: price(.call, s)) }
        func put(_ q: Double, _ pct: Double) -> OptionLeg { let s = k(pct); return OptionLeg(instrument: .put, quantity: q, strike: s, premium: price(.put, s)) }
        let stock = OptionLeg(instrument: .stock, quantity: 100, strike: spot, premium: spot)
        switch self {
        case .longCall: return [call(1, 0)]
        case .longPut: return [put(1, 0)]
        case .coveredCall: return [stock, call(-1, 5)]
        case .protectivePut: return [stock, put(1, -5)]
        case .bullCallSpread: return [call(1, 0), call(-1, 10)]
        case .bearPutSpread: return [put(1, 0), put(-1, -10)]
        case .straddle: return [call(1, 0), put(1, 0)]
        case .strangle: return [call(1, 5), put(1, -5)]
        case .ironCondor: return [put(1, -15), put(-1, -7), call(-1, 7), call(1, 15)]
        }
    }

    public static func roundStrike(_ x: Double) -> Double {
        let step: Double = x < 25 ? 0.5 : x < 100 ? 1 : x < 250 ? 2.5 : 5
        return (x / step).rounded() * step
    }
}

public enum Payoff {
    public static func curve(_ legs: [OptionLeg], around spot: Double, rangePct: Double = 40, points: Int = 121) -> [PayoffPoint] {
        let lo = max(0.01, spot * (1 - rangePct / 100)), hi = spot * (1 + rangePct / 100)
        return (0..<points).map { n in
            let s = lo + (hi - lo) * Double(n) / Double(points - 1)
            return PayoffPoint(price: s, profit: legs.reduce(0) { $0 + $1.payoff(at: s) })
        }
    }

    /// Prices where profit crosses zero (linear interpolation on the curve).
    public static func breakevens(_ curve: [PayoffPoint]) -> [Double] {
        zip(curve, curve.dropFirst()).compactMap { a, b in
            guard (a.profit < 0) != (b.profit < 0), b.profit != a.profit else { return nil }
            return a.price + (b.price - a.price) * (-a.profit) / (b.profit - a.profit)
        }
    }

    /// Net premium: positive = debit paid, negative = credit received (options only, × multiplier).
    public static func netDebit(_ legs: [OptionLeg], multiplier: Double = 100) -> Double {
        legs.filter { $0.instrument != .stock }.reduce(0) { $0 + $1.premium * $1.quantity * multiplier }
    }
}
