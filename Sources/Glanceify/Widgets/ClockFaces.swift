import SwiftUI

// Alternative clock faces. Each one is drawn once per minute (when `ClockModel.now` ticks) and
// only animates on that change, so in ambient mode they cost what the digital face costs.
// Every face is centred in its card; type is Apple's San Francisco family throughout.

/// San Francisco in its different cuts. Digits are tabular so the time never jitters.
enum ClockType {
    static func pro(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }

    static func compressed(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).width(.compressed).monospacedDigit()
    }

    static func expanded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).width(.expanded)
    }

    /// New York, Apple's serif.
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif).monospacedDigit()
    }
}

/// Shared bits: system Liquid Glass, the centred content box and timekeeping.
@MainActor
enum ClockFaceKit {
    /// Off only in tests: offscreen rendering does not draw system glass (or anything inside it).
    static var drawsGlass = true

    /// Native Liquid Glass, following the user's glass settings (clear vs regular, interactive).
    static func glass(tint: Double = 0.06) -> Glass {
        let state = AppState.shared
        let settings = state.config.appearance.glass
        let base: Glass = settings.isClear ? .clear : .regular
        let tinted = base.tint(state.palette.accent.color.opacity(tint))
        return settings.interactive ? tinted.interactive() : tinted
    }

    static func padding(for size: CGSize) -> CGFloat { max(12, min(size.width, size.height) * 0.07) }

    /// Room the top-right "IA" / expand buttons need.
    static func topInset(for size: CGSize) -> CGFloat { max(padding(for: size), 38) }

    /// The area a face may fill, with equal insets on opposite sides so it sits in the true
    /// centre of the card. Wide cards only need the plain margin: centred content never
    /// reaches the buttons in the corner.
    /// Faces that span the full width pass `clearButtons` to always keep the button inset.
    static func box(for size: CGSize, clearButtons: Bool = false) -> CGSize {
        let pad = padding(for: size)
        let vertical = size.width > size.height * 1.9 && !clearButtons ? pad : topInset(for: size)
        return CGSize(width: max(20, size.width - pad * 2), height: max(20, size.height - vertical * 2))
    }

    static func infoSize(_ base: CGFloat) -> CGFloat {
        min(max(base, 11), 22) * AppState.shared.textScale
    }

    /// Minutes since 1970 in the configured zone. Only grows, so hands always turn forward.
    static var localMinutes: Double {
        let now = ClockModel.shared.now
        let offset = Double(ClockModel.timeZone.secondsFromGMT(for: now))
        return floor((now.timeIntervalSince1970 + offset) / 60)
    }
}

extension View {
    /// System Liquid Glass in `shape`, or a flat stand-in when rendering offscreen.
    @ViewBuilder
    func clockGlass<S: Shape>(tint: Double = 0.06, in shape: S) -> some View {
        if ClockFaceKit.drawsGlass {
            glassEffect(ClockFaceKit.glass(tint: tint), in: shape)
        } else {
            background(shape.fill(Color.white.opacity(0.1)))
        }
    }
}

/// "A. M." pill + "SÁBADO, 28 DE NOVIEMBRE" in SF Expanded.
struct ClockFaceInfoLine: View {
    let size: CGFloat
    var showPeriod = true
    private var model: ClockModel { .shared }
    private var state: AppState { .shared }

    var body: some View {
        HStack(spacing: size * 0.7) {
            if showPeriod { PeriodPill(size: size * 0.85) }
            Text(model.dateLine.uppercased())
                .font(ClockType.expanded(size * 0.78, .semibold))
                .tracking(size * 0.06)
                .foregroundStyle(state.palette.muted.color)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
        }
        .contentTransition(.opacity)
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: model.dateLine)
    }
}

struct PeriodPill: View {
    let size: CGFloat
    private var state: AppState { .shared }

    var body: some View {
        Text(ClockModel.shared.period.uppercased())
            .font(ClockType.rounded(size, .bold))
            .foregroundStyle(state.palette.accent.color)
            .padding(.horizontal, size * 0.55)
            .padding(.vertical, size * 0.2)
            .background(Capsule().fill(state.palette.accent.color.opacity(0.16)))
            .overlay(Capsule().strokeBorder(state.palette.accent.color.opacity(0.3), lineWidth: 0.75))
            .fixedSize()
    }
}

// MARK: - Burbujas: a clock made of 24 glass bubble clocks

/// 24 small Liquid Glass clocks whose two hands line up into the digits, like a kinetic
/// clock-of-clocks. Each minute the hands that change sweep in opposite directions.
struct BubbleClockFace: View {
    let size: CGSize
    let vertical: Bool
    private var model: ClockModel { .shared }

    /// Hand directions in degrees, clockwise from 12.
    private static let U = 0.0, R = 90.0, D = 180.0, L = 270.0, X = 225.0
    private typealias Hands = (Double, Double)

    /// Each digit is 2 columns × 3 rows of clocks, listed row by row.
    private static let glyphs: [[Hands]] = [
        [(R, D), (L, D), (U, D), (U, D), (U, R), (U, L)], // 0
        [(X, X), (D, D), (X, X), (U, D), (X, X), (U, U)], // 1
        [(R, R), (L, D), (R, D), (U, L), (U, R), (L, L)], // 2
        [(R, R), (L, D), (R, R), (U, D), (R, R), (U, L)], // 3
        [(D, D), (D, D), (U, R), (U, D), (X, X), (U, U)], // 4
        [(R, D), (L, L), (U, R), (L, D), (R, R), (U, L)], // 5
        [(R, D), (L, L), (U, D), (L, D), (U, R), (U, L)], // 6
        [(R, R), (L, D), (X, X), (U, D), (X, X), (U, U)], // 7
        [(R, D), (L, D), (U, R), (U, L), (U, R), (U, L)], // 8
        [(R, D), (L, D), (U, R), (U, D), (R, R), (U, L)], // 9
    ]
    private static let blank: [Hands] = Array(repeating: (X, X), count: 6)

    var body: some View {
        let digits: [Int?] = [model.hour >= 10 ? model.hour / 10 : nil, model.hour % 10, model.minute / 10, model.minute % 10]
        let cols = vertical ? 4 : 8
        let rows = vertical ? 6 : 3
        let box = ClockFaceKit.box(for: size)
        let spacingRatio: CGFloat = 0.045
        let gapRatio: CGFloat = 0.32
        let widthCell = vertical
            ? box.width / (4 + 3 * spacingRatio)
            : box.width / (8 + 7 * spacingRatio + gapRatio)
        let infoSize = ClockFaceKit.infoSize(min(widthCell, box.height / 4) * 0.24)
        let gridHeight = box.height - infoSize * 2.1
        let cell = max(8, min(
            widthCell,
            vertical ? gridHeight / (6 + 5 * spacingRatio + gapRatio) : gridHeight / (3 + 2 * spacingRatio)
        ))
        let spacing = cell * spacingRatio
        let gap = cell * gapRatio

        VStack(spacing: infoSize * 0.9) {
            GlassEffectContainer(spacing: 0) {
                VStack(spacing: spacing) {
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(0..<cols, id: \.self) { col in
                                let hands = Self.hands(digits: digits, row: row, col: col, vertical: vertical)
                                BubbleMiniClock(
                                    handA: hands.0,
                                    handB: hands.1,
                                    diameter: cell,
                                    delay: Double(col) * 0.045 + Double(row) * 0.03
                                )
                                .padding(.trailing, !vertical && col == 3 ? gap : 0)
                            }
                        }
                        .padding(.bottom, vertical && row == 2 ? gap : 0)
                    }
                }
            }
            ClockFaceInfoLine(size: infoSize)
        }
        .frame(width: size.width, height: size.height)
    }

    private static func hands(digits: [Int?], row: Int, col: Int, vertical: Bool) -> Hands {
        let digitIndex: Int
        let localRow: Int
        if vertical {
            digitIndex = (row / 3) * 2 + col / 2
            localRow = row % 3
        } else {
            digitIndex = col / 2
            localRow = row
        }
        let glyph = digits[digitIndex].map { glyphs[$0] } ?? blank
        return glyph[localRow * 2 + col % 2]
    }
}

/// One glass bubble with ticks and two hands. Hands keep their accumulated angle so they
/// always sweep (A clockwise, B counter-clockwise) instead of jumping back.
struct BubbleMiniClock: View {
    let handA: Double
    let handB: Double
    let diameter: CGFloat
    let delay: Double

    @State private var shownA = 225.0
    @State private var shownB = 225.0
    private var state: AppState { .shared }

    var body: some View {
        let d = diameter
        let handWidth = max(1.6, d * 0.1)
        let color = state.palette.foreground.color
        let tickColor = state.palette.muted.color.opacity(0.45)

        ZStack {
            Canvas { context, canvasSize in
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let radius = canvasSize.width / 2
                for index in 0..<12 {
                    let angle = Double(index) * .pi / 6
                    let direction = CGPoint(x: sin(angle), y: -cos(angle))
                    var path = Path()
                    path.move(to: CGPoint(x: center.x + direction.x * radius * 0.80, y: center.y + direction.y * radius * 0.80))
                    path.addLine(to: CGPoint(x: center.x + direction.x * radius * 0.89, y: center.y + direction.y * radius * 0.89))
                    context.stroke(path, with: .color(tickColor), style: StrokeStyle(lineWidth: max(0.7, d * 0.014), lineCap: .round))
                }
            }
            hand(angle: shownA, width: handWidth, color: color)
            hand(angle: shownB, width: handWidth, color: color)
        }
        .frame(width: d, height: d)
        .clockGlass(in: Circle())
        .onAppear {
            if state.reducedMotion {
                shownA = handA
                shownB = handB
            } else {
                sweep(toA: handA, toB: handB, extraTurn: false)
            }
        }
        .onChange(of: handA) { _, _ in sweep(toA: handA, toB: nil, extraTurn: true) }
        .onChange(of: handB) { _, _ in sweep(toA: nil, toB: handB, extraTurn: true) }
    }

    private func hand(angle: Double, width: CGFloat, color: Color) -> some View {
        let length = diameter * 0.5
        return Capsule()
            .fill(color)
            .frame(width: width, height: length)
            .offset(y: -(length - width) / 2)
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(angle))
    }

    private func sweep(toA targetA: Double?, toB targetB: Double?, extraTurn: Bool) {
        let reduced = state.reducedMotion
        let animation: Animation = reduced
            ? Motion.reducedFade
            : .timingCurve(0.65, 0, 0.35, 1, duration: 2.1).delay(delay)
        let turn = extraTurn && !reduced ? 360.0 : 0
        withAnimation(animation) {
            if let targetA {
                let forward = Self.positiveMod(targetA - shownA)
                if forward != 0 || turn != 0 { shownA += forward + turn }
            }
            if let targetB {
                let backward = Self.positiveMod(shownB - targetB)
                if backward != 0 || turn != 0 { shownB -= backward + turn }
            }
        }
    }

    private static func positiveMod(_ value: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }
}

// MARK: - Analógico de vidrio

/// A Liquid Glass dial: the minute track lights up as the hour fills, a soft accent sweep
/// trails the minute hand and the current hour's numeral glows. Beside it, thin SF time.
struct GlassAnalogFace: View {
    let size: CGSize
    let vertical: Bool
    private var model: ClockModel { .shared }
    private var state: AppState { .shared }

    var body: some View {
        let box = ClockFaceKit.box(for: size)
        let sideBySide = !vertical && box.width > box.height * 1.3

        Group {
            if sideBySide {
                let dial = min(box.height, box.width * 0.42)
                let gap = dial * 0.16
                let timeSize = min(dial * 0.4, (box.width - dial - gap) / 3.9)
                HStack(spacing: gap) {
                    GlassDial(diameter: max(40, dial))
                    info(timeSize: timeSize, alignment: .leading)
                }
                .fixedSize()
            } else {
                let infoSize = ClockFaceKit.infoSize(box.width * 0.05)
                let timeSize = min(box.width / 3.9, infoSize * 2.6)
                let dial = min(box.width, box.height - timeSize * 1.15 - infoSize * 2.4)
                VStack(spacing: timeSize * 0.2) {
                    GlassDial(diameter: max(40, dial))
                    info(timeSize: timeSize, alignment: .center)
                }
                .fixedSize()
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func info(timeSize: CGFloat, alignment: HorizontalAlignment) -> some View {
        let small = ClockFaceKit.infoSize(timeSize * 0.2)
        return VStack(alignment: alignment, spacing: timeSize * 0.1) {
            HStack(alignment: .firstTextBaseline, spacing: timeSize * 0.12) {
                Text("\(model.hour):\(String(format: "%02d", model.minute))")
                    .font(ClockType.pro(timeSize, .thin))
                    .foregroundStyle(state.palette.foreground.color)
                    .contentTransition(.numericText())
                PeriodPill(size: max(10, timeSize * 0.16))
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - timeSize * 0.05 }
            }
            Text(model.dateLine.uppercased())
                .font(ClockType.expanded(small, .semibold))
                .tracking(small * 0.08)
                .foregroundStyle(state.palette.muted.color)
        }
        .lineLimit(1)
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: model.minute)
    }
}

struct GlassDial: View {
    let diameter: CGFloat
    private var model: ClockModel { .shared }
    private var state: AppState { .shared }

    var body: some View {
        let d = diameter
        let minutes = ClockFaceKit.localMinutes
        let minute = model.minute
        let hour = model.hour
        let foreground = state.palette.foreground.color
        let muted = state.palette.muted.color
        let accent = state.palette.accent.color

        ZStack {
            Canvas { context, canvasSize in
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let radius = canvasSize.width / 2

                // Accent sweep from 12 to the minute hand.
                if minute > 0 {
                    let fraction = Double(minute) / 60
                    var wedge = Path()
                    wedge.move(to: center)
                    wedge.addArc(center: center, radius: radius * 0.9, startAngle: .degrees(-90), endAngle: .degrees(-90 + fraction * 360), clockwise: false)
                    wedge.closeSubpath()
                    context.fill(wedge, with: .conicGradient(
                        Gradient(stops: [.init(color: accent.opacity(0), location: 0), .init(color: accent.opacity(0.32), location: fraction)]),
                        center: center,
                        angle: .degrees(-90)
                    ))
                }

                // Minute track: lit up to the current minute.
                for index in 0..<60 {
                    let major = index % 5 == 0
                    let lit = index <= minute
                    let angle = Double(index) * .pi / 30
                    let direction = CGPoint(x: sin(angle), y: -cos(angle))
                    let inner = radius * (major ? 0.79 : 0.85)
                    var path = Path()
                    path.move(to: CGPoint(x: center.x + direction.x * inner, y: center.y + direction.y * inner))
                    path.addLine(to: CGPoint(x: center.x + direction.x * radius * 0.91, y: center.y + direction.y * radius * 0.91))
                    let color = lit ? accent : (major ? foreground.opacity(0.7) : muted.opacity(0.32))
                    context.stroke(
                        path,
                        with: .color(color),
                        style: StrokeStyle(lineWidth: major ? max(1.4, d * 0.013) : max(0.7, d * 0.006), lineCap: .round)
                    )
                }

                // Numerals in SF Rounded; the current hour glows in the accent.
                for number in 1...12 {
                    let angle = Double(number) * .pi / 6
                    let point = CGPoint(x: center.x + sin(angle) * radius * 0.63, y: center.y - cos(angle) * radius * 0.63)
                    let current = number == hour
                    let cardinal = number % 3 == 0
                    let text = Text("\(number)")
                        .font(ClockType.rounded(d * (cardinal ? 0.105 : 0.075), current || cardinal ? .bold : .medium))
                        .foregroundStyle(current ? accent : foreground.opacity(cardinal ? 0.92 : 0.55))
                    context.draw(text, at: point)
                }
            }
            hourHand(length: d * 0.27, width: max(4, d * 0.045), angle: minutes * 0.5)
            minuteHand(length: d * 0.41, width: max(2, d * 0.022), color: accent, angle: minutes * 6)
            Circle()
                .fill(foreground)
                .frame(width: d * 0.065, height: d * 0.065)
                .overlay(Circle().fill(accent).frame(width: d * 0.035, height: d * 0.035))
                .overlay(Circle().fill(state.palette.background.color).frame(width: d * 0.012, height: d * 0.012))
        }
        .frame(width: d, height: d)
        .clockGlass(tint: 0.08, in: Circle())
        .animation(state.reducedMotion ? Motion.reducedFade : Motion.spring(Motion.springSoft), value: minutes)
    }

    /// Skeleton hour hand: a solid stem with an open window.
    private func hourHand(length: CGFloat, width: CGFloat, angle: Double) -> some View {
        let foreground = state.palette.foreground.color
        return ZStack {
            Capsule().fill(foreground)
            Capsule()
                .fill(state.palette.background.color.opacity(0.85))
                .padding(.horizontal, width * 0.28)
                .padding(.top, width * 0.28)
                .padding(.bottom, length * 0.4)
        }
        .frame(width: width, height: length)
        .offset(y: -length / 2)
        .frame(width: diameter, height: diameter)
        .rotationEffect(.degrees(angle))
        .shadow(color: .black.opacity(0.3), radius: width * 0.5, y: width * 0.25)
    }

    private func minuteHand(length: CGFloat, width: CGFloat, color: Color, angle: Double) -> some View {
        let tail = length * 0.18
        return Capsule()
            .fill(color)
            .frame(width: width, height: length + tail)
            .offset(y: -(length - tail) / 2)
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(angle))
            .shadow(color: color.opacity(0.6), radius: width * 1.4)
    }
}

// MARK: - Palabras / Words: a word clock

/// A letter grid where the time lights up as a sentence: "IT IS TWENTY PAST NINE" or, in
/// Spanish, "SON LAS NUEVE Y VEINTE". Rounded down to five minutes; the dots underneath count
/// the minutes in between. Wide cards fold the 11×10 grid into 22×5 (row pairs side by side).
struct WordClockFace: View {
    let size: CGSize
    let vertical: Bool
    private var model: ClockModel { .shared }
    private var state: AppState { .shared }

    private static let columns = 11
    /// (row, first column, length)
    private typealias Word = (Int, Int, Int)

    private enum English {
        static let rows = [
            "ITRISUHALFZ",
            "ATENQUARTER",
            "TWENTYFIVEX",
            "PASTETOXONE",
            "TWOTHREETEN",
            "FOURFIVESIX",
            "SEVENEIGHTQ",
            "NINEZELEVEN",
            "TWELVEMOONS",
            "BEOCLOCKNOW",
        ].map { Array($0) }
        static let it: Word = (0, 0, 2), isWord: Word = (0, 3, 2), half: Word = (0, 6, 4)
        static let a: Word = (1, 0, 1), ten: Word = (1, 1, 3), quarter: Word = (1, 4, 7)
        static let twenty: Word = (2, 0, 6), five: Word = (2, 6, 4)
        static let past: Word = (3, 0, 4), to: Word = (3, 5, 2), oclock: Word = (9, 2, 6)
        static let hours: [Word] = [
            (8, 0, 6), // 12 TWELVE
            (3, 8, 3), // 1 ONE
            (4, 0, 3), // 2 TWO
            (4, 3, 5), // 3 THREE
            (5, 0, 4), // 4 FOUR
            (5, 4, 4), // 5 FIVE
            (5, 8, 3), // 6 SIX
            (6, 0, 5), // 7 SEVEN
            (6, 5, 5), // 8 EIGHT
            (7, 0, 4), // 9 NINE
            (4, 8, 3), // 10 TEN
            (7, 5, 6), // 11 ELEVEN
        ]
        static let offsets: [Int: [Word]] = [5: [five], 10: [ten], 15: [a, quarter], 20: [twenty], 25: [twenty, five], 30: [half]]

        static func words(hour: Int, rounded: Int) -> [Word] {
            let shownHour = rounded > 30 ? hour % 12 + 1 : hour
            var words = [it, isWord]
            if rounded == 0 {
                words += [hours[shownHour % 12], oclock]
            } else if rounded <= 30 {
                words += (offsets[rounded] ?? []) + [past, hours[shownHour % 12]]
            } else {
                words += (offsets[60 - rounded] ?? []) + [to, hours[shownHour % 12]]
            }
            return words
        }
    }

    private enum Spanish {
        static let rows = [
            "ESONELASUNA",
            "DOSITRESORE",
            "CUATROCINCO",
            "SEISASIETEN",
            "OCHONUEVEYO",
            "LADIEZSONCE",
            "DOCELYMENOS",
            "OVEINTEDIEZ",
            "VEINTICINCO",
            "MEDIACUARTO",
        ].map { Array($0) }
        static let es: Word = (0, 0, 2), son: Word = (0, 1, 3), la: Word = (0, 5, 2), las: Word = (0, 5, 3)
        static let hours: [Word] = [
            (6, 0, 4), // 12 DOCE
            (0, 8, 3), // 1 UNA
            (1, 0, 3), // 2 DOS
            (1, 4, 4), // 3 TRES
            (2, 0, 6), // 4 CUATRO
            (2, 6, 5), // 5 CINCO
            (3, 0, 4), // 6 SEIS
            (3, 5, 5), // 7 SIETE
            (4, 0, 4), // 8 OCHO
            (4, 4, 5), // 9 NUEVE
            (5, 2, 4), // 10 DIEZ
            (5, 7, 4), // 11 ONCE
        ]
        static let y: Word = (6, 5, 1), menos: Word = (6, 6, 5)
        static let offsets: [Int: Word] = [
            5: (8, 6, 5),   // CINCO
            10: (7, 7, 4),  // DIEZ
            15: (9, 5, 6),  // CUARTO
            20: (7, 1, 6),  // VEINTE
            25: (8, 0, 11), // VEINTICINCO
            30: (9, 0, 5),  // MEDIA
        ]

        static func words(hour: Int, rounded: Int) -> [Word] {
            let shownHour = rounded > 30 ? hour % 12 + 1 : hour
            var words: [Word] = shownHour == 1 ? [es, la] : [son, las]
            words.append(hours[shownHour % 12])
            if rounded > 30 {
                words.append(menos)
                if let word = offsets[60 - rounded] { words.append(word) }
            } else if rounded > 0 {
                words.append(y)
                if let word = offsets[rounded] { words.append(word) }
            }
            return words
        }
    }

    static func rows(spanish: Bool) -> [[Character]] { spanish ? Spanish.rows : English.rows }

    /// Lit cells as `row * 11 + column` in the 11×10 grid.
    static func litCells(hour: Int, minute: Int, spanish: Bool) -> Set<Int> {
        let rounded = minute - minute % 5
        let words = spanish ? Spanish.words(hour: hour, rounded: rounded) : English.words(hour: hour, rounded: rounded)
        var cells = Set<Int>()
        for (row, start, length) in words {
            for col in start..<(start + length) { cells.insert(row * columns + col) }
        }
        return cells
    }

    var body: some View {
        let box = ClockFaceKit.box(for: size, clearButtons: true)
        let dotSize = max(5, min(box.width, box.height) * 0.025)
        let gridHeight = box.height - dotSize * 3
        // A letter cell is 1.0 em wide (SF Expanded) and 1.4 em tall.
        let tallFont = min(box.width / 11, gridHeight / (10 * 1.4))
        let wideFont = min(box.width / 22, gridHeight / (5 * 1.4))
        let folded = wideFont > tallFont
        let fontSize = max(6, folded ? wideFont : tallFont)
        let cols = folded ? 22 : 11
        let rowCount = folded ? 5 : 10
        let spanish = ClockModel.isSpanish
        let grid = Self.rows(spanish: spanish)
        let lit = Self.litCells(hour: model.hour, minute: model.minute, spanish: spanish)
        let foreground = state.palette.foreground.color
        let accent = state.palette.accent.color
        let dim = state.palette.muted.color.opacity(0.14)
        let extra = model.minute % 5

        VStack(spacing: dotSize * 1.4) {
            VStack(spacing: 0) {
                ForEach(0..<rowCount, id: \.self) { displayRow in
                    HStack(spacing: 0) {
                        ForEach(0..<cols, id: \.self) { displayCol in
                            let row = folded ? displayRow * 2 + displayCol / 11 : displayRow
                            let col = folded ? displayCol % 11 : displayCol
                            let on = lit.contains(row * Self.columns + col)
                            Text(String(grid[row][col]))
                                .font(ClockType.expanded(fontSize * 0.72, on ? .heavy : .regular))
                                .foregroundStyle(on ? foreground : dim)
                                .shadow(color: on ? accent : .clear, radius: on ? fontSize * 0.28 : 0)
                                .shadow(color: on ? accent.opacity(0.5) : .clear, radius: on ? fontSize * 0.7 : 0)
                                .frame(width: fontSize, height: fontSize * 1.4)
                                .animation(.easeInOut(duration: state.reducedMotion ? 0.15 : 0.9), value: on)
                        }
                    }
                }
            }
            HStack(spacing: dotSize * 1.6) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < extra ? accent : dim)
                        .frame(width: dotSize, height: dotSize)
                        .shadow(color: index < extra ? accent.opacity(0.8) : .clear, radius: dotSize * 0.7)
                        .animation(.easeInOut(duration: 0.5), value: extra)
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - Tarjetas abatibles (split-flap)

/// Two split-flap cards (hours, minutes) in SF Rounded Heavy, with hinge pins and a glowing
/// colon. The top half falls, then the bottom settles.
struct FlipClockFace: View {
    let size: CGSize
    let vertical: Bool
    private var model: ClockModel { .shared }
    private var state: AppState { .shared }

    var body: some View {
        let box = ClockFaceKit.box(for: size)
        let stackCards = vertical || box.height > box.width * 0.85
        let infoSize = ClockFaceKit.infoSize(min(box.width, box.height) * 0.06)
        let cardsHeight = box.height - infoSize * 2.4
        let hourText = String(model.hour)
        let minuteText = String(format: "%02d", model.minute)

        VStack(spacing: infoSize * 1.1) {
            if stackCards {
                let gap = cardsHeight * 0.05
                let cardH = min((cardsHeight - gap) / 2, box.width * 0.72)
                let cardW = min(box.width, cardH * 1.35)
                VStack(spacing: gap) {
                    FlipCard(text: hourText, corner: model.period, width: cardW, height: cardH)
                    FlipCard(text: minuteText, corner: nil, width: cardW, height: cardH)
                }
            } else {
                let colonW = min(cardsHeight * 0.16, box.width * 0.05)
                let gap = colonW * 0.35
                let rawW = (box.width - colonW - gap * 2) / 2
                let cardH = min(cardsHeight, rawW * 0.8)
                let cardW = min(rawW, cardH * 1.3)
                HStack(spacing: gap) {
                    FlipCard(text: hourText, corner: model.period, width: cardW, height: cardH)
                    colon(height: cardH, width: colonW)
                    FlipCard(text: minuteText, corner: nil, width: cardW, height: cardH)
                }
            }
            ClockFaceInfoLine(size: infoSize, showPeriod: false)
        }
        .frame(width: size.width, height: size.height)
    }

    private func colon(height: CGFloat, width: CGFloat) -> some View {
        let dot = width * 0.5
        let accent = state.palette.accent.color
        return VStack(spacing: height * 0.2) {
            Circle().fill(accent).frame(width: dot, height: dot).shadow(color: accent.opacity(0.8), radius: dot * 0.6)
            Circle().fill(accent).frame(width: dot, height: dot).shadow(color: accent.opacity(0.8), radius: dot * 0.6)
        }
        .frame(width: width, height: height)
    }
}

struct FlipCard: View {
    let text: String
    let corner: String?
    let width: CGFloat
    let height: CGFloat

    @State private var current: String?
    @State private var previous = ""
    @State private var flipping = false
    @State private var topAngle = 0.0
    @State private var bottomAngle = 0.0
    private var state: AppState { .shared }

    var body: some View {
        let shown = current ?? text
        let radius = min(width, height) * 0.12

        ZStack {
            VStack(spacing: 0) {
                half(shown, top: true)
                half(flipping ? previous : shown, top: false)
            }
            if flipping {
                VStack(spacing: 0) {
                    half(previous, top: true)
                        .rotation3DEffect(.degrees(topAngle), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.45)
                    Color.clear.frame(width: width, height: height / 2)
                }
                VStack(spacing: 0) {
                    Color.clear.frame(width: width, height: height / 2)
                    half(shown, top: false)
                        .rotation3DEffect(.degrees(bottomAngle), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.45)
                }
            }
            // The split and its hinge pins.
            Rectangle()
                .fill(Color.black.opacity(0.65))
                .frame(width: width, height: max(1.5, height * 0.014))
            HStack {
                hinge
                Spacer()
                hinge
            }
            .frame(width: width)
            if let corner {
                Text(corner.uppercased())
                    .font(ClockType.rounded(max(9, height * 0.075), .bold))
                    .foregroundStyle(state.palette.accent.color)
                    .padding(height * 0.08)
                    .frame(width: width, height: height, alignment: .topLeading)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: height * 0.06, y: height * 0.04)
        .padding(max(3, height * 0.035))
        .clockGlass(tint: 0.1, in: RoundedRectangle(cornerRadius: radius * 1.3, style: .continuous))
        .onChange(of: text) { old, new in flip(from: current ?? old, to: new) }
    }

    private var hinge: some View {
        Capsule()
            .fill(Color.white.opacity(0.18))
            .frame(width: max(3, width * 0.022), height: height * 0.13)
            .padding(.horizontal, width * 0.012)
    }

    private func face(_ value: String) -> some View {
        let fontSize = min(height * 0.74, width / max(1.2, CGFloat(value.count) * 0.66))
        let background = state.palette.background.color
        return ZStack {
            VStack(spacing: 0) {
                background.mix(with: .white, by: 0.09)
                background.mix(with: .white, by: 0.04)
            }
            .background(Color.black)
            Text(value)
                .font(ClockType.rounded(fontSize, .heavy))
                .foregroundStyle(LinearGradient(
                    colors: [state.palette.foreground.color, state.palette.foreground.color.opacity(0.82)],
                    startPoint: .top, endPoint: .bottom
                ))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: width, height: height)
    }

    private func half(_ value: String, top: Bool) -> some View {
        face(value)
            .frame(width: width, height: height / 2, alignment: top ? .top : .bottom)
            .clipped()
    }

    private func flip(from old: String, to new: String) {
        guard old != new else { return }
        guard !state.reducedMotion else {
            current = new
            return
        }
        previous = old
        current = new
        topAngle = 0
        bottomAngle = 90
        flipping = true
        withAnimation(.easeIn(duration: 0.22)) {
            topAngle = -90
        } completion: {
            withAnimation(.interpolatingSpring(stiffness: 300, damping: 18)) {
                bottomAngle = 0
            } completion: {
                flipping = false
            }
        }
    }
}

// MARK: - Anillos

/// Segmented rings around a glass disc: 60 outer segments fill with the minutes, 12 inner
/// ones with the hours. Beside it, how much of the hour is left.
struct RingsClockFace: View {
    let size: CGSize
    let vertical: Bool
    private var model: ClockModel { .shared }
    private var state: AppState { .shared }

    var body: some View {
        let box = ClockFaceKit.box(for: size)
        let sideBySide = !vertical && box.width > box.height * 1.3

        Group {
            if sideBySide {
                let d = min(box.height, box.width * 0.42)
                let gap = d * 0.16
                HStack(spacing: gap) {
                    rings(diameter: max(40, d))
                    legend(size: min(d * 0.1, (box.width - d - gap) / 9))
                }
                .fixedSize()
            } else {
                let infoSize = ClockFaceKit.infoSize(box.width * 0.05)
                let d = min(box.width, box.height - infoSize * 2.4)
                VStack(spacing: infoSize * 1.1) {
                    rings(diameter: max(40, d))
                    ClockFaceInfoLine(size: infoSize, showPeriod: false)
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func rings(diameter d: CGFloat) -> some View {
        let line = d * 0.07
        let minute = model.minute
        let hour = model.hour
        let accent = state.palette.accent.color
        let foreground = state.palette.foreground.color
        let dim = foreground.opacity(0.08)
        let disc = d - line * 7.2

        return ZStack {
            Canvas { context, canvasSize in
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let outer = canvasSize.width / 2 - line / 2
                let inner = outer - line * 1.9
                func arcs(_ ctx: GraphicsContext, count: Int, radius: CGFloat, width: CGFloat, gap: Double, indices: [Int], color: Color) {
                    let span = 360.0 / Double(count)
                    for index in indices {
                        let start = -90 + Double(index) * span + gap / 2
                        var path = Path()
                        path.addArc(center: center, radius: radius, startAngle: .degrees(start), endAngle: .degrees(start + span - gap), clockwise: false)
                        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: count > 12 ? .butt : .round))
                    }
                }
                let minutesLit = Array(0..<minute), minutesDim = Array(minute..<60)
                let hoursLit = Array(0..<hour), hoursDim = Array(hour..<12)
                arcs(context, count: 60, radius: outer, width: line, gap: 1.8, indices: minutesDim, color: dim)
                arcs(context, count: 12, radius: inner, width: line * 0.9, gap: 7, indices: hoursDim, color: dim)
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: accent.opacity(0.7), radius: line * 0.6))
                    arcs(layer, count: 60, radius: outer, width: line, gap: 1.8, indices: minutesLit, color: accent)
                }
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: foreground.opacity(0.35), radius: line * 0.4))
                    arcs(layer, count: 12, radius: inner, width: line * 0.9, gap: 7, indices: hoursLit, color: foreground.opacity(0.9))
                }
            }
            VStack(spacing: disc * 0.02) {
                Text("\(hour):\(String(format: "%02d", minute))")
                    .font(ClockType.compressed(disc * 0.4, .semibold))
                    .foregroundStyle(foreground)
                    .contentTransition(.numericText())
                Text(model.period.uppercased())
                    .font(ClockType.rounded(disc * 0.1, .bold))
                    .foregroundStyle(accent)
            }
            .lineLimit(1)
            .frame(width: disc, height: disc)
            .clockGlass(tint: 0.08, in: Circle())
            .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: minute)
        }
        .frame(width: d, height: d)
    }

    private func legend(size: CGFloat) -> some View {
        let remaining = 60 - model.minute
        let next = model.hour % 12 + 1
        let muted = state.palette.muted.color
        return VStack(alignment: .leading, spacing: size * 0.25) {
            Text(loc("LEFT", "QUEDAN"))
                .font(ClockType.expanded(size * 0.7, .semibold))
                .tracking(size * 0.12)
                .foregroundStyle(muted)
            HStack(alignment: .firstTextBaseline, spacing: size * 0.3) {
                Text("\(remaining)")
                    .font(ClockType.compressed(size * 3.6, .bold))
                    .foregroundStyle(state.palette.accent.color)
                    .contentTransition(.numericText(countsDown: true))
                Text("min")
                    .font(ClockType.rounded(size * 1.2, .semibold))
                    .foregroundStyle(state.palette.foreground.color)
            }
            Text(loc("until \(next) o’clock", next == 1 ? "para la una" : "para las \(next)"))
                .font(ClockType.serif(size * 1.15))
                .italic()
                .foregroundStyle(state.palette.foreground.color.opacity(0.85))
            Text(model.dateLine.uppercased())
                .font(ClockType.expanded(size * 0.62, .semibold))
                .tracking(size * 0.06)
                .foregroundStyle(muted)
                .padding(.top, size * 0.4)
        }
        .lineLimit(1)
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: remaining)
    }
}
