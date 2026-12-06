import SnuffleKit
import SwiftUI

/// A number whose digits sit on rolling columns, like a car's odometer. The number never leaves the screen: when it
/// changes, only the columns whose digit changed roll forward to the new one, the rightmost a little faster, so a rise
/// reads as the count going up rather than a new number appearing.
struct Odometer: View {
    var text: String
    var size: CGFloat
    var color: Color = Palette.ink
    /// Turned on when a refresh read the same number: the last digit starts to roll on and drops back.
    var nudge = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Only a moving number needs separate columns. Give a new roll the digits that were on screen.
    @State private var motion: Motion?
    private struct Motion {
        let id = UUID()
        let from: String
    }

    var body: some View {
        Group {
            if let motion, !reduceMotion {
                columns(from: motion.from)
                    .task(id: motion.id) {
                        // Release the columns after even the slowest digit and its spring have settled.
                        let digits = text.count(where: \.isNumber)
                        let duration = DigitColumn.duration(fromRight: max(0, digits - 1)) + 0.15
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
                    .frame(height: size)
                    .transition(.identity)
            }
        }
        .onChange(of: text) { old, _ in
            if !reduceMotion { motion = Motion(from: old) }
        }
        .onChange(of: nudge) { _, on in
            if on, !reduceMotion { motion = Motion(from: motion?.from ?? text) }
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
        let old = Array(previous)
        let digitCount = characters.filter(\.isNumber).count
        return HStack(spacing: 0) {
            ForEach(Array(characters.enumerated()), id: \.offset) { index, character in
                if let digit = character.wholeNumberValue {
                    let column = characters[..<index].count(where: \.isNumber)
                    let start = index < old.count ? old[index].wholeNumberValue ?? digit : digit
                    DigitColumn(digit: digit, initial: start, fromRight: digitCount - 1 - column,
                                size: size, nudge: nudge && column == digitCount - 1)
                } else {
                    Text(verbatim: String(character)).fixedSize().frame(height: size)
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
    @State private var rolling = false
    @State private var nudges = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(digit: Int, initial: Int, fromRight: Int, size: CGFloat, nudge: Bool = false) {
        self.digit = digit
        self.initial = initial
        self.fromRight = fromRight
        self.size = size
        self.nudge = nudge
        _position = State(initialValue: Double(initial))
    }

    var body: some View {
        // The offset belongs to a stable layer. Populate its full strip only during a roll.
        // At rest two glyphs suffice, including the next one that peeks in during a nudge.
        Text(verbatim: "0")
            .monospacedDigit()
            .hidden()
            .frame(height: size)
            .overlay(alignment: .top) {
                let first = rolling ? 0 : digit
                let end = rolling ? 20 : digit + 2
                VStack(spacing: 0) {
                    ForEach(first..<end, id: \.self) { row in
                        Text(verbatim: String(row % 10)).frame(height: size)
                    }
                }
                .fixedSize()
                .offset(y: CGFloat(first) * size)
                .animation(nil, value: first)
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
            rolling = false
            position = Double(new)
            return
        }
        rolling = true
        let target = Double(new < old ? new + 10 : new)
        withAnimation(.timingCurve(0.2, 0.9, 0.25, 1, duration: Self.duration(fromRight: fromRight))) {
            position = target
        } completion: {
            guard position == target else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                position = Double(new)
                rolling = false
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
