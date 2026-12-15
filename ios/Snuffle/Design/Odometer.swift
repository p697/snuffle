import SnuffleKit
import SwiftUI

/// A number whose digits sit on rolling columns, like a car's odometer. The number never leaves the screen: when it
/// changes, only the columns whose digit changed roll forward to the new one, the rightmost a little faster, so a rise
/// reads as the count going up rather than a new number appearing.
struct Odometer: View {
    #if DEBUG
    static var onRoll: (@MainActor (String, String) -> Void)?
    #endif

    var text: String
    var size: CGFloat
    var color: Color = Palette.ink
    /// Turned on when a refresh read the same number: the last digit starts to roll on and drops back.
    var nudge = false
    /// Disabled during live chart scrubbing so rapid value updates stay crisp instead of stacking digit rolls.
    var animated = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Only a moving number needs separate columns. Give a new roll the digits that were on screen.
    @State private var motion: Motion?
    private struct Motion {
        let id = UUID()
        let from: String
    }

    var body: some View {
        Group {
            if let motion, animated, !reduceMotion {
                columns(from: motion.from)
                    .task(id: motion.id) {
                        // Release the columns after even the slowest digit and its spring have settled.
                        let digits = text.count(where: \.isNumber)
                        let duration = max(DigitColumn.duration(fromRight: max(0, digits - 1)) + 0.15, nudge ? 0.72 : 0)
                        guard (try? await Task.sleep(for: .seconds(duration))) != nil else { return }
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { self.motion = nil }
                    }
                    .onDisappear {
                        if self.motion?.id == motion.id { self.motion = nil }
                    }
                    .transition(.identity)
            } else {
                Text(verbatim: text)
                    .monospacedDigit()
                    .kerning(0)
                    .frame(height: size)
                    .transition(.identity)
            }
        }
        .onChange(of: text) { old, new in
            if animated, !reduceMotion {
                motion = Motion(from: old)
                #if DEBUG
                Self.onRoll?(old, new)
                #endif
            }
        }
        .onChange(of: animated) { _, on in
            if !on { motion = nil }
        }
        .onChange(of: nudge) { _, on in
            if on, animated, !reduceMotion { motion = Motion(from: motion?.from ?? text) }
        }
        .fixedSize()
        // Numbers read left to right in every language; one view per character would otherwise reverse in Arabic.
        .environment(\.layoutDirection, .leftToRight)
        // Keep the baseline steady when the moving columns take over from the resting text.
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - size * 0.14 }
        .alignmentGuide(.lastTextBaseline) { $0[.bottom] - size * 0.14 }
        .font(Typeface.number(size))
        .foregroundStyle(color)
        // The hidden rows are clipped from sight but would still catch taps far above and below the number: over the
        // header's buttons, or over the card above. Only the number's own frame takes part in hit testing.
        .allowsHitTesting(false)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func columns(from previous: String) -> some View {
        let characters = Array(text)
        let oldDigits = previous.compactMap(\.wholeNumberValue)
        let digitCount = characters.filter(\.isNumber).count
        return HStack(spacing: 0) {
            ForEach(Array(characters.enumerated()), id: \.offset) { index, character in
                if let digit = character.wholeNumberValue {
                    let column = characters[..<index].count(where: \.isNumber)
                    let fromRight = digitCount - 1 - column
                    let oldIndex = oldDigits.count - 1 - fromRight
                    let start = oldIndex >= 0 ? oldDigits[oldIndex] : 0
                    DigitColumn(digit: digit, initial: start, fromRight: fromRight,
                                size: size, nudge: nudge && fromRight == 0)
                        .id("d-\(fromRight)")
                } else {
                    Text(verbatim: String(character)).kerning(0).fixedSize().frame(height: size)
                }
            }
        }
    }
}

private struct DigitColumn: View {
    var digit: Int
    var initial: Int
    /// Position from the right: higher columns roll a little slower, as on a real counter.
    var fromRight: Int
    var size: CGFloat
    var nudge = false

    /// Rows from the top of the strip; the strip holds 0–9 twice, so a roll past 9 keeps going up. Starts on the
    /// digit, so a number that comes into view, even inside an animation, shows at once instead of rolling up from 0.
    @State private var position: Double
    @State private var rollingRange: Range<Int>?
    @State private var nudges = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(digit: Int, initial: Int, fromRight: Int, size: CGFloat, nudge: Bool = false) {
        self.digit = digit
        self.initial = initial
        self.fromRight = fromRight
        self.size = size
        self.nudge = nudge
        _position = State(initialValue: Double(initial))
        if initial != digit {
            let target = digit < initial ? digit + 10 : digit
            _rollingRange = State(initialValue: max(0, initial)..<min(20, max(target + 1, initial + 2)))
        }
    }

    var body: some View {
        // The offset belongs to a stable layer. Populate only the travelled digits during a roll.
        // At rest two glyphs suffice, including the next one that peeks in during a nudge.
        Text(verbatim: "0")
            .monospacedDigit()
            .hidden()
            .frame(height: size)
            .overlay(alignment: .top) {
                let range = rollingRange ?? (digit..<(digit + 2))
                VStack(spacing: 0) {
                    ForEach(range, id: \.self) { row in
                        Text(verbatim: String(row % 10))
                            .monospacedDigit()
                            .frame(height: size)
                    }
                }
                .fixedSize()
                .offset(y: CGFloat(range.lowerBound) * size)
                .animation(nil, value: range.lowerBound)
                .offset(y: -position * size)
            }
        // A third of the next digit shows, then the column settles back where it was.
        .keyframeAnimator(initialValue: 0.0, trigger: nudges) { content, lift in
            content.offset(y: -lift * size)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(0.32, duration: 0.16)
                SpringKeyframe(0, duration: 0.4, spring: .bouncy(duration: 0.4, extraBounce: 0.15))
            }
        }
        .frame(height: size, alignment: .top)
        .clipped()
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: size)
        .onAppear {
            if initial != digit { roll(from: initial, to: digit) }
            if nudge, !reduceMotion { nudges += 1 }
        }
        .onChange(of: digit) { old, new in roll(from: old, to: new) }
        .onChange(of: nudge) { _, on in if on, !reduceMotion { nudges += 1 } }
    }

    static func duration(fromRight: Int) -> Double { 0.6 + Double(fromRight) * 0.09 }

    /// Rolls forward to a new digit, wrapping past 9 when the new digit is smaller, then settles on the same digit in
    /// the first half of the strip without moving.
    private func roll(from old: Int, to new: Int) {
        guard !reduceMotion else {
            rollingRange = nil
            position = Double(new)
            return
        }
        let target = new < old ? new + 10 : new
        let low = min(old, Int(position.rounded(.down)))
        let high = max(target, low) + 1
        rollingRange = max(0, low)..<min(20, max(high, low + 2))
        let targetPos = Double(target)
        withAnimation(.timingCurve(0.2, 0.9, 0.25, 1, duration: Self.duration(fromRight: fromRight))) {
            position = targetPos
        } completion: {
            guard position == targetPos else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                position = Double(new)
                rollingRange = nil
            }
        }
    }
}

#Preview {
    @Previewable @State var value = 1053
    VStack(spacing: 20) {
        Odometer(text: Format.number(value), size: 56)
        Button(String("+8")) { value += 8 }
    }
}
