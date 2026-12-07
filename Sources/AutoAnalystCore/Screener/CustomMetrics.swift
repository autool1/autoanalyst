import Foundation

/// A user-defined screening metric computed from existing parameters with a formula,
/// e.g. `fcfYield - dividendYield` or `marketCap / revenueTTM`.
public struct CustomMetric: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var formula: String
    public var unit: ParameterUnit
    public var lowerBound: Double
    public var upperBound: Double
    public var higherIsBetter: Bool?

    public init(id: UUID = UUID(), name: String, formula: String, unit: ParameterUnit = .number,
                lowerBound: Double = 0, upperBound: Double = 100, higherIsBetter: Bool? = nil) {
        self.id = id
        self.name = name
        self.formula = formula
        self.unit = unit
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.higherIsBetter = higherIsBetter
    }

    public var bounds: ClosedRange<Double> { min(lowerBound, upperBound)...max(lowerBound, upperBound, min(lowerBound, upperBound) + 1e-9) }

    public func value(for entry: UniverseEntry) -> Double? {
        guard let expr = try? Formula.parse(formula) else { return nil }
        return expr.evaluate(entry.values)
    }
}

public struct CustomCriterion: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID { metricID }
    public var metricID: UUID
    public var lower: Double
    public var upper: Double
    public var weight: Int
    public var mustHave: Bool

    public init(metricID: UUID, lower: Double, upper: Double, weight: Int = 3, mustHave: Bool = false) {
        self.metricID = metricID
        self.lower = lower
        self.upper = upper
        self.weight = weight
        self.mustHave = mustHave
    }

    /// Same semantics as `Criterion`: a slider bound means open-ended; linear decay outside the range.
    public func score(_ v: Double, bounds: ClosedRange<Double>) -> (passed: Bool, score: Double) {
        let lo = lower <= bounds.lowerBound ? -Double.infinity : lower
        let hi = upper >= bounds.upperBound ? Double.infinity : upper
        if v >= lo && v <= hi { return (true, 1) }
        let span = bounds.upperBound - bounds.lowerBound
        let width = (lo.isFinite && hi.isFinite) ? hi - lo : 0
        let tolerance = max(width, span * 0.25, .ulpOfOne)
        let distance = v < lo ? lo - v : v - hi
        return (false, max(0, 1 - distance / tolerance))
    }
}

// MARK: - Formula language

public indirect enum Formula: Hashable, Sendable {
    case number(Double)
    case variable(String)
    case negate(Formula)
    case binary(Character, Formula, Formula)
    case call(String, [Formula])

    public struct ParseError: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public static let functions: Set<String> = ["min", "max", "abs", "log", "sqrt"]

    public static func parse(_ text: String) throws -> Formula {
        var p = Parser(Array(text))
        let e = try p.expression()
        p.skipSpaces()
        guard p.atEnd else { throw ParseError(message: "Unexpected '\(p.peek.map(String.init) ?? "")' at position \(p.index + 1)") }
        return e
    }

    /// Parses and checks that every variable is a known parameter id.
    public static func validate(_ text: String) throws -> Formula {
        let f = try parse(text)
        let unknown = f.variables.filter { ParameterID(rawValue: $0) == nil }
        if let u = unknown.sorted().first { throw ParseError(message: "Unknown metric '\(u)'") }
        return f
    }

    public var variables: Set<String> {
        switch self {
        case .number: return []
        case .variable(let v): return [v]
        case .negate(let e): return e.variables
        case .binary(_, let a, let b): return a.variables.union(b.variables)
        case .call(_, let args): return args.reduce(into: Set<String>()) { $0.formUnion($1.variables) }
        }
    }

    /// nil when a variable is missing, a division by zero occurs, or the result isn't finite.
    public func evaluate(_ values: [String: Double]) -> Double? {
        let r: Double?
        switch self {
        case .number(let n): r = n
        case .variable(let v): r = values[v]
        case .negate(let e): r = e.evaluate(values).map { -$0 }
        case .binary(let op, let a, let b):
            guard let x = a.evaluate(values), let y = b.evaluate(values) else { return nil }
            switch op {
            case "+": r = x + y
            case "-": r = x - y
            case "*": r = x * y
            case "/": r = y == 0 ? nil : x / y
            case "^": r = pow(x, y)
            default: r = nil
            }
        case .call(let name, let args):
            let vals = args.compactMap { $0.evaluate(values) }
            guard vals.count == args.count, !vals.isEmpty else { return nil }
            switch name {
            case "min": r = vals.min()
            case "max": r = vals.max()
            case "abs": r = abs(vals[0])
            case "log": r = vals[0] > 0 ? Foundation.log(vals[0]) : nil
            case "sqrt": r = vals[0] >= 0 ? vals[0].squareRoot() : nil
            default: r = nil
            }
        }
        guard let r, r.isFinite else { return nil }
        return r
    }

    struct Parser {
        let chars: [Character]
        var index = 0
        init(_ c: [Character]) { chars = c }
        var atEnd: Bool { index >= chars.count }
        var peek: Character? { atEnd ? nil : chars[index] }

        mutating func skipSpaces() { while let c = peek, c.isWhitespace { index += 1 } }

        // expression := term (('+'|'-') term)*
        mutating func expression() throws -> Formula {
            var lhs = try term()
            while true {
                skipSpaces()
                guard let c = peek, c == "+" || c == "-" else { return lhs }
                index += 1
                lhs = .binary(c, lhs, try term())
            }
        }

        // term := unary (('*'|'/') unary)*
        mutating func term() throws -> Formula {
            var lhs = try unary()
            while true {
                skipSpaces()
                guard let c = peek, c == "*" || c == "/" else { return lhs }
                index += 1
                lhs = .binary(c, lhs, try unary())
            }
        }

        // unary := ('-'|'+') unary | power   (so -2^2 = -(2^2), as in maths)
        mutating func unary() throws -> Formula {
            skipSpaces()
            if peek == "-" { index += 1; return .negate(try unary()) }
            if peek == "+" { index += 1; return try unary() }
            return try power()
        }

        // power := primary ('^' unary)?   (right-associative)
        mutating func power() throws -> Formula {
            let base = try primary()
            skipSpaces()
            if peek == "^" { index += 1; return .binary("^", base, try unary()) }
            return base
        }

        mutating func primary() throws -> Formula {
            skipSpaces()
            guard let c = peek else { throw ParseError(message: "Formula ends unexpectedly") }
            if c == "(" {
                index += 1
                let e = try expression()
                skipSpaces()
                guard peek == ")" else { throw ParseError(message: "Missing ')'") }
                index += 1
                return e
            }
            if c.isNumber || c == "." {
                var s = ""
                while let d = peek, d.isNumber || d == "." { s.append(d); index += 1 }
                guard let v = Double(s) else { throw ParseError(message: "Bad number '\(s)'") }
                return .number(v)
            }
            if c.isLetter || c == "_" {
                var s = ""
                while let d = peek, d.isLetter || d.isNumber || d == "_" { s.append(d); index += 1 }
                skipSpaces()
                if peek == "(" {
                    guard Formula.functions.contains(s) else { throw ParseError(message: "Unknown function '\(s)'") }
                    index += 1
                    var args: [Formula] = []
                    skipSpaces()
                    if peek != ")" {
                        args.append(try expression())
                        skipSpaces()
                        while peek == "," { index += 1; args.append(try expression()); skipSpaces() }
                    }
                    guard peek == ")" else { throw ParseError(message: "Missing ')' after arguments to \(s)") }
                    index += 1
                    return .call(s, args)
                }
                return .variable(s)
            }
            throw ParseError(message: "Unexpected '\(c)' at position \(index + 1)")
        }
    }
}
