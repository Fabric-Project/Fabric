import Testing
import Foundation
import simd
@testable import Fabric
import Satin

/// The arithmetic a numeric field's label drag and arrow keys run on.
@Suite("Numeric field stepping")
struct NumericFieldSteppingTests
{
    @Test("Shift coarsens the step tenfold, Option refines it, together they cancel")
    func modifiersScaleTheStep()
    {
        #expect(NumericFieldStepping.activeStep(base: 0.1, modifiers: []) == 0.1)
        #expect(NumericFieldStepping.activeStep(base: 0.1, modifiers: .shift) == 1.0)
        #expect(NumericFieldStepping.activeStep(base: 0.1, modifiers: .option) == 0.01)
        #expect(NumericFieldStepping.activeStep(base: 0.1, modifiers: [.shift, .option]) == 0.1)
        #expect(NumericFieldStepping.activeStep(base: 0.1, modifiers: .command) == 0.1)
    }

    @Test("An arrow key moves an integer at least one, a float by the step in force")
    func keyStepFloorsAnInteger()
    {
        #expect(NumericFieldStepping.keyStep(base: 1, modifiers: .option, integral: true) == 1)
        #expect(NumericFieldStepping.keyStep(base: 100, modifiers: .option, integral: true) == 10)
        #expect(NumericFieldStepping.keyStep(base: 1, modifiers: [], integral: true) == 1)
        #expect(NumericFieldStepping.keyStep(base: 1, modifiers: .option, integral: false) == 0.1)
    }

    @Test("Snapping lands on a multiple of the step in force")
    func snappingUsesTheActiveStep()
    {
        #expect(NumericFieldStepping.snapped(37, to: 10) == 40)
        #expect(NumericFieldStepping.snapped(0.37, to: 0.1) == 0.4)
        #expect(NumericFieldStepping.snapped(-0.37, to: 0.1) == -0.4)
        #expect(NumericFieldStepping.snapped(12.5, to: 0) == 12.5)
    }

    @Test("Three steps of a tenth read three tenths")
    func accumulationNoiseIsDropped()
    {
        var value = 0.0
        for _ in 0..<3 { value += 0.1 }
        #expect(value != 0.3)
        #expect(NumericFieldStepping.rounded(value, toPrecisionOf: 0.1) == 0.3)
        #expect(NumericFieldStepping.rounded(0.25 + 0.25, toPrecisionOf: 0.25) == 0.5)
        #expect(NumericFieldStepping.rounded(30.000000001, toPrecisionOf: 10) == 30)
    }

    @Test("A range steps by a hundredth of its span, rounded down to a power of ten")
    func stepFollowsTheRange()
    {
        #expect(NumericFieldStepping.step(forRange: 0, max: 1, integral: false, fractionDigits: 3) == 0.01)
        #expect(NumericFieldStepping.step(forRange: 0, max: 1000, integral: false, fractionDigits: 3) == 10)
        #expect(NumericFieldStepping.step(forRange: -180, max: 180, integral: false, fractionDigits: 3) == 1)
        #expect(NumericFieldStepping.step(forRange: 0, max: 16384, integral: true, fractionDigits: 0) == 100)
    }

    @Test("Without a range the last displayed digit steps; an integer never below one")
    func stepWithoutARange()
    {
        #expect(NumericFieldStepping.step(forRange: 0, max: 0, integral: false, fractionDigits: 3) == 0.001)
        #expect(NumericFieldStepping.step(forRange: 5, max: 1, integral: false, fractionDigits: 2) == 0.01)
        #expect(NumericFieldStepping.step(forRange: 0, max: 1, integral: true, fractionDigits: 0) == 1)
        #expect(NumericFieldStepping.step(forRange: 0, max: 0, integral: true, fractionDigits: 0) == 1)
        // An integer input field made without a range holds all of int32.
        #expect(NumericFieldStepping.step(forRange: Double(Int32.min), max: Double(Int32.max), integral: true, fractionDigits: 0) == 1)
    }

    @Test("The movement that starts a drag counts, so out and back lands where it started")
    func dragIsReversible()
    {
        var drag = NumericFieldStepping.Drag(start: 10, step: 1, integral: false)
        #expect(drag.move(to: 2, modifiers: []) == 12)
        #expect(drag.move(to: 10, modifiers: []) == 20)
        #expect(drag.move(to: 0, modifiers: []) == 10)
    }

    @Test("A modifier pressed mid-drag changes the step from there")
    func dragModifierAppliesFromWhereItIsPressed()
    {
        var drag = NumericFieldStepping.Drag(start: 0, step: 1, integral: false)
        #expect(drag.move(to: 5, modifiers: []) == 5)
        #expect(drag.move(to: 7, modifiers: .shift) == 25)
        #expect(drag.move(to: 7, modifiers: []) == 25)
    }

    @Test("An integer result holds to its type's range, out to the type's limits")
    func integerResultIsClamped()
    {
        #expect(NumericFieldStepping.integer(Double(Int.max)) == Int.max)
        #expect(NumericFieldStepping.integer(Double(Int.max) * 2) == Int.max)
        #expect(NumericFieldStepping.integer(Double(Int.min)) == Int.min)
        #expect(NumericFieldStepping.integer(Double(Int.min) - 1e4) == Int.min)
        #expect(NumericFieldStepping.integer(300) == Int8.max)
        #expect(NumericFieldStepping.integer(-300) == Int8.min)
        #expect(NumericFieldStepping.integer(Double(UInt64.max)) == UInt64.max)
        #expect(NumericFieldStepping.integer(Double(UInt64.max) * 2) == UInt64.max)
        #expect(NumericFieldStepping.integer(-1) == UInt64.min)
        #expect(NumericFieldStepping.integer(41.6) == 42)
    }
}

/// The step a parameter's field is given, from the parameter's range.
@Suite("Parameter field step")
struct ParameterFieldStepTests
{
    @Test("A float made without a range carries Satin's 0…1 and steps by hundredths")
    func unrangedFloatStepsByHundredths()
    {
        let param = FloatParameter("Seek Time", -1.0, .inputfield, "")
        #expect(ParameterFieldStep.step(for: param, fractionDigits: 3) == 0.01)
    }

    @Test("A ranged integer steps by its range, never below one")
    func rangedIntegerStepsByItsRange()
    {
        #expect(ParameterFieldStep.step(for: IntParameter("Crop X", 0, 0, 16384, .inputfield, "")) == 100)
        #expect(ParameterFieldStep.step(for: IntParameter("Count", 3, .inputfield, "")) == 1)
    }

    @Test("A vector steps each component by that component's range")
    func vectorStepsPerComponent()
    {
        let param = Float2Parameter("Size", simd_float2(1, 1), simd_float2(0, 0), simd_float2(1, 4096), .inputfield, "")
        #expect(ParameterFieldStep.steps(for: param, fractionDigits: 3) == [0.01, 10])

        let ints = Int2Parameter("Grid", simd_int2(1, 1), .inputfield, "")
        #expect(ParameterFieldStep.steps(for: ints) == [1, 1])
    }
}

/// What an integer parameter's field writes, held to the parameter's range.
@Suite("Parameter field range")
struct ParameterFieldRangeTests
{
    @Test("An integer input field made without a range holds all of int32, so nothing typed is held")
    func unrangedIntegerHoldsInt32()
    {
        let count = IntParameter("Count", 1_000, .inputfield, "")
        #expect(count.min == Int(Int32.min) && count.max == Int(Int32.max))
        #expect(ParameterFieldRange.clamped(100_000, for: count) == 100_000)
        #expect(ParameterFieldRange.clamped(-5, for: count) == -5)

        let grid = Int2Parameter("Grid", simd_int2(1, 1), .inputfield, "")
        #expect(ParameterFieldRange.clamped(simd_int2(-7, 9_000), for: grid) == simd_int2(-7, 9_000))
    }

    @Test("A declared range holds what is typed, read when it is written")
    func declaredRangeHolds()
    {
        let step = IntParameter("Step", 1, 1, 65_536, .inputfield, "")
        #expect(ParameterFieldRange.clamped(0, for: step) == 1)
        #expect(ParameterFieldRange.clamped(1_000_000, for: step) == 65_536)

        let index = IntParameter("Index", 0, 0, 1, .inputfield, "")
        index.max = 3
        #expect(ParameterFieldRange.clamped(3, for: index) == 3)

        let size = Int2Parameter("Size", simd_int2(1, 1), simd_int2(1, 1), simd_int2(8, 8192), .inputfield, "")
        #expect(ParameterFieldRange.clamped(simd_int2(0, 10_000), for: size) == simd_int2(1, 8192))
    }

    @Test("A minimum above its maximum holds nothing")
    func invertedRangeHoldsNothing()
    {
        let inverted = IntParameter("Inverted", 0, 5, 1, .inputfield, "")
        #expect(ParameterFieldRange.clamped(9, for: inverted) == 9)
    }
}

/// Typed text as a value: a number, or an expression over the current value.
@Suite("Numeric field entry")
struct NumericFieldEntryTests
{
    private let en = Locale(identifier: "en_US")
    private let de = Locale(identifier: "de_DE")

    private func parse(_ text: String, current: Double = 72, integral: Bool = false,
                       unit: String? = nil, locale: Locale? = nil) -> Double?
    {
        NumericFieldStepping.parse(text, current: current, integral: integral, unit: unit,
                                   locale: locale ?? en)
    }

    @Test("A number is a number, in the locale or with a plain decimal point")
    func numbers()
    {
        #expect(parse("1.5") == 1.5)
        #expect(parse("1,5", locale: de) == 1.5)
        #expect(parse("1.5", locale: de) == 1.5)
        #expect(parse("-10") == -10)
        #expect(parse(" 42 ") == 42)
        #expect(parse("") == nil)
        #expect(parse("abc(") == nil)
    }

    @Test("Typing after the shown value makes an expression of it")
    func expressionOverTheShownValue()
    {
        #expect(parse("72 * 2") == 144)
        #expect(parse("72 / 4 + 1") == 19)
        #expect(parse("(72 + 8) * 2") == 160)
    }

    @Test("Every free name is the current value")
    func freeNamesAreTheCurrentValue()
    {
        #expect(parse("x * 2") == 144)
        #expect(parse("value / 2 + 1") == 37)
        #expect(parse("x * y", current: 3) == 9)
        #expect(parse("abs(v)", current: -5) == 5)
    }

    @Test("The engine's own names keep their meaning")
    func engineNamesAreNotTheCurrentValue()
    {
        let e = try? #require(parse("e * 2"))
        #expect(e.map { abs($0 - 2 * 2.718281828) < 1e-5 } == true)
        #expect(parse("sqr(x)") == nil)
    }

    @Test("An expression reads the locale's decimal separator")
    func expressionInACommaLocale()
    {
        #expect(parse("1,5 * x", current: 2, locale: de) == 3)
    }

    @Test("A field's unit is taken as a suffix, and only its own")
    func unitSuffix()
    {
        #expect(parse("72px", unit: "px") == 72)
        #expect(parse("72 px", unit: "px") == 72)
        #expect(parse("90°", unit: "°") == 90)
        #expect(parse("72px") == nil)
        #expect(parse("72px", unit: "°") == nil)
        #expect(parse("px", unit: "px") == nil)
    }

    @Test("An integer field rounds the result")
    func integerRounding()
    {
        #expect(parse("x / 4", current: 10, integral: true) == 3)
        #expect(parse("2.5", integral: true) == 3)
        #expect(parse("1e20", integral: true) == nil)
    }

    /// FIXME: This pins a workaround, not intended behaviour. An integer
    /// field should evaluate `x + 1` at any magnitude it holds; it refuses
    /// past 2^24 only because MathExpressionEngine evaluates in `Float`. When
    /// the engine, or a different one, preserves precision, these refusals
    /// become results and this test changes with the guard.
    @Test("Workaround: an integer field refuses an expression past what the engine's Float holds exactly")
    func integerExpressionPrecisionWorkaround()
    {
        #expect(parse("x + 1", current: 1_700_000_001, integral: true) == nil)
        #expect(parse("1700000001 + 1", integral: true) == nil)
        #expect(parse("x + 1", current: 16_777_214, integral: true) == 16_777_215)
        #expect(parse("x + 1", current: 16_777_215, integral: true) == nil)
        #expect(parse("x + 2", current: 16_777_215, integral: true) == nil)
        #expect(parse("x + 1", current: 16_777_216, integral: true) == nil)
        #expect(parse("1700000002", integral: true) == 1_700_000_002)
        #expect(parse("x + 1", current: 1_700_000_001) != nil)
    }
}
