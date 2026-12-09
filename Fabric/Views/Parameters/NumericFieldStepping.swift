//
//  NumericFieldStepping.swift
//  Fabric
//

import Foundation
import MathExpressionEngine
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The arithmetic behind a numeric field's drag and arrow stepping, apart from
/// the view so it can be tested.
///
/// A field moves by a constant step per point of drag or per arrow press. Shift
/// makes the step ten times larger, Option ten times smaller, and Command snaps
/// the result to a multiple of the step in force. A constant step keeps a drag
/// reversible — out and back lands where it started — and makes the snap
/// predictable, which a step that follows the value's magnitude would not.
enum NumericFieldStepping
{
    static func activeStep(base: Double, modifiers: EventModifiers) -> Double
    {
        var step = base
        if modifiers.contains(.shift) { step *= 10 }
        if modifiers.contains(.option) { step /= 10 }
        return step
    }

    /// The step an arrow key moves by. An integer moves at least one; a drag's
    /// accumulator carries the fraction instead, so Option still slows it.
    static func keyStep(base: Double, modifiers: EventModifiers, integral: Bool) -> Double
    {
        let active = activeStep(base: base, modifiers: modifiers)
        return integral ? Swift.max(1, active) : active
    }

    static func snapped(_ value: Double, to step: Double) -> Double
    {
        guard step > 0 else { return value }
        return (value / step).rounded() * step
    }

    /// Drops the binary noise of repeated addition, so three steps of a tenth
    /// read 0.3 and not 0.30000000000000004. Keeps one decimal beyond the
    /// step's own, so a step that is not a power of ten survives whole.
    static func rounded(_ value: Double, toPrecisionOf step: Double) -> Double
    {
        guard step > 0, step.isFinite else { return value }
        let decimals = Swift.max(0, Int((-log10(step)).rounded(.up))) + 1
        let scale = pow(10, Double(decimals))
        return (value * scale).rounded() / scale
    }

    /// A step for a value with a known range: a hundredth of the span, rounded
    /// down to a power of ten, so 0…1 steps by hundredths and 0…1000 by tens.
    /// Without a span the step is the last displayed digit. An integer never
    /// steps below one. An integer range holding all of int32 is Satin's input
    /// field without a range, so it is no range.
    static func step(forRange min: Double, max: Double, integral: Bool, fractionDigits: Int) -> Double
    {
        let span = max - min
        let isUnlimited = integral && min <= Double(Int32.min) && max >= Double(Int32.max)
        var step: Double
        if span > 0, span.isFinite, !isUnlimited
        {
            step = pow(10, floor(log10(span / 100)))
        }
        else
        {
            step = pow(10, -Double(fractionDigits))
        }
        if integral { step = Swift.max(1, step) }
        return step
    }

    /// A value as a drag or arrow step leaves it: whole for an integer,
    /// otherwise free of accumulation noise.
    static func cleaned(_ value: Double, step: Double, integral: Bool) -> Double
    {
        integral ? value.rounded() : rounded(value, toPrecisionOf: step)
    }

    /// A drag or step result as an integer of the binding's type, held to that
    /// type's range. `Double(Value.max)` rounds up past `Value.max`, so the bound
    /// is tested before converting.
    static func integer<Value: FixedWidthInteger>(_ value: Double) -> Value
    {
        if value >= Double(Value.max) { return .max }
        if value <= Double(Value.min) { return .min }
        return Value(value.rounded())
    }

    /// A drag in progress: the value it has reached, before snapping, and the
    /// drag distance already applied to it. Steps apply to the distance moved
    /// since the last update, so a modifier pressed mid-drag changes the step
    /// from there. The distance starts from zero, not from the first event's
    /// translation, which a gesture's minimum distance makes nonzero: the
    /// movement that starts a drag counts, so returning to the start point
    /// returns to the start value.
    struct Drag
    {
        private let step: Double
        private let integral: Bool
        private var accumulator: Double
        private var points: Double = 0

        init(start: Double, step: Double, integral: Bool)
        {
            self.step = step
            self.integral = integral
            accumulator = start
        }

        /// The value to write with the drag at `points` from where it began.
        mutating func move(to points: Double, modifiers: EventModifiers) -> Double
        {
            let active = activeStep(base: step, modifiers: modifiers)
            accumulator += (points - self.points) * active
            self.points = points

            var next = accumulator
            if modifiers.contains(.command)
            {
                next = snapped(next, to: active)
            }
            return cleaned(next, step: active, integral: integral)
        }
    }

    /// The modifier keys down now. Read at each pointer event rather than
    /// captured at a drag's start, so holding Shift partway through a drag
    /// changes the step from there.
    static func currentModifiers() -> EventModifiers
    {
        #if os(macOS)
        let flags = NSEvent.modifierFlags
        var modifiers: EventModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        return modifiers
        #else
        return []
        #endif
    }

    /// Typed text as a value. A number is read whole, with the locale's
    /// decimal separator or a plain decimal point and no grouping. Anything
    /// else is an expression over the current value: the field shows the
    /// value, so `72 * 2` is what typing after it gives, and every free name
    /// in the text is the current value, so `x * 2` is what replacing it
    /// gives. A field with a unit takes it as a suffix, so `72px` is 72 in a
    /// pixel field and nothing elsewhere. An integer field rounds, and refuses
    /// what `Int` cannot hold.
    static func parse(_ text: String, current: Double, integral: Bool, unit: String? = nil,
                      locale: Locale = .current) -> Double?
    {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let unit, !unit.isEmpty, trimmed.hasSuffix(unit)
        {
            trimmed = String(trimmed.dropLast(unit.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty else { return nil }
        let parsed = number(trimmed, locale: locale) ?? evaluate(trimmed, current: current, integral: integral, locale: locale)
        guard let parsed, parsed.isFinite else { return nil }
        if integral
        {
            guard parsed.magnitude < 1e15 else { return nil }
            return parsed.rounded()
        }
        return parsed
    }

    /// A numeric literal and nothing else. `Double`'s format parsing reads a
    /// leading number and ignores what follows, which would take `72 * 2` as
    /// 72, so the text is checked whole first.
    private static func number(_ text: String, locale: Locale) -> Double?
    {
        let separator = locale.decimalSeparator ?? "."
        let separators = separator == "." ? "." : ".\(separator)"
        guard let literal = try? Regex("^[+-]?(?:[0-9]+(?:[\(separators)][0-9]*)?|[\(separators)][0-9]+)(?:[eE][+-]?[0-9]+)?$"),
              text.wholeMatch(of: literal) != nil
        else { return nil }
        return Double(text.replacing(separator, with: "."))
    }

    /// `Float` holds every integer below this magnitude. At it, a result is
    /// ambiguous: 2^24 + 1 rounds to 2^24.
    private static let floatExactIntegerLimit = Double(1 << (Float.significandBitCount + 1))

    /// The engine reads a decimal point, so the locale's separator becomes
    /// one. The engine's own names — constants such as `e`, and functions —
    /// keep their meaning; only free names are the current value.
    private static func evaluate(_ text: String, current: Double, integral: Bool, locale: Locale) -> Double?
    {
        let separator = locale.decimalSeparator ?? "."
        let source = separator == "." ? text : text.replacing(separator, with: ".")
        let result = compile(source)
        guard result.isValid,
              result.interface.outputs.count == 1,
              result.interface.outputs[0].type == .float,
              result.interface.inputs.allSatisfy({ $0.type == .float })
        else { return nil }
        // FIXME: The engine evaluates in `Float`, which holds every integer
        // only up to 2^24, so an integer field refuses an expression that
        // reads or reaches that rather than write a wrong value. Big
        // literals with a small result still slip through, and a float
        // field takes the `Float` noise: `x` at 0.1 commits 0.10000000149.
        // The fix is a precision-preserving path in MathExpressionEngine,
        // or a different engine for fields; then this guard goes. Short of
        // that, `Double(value.description)` gives the shortest decimal the
        // `Float` means, which removes the noise but not the integer loss.
        let readsCurrent = !result.interface.inputs.isEmpty
        if integral, readsCurrent, current.magnitude >= floatExactIntegerLimit { return nil }
        let inputs = Dictionary(uniqueKeysWithValues: result.interface.inputs.map { ($0.name, Float(current)) })
        guard let value = try? result.evaluate(inputs) else { return nil }
        if integral, Double(value).magnitude >= floatExactIntegerLimit { return nil }
        return Double(value)
    }
}
