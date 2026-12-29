import SwiftUI

enum AirMotion: Equatable {
    case still, searching
    case running(fan: Double)  // 0...1
}

/// The app icon's particles as moving air: they stream in from the left, part around the reading,
/// and leave smaller on the right. Pollution sets their size, the fan sets their speed.
struct AirDial<Center: View>: View {
    let pm25: Int?
    var motion = AirMotion.still
    @ViewBuilder let center: Center
    @State private var air = Air()
    @State private var visible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // A mask, so SwiftUI can fade between colors while the dots keep moving.
            Rectangle().fill(color)
                .animation(.easeInOut(duration: 0.8), value: color)
                .mask {
                    TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || !visible)) { timeline in
                        Canvas { context, size in
                            air.step(to: timeline.date, reading: pm25, motion: motion, animated: !reduceMotion)
                            context.fill(air.path(in: size), with: .color(.black))
                        }
                    }
                }
                .accessibilityHidden(true)
            center
        }
        .frame(width: 208, height: 208)
        .frame(maxWidth: .infinity)
        .background(WindowVisibility(visible: $visible))
        .animation(reduceMotion ? nil : .smooth, value: pm25)
    }

    private var color: Color {
        if let pm25, case .running = motion { AirBand(pm25: pm25).color } else { .secondary.opacity(0.5) }
    }
}

/// Reports whether the window is on screen. The menu bar panel stays alive after it closes, and
/// SwiftUI would keep animating it.
private struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> NSView { Probe { visible = $0 } }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private let report: (Bool) -> Void

        init(report: @escaping (Bool) -> Void) {
            self.report = report
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewWillMove(toWindow new: NSWindow?) {
            let changed = NSWindow.didChangeOcclusionStateNotification
            NotificationCenter.default.removeObserver(self, name: changed, object: nil)
            if let new { NotificationCenter.default.addObserver(self, selector: #selector(update), name: changed, object: new) }
        }

        @objc private func update() { report(window?.occlusionState.contains(.visible) ?? false) }
    }
}

/// The moving state behind `AirDial`. Speed and size ease toward their targets, so power, fan and
/// pollution changes wind up, wind down and swell instead of jumping.
private final class Air {
    private var last: Date?
    private var time = 0.0
    private var drift = 0.0  // how far the air has moved, in points
    private var speed = 0.0  // points per second
    private var level = 0.0  // pollution, 0...1
    private var rippleAt = 0.0
    private var shown: (reading: Int?, running: Bool) = (nil, false)

    func step(to date: Date, reading: Int?, motion: AirMotion, animated: Bool) {
        let target = min(Double(reading ?? 0) / 150, 1)
        guard animated else {
            (level, drift, speed, rippleAt) = (target, 0, 0, -10)
            return
        }
        let dt = min(max(date.timeIntervalSince(last ?? date), 0), 0.05)  // no leap after the panel was closed
        last = date
        time += dt

        var running = false, targetSpeed = 0.0
        switch motion {
        case .still: break
        case .searching:
            targetSpeed = 10
            if time - rippleAt > 1.4 { rippleAt = time }
        case .running(let fan):
            running = true
            targetSpeed = 10 + 50 * fan
        }
        if shown != (reading, running) {
            if running { rippleAt = time }  // a new reading, or just switched on
            shown = (reading, running)
        }
        let ease = 1 - exp(-3 * dt)
        speed += (targetSpeed - speed) * ease
        level += (target - level) * ease
        drift += speed * dt
    }

    func path(in size: CGSize) -> Path {
        let radius = size.width / 2, hole = radius * 0.56, gap = size.width / 15
        let moved = (drift / gap).rounded(.down), offset = drift - moved * gap
        let age = time - rippleAt, front = hole + age * 130, swell = 1.2 * exp(-2 * age)
        var path = Path()
        for row in -9..<9 {
            let stagger = Self.noise(row, 7) * gap  // so the dots don't line up in columns
            for column in -2...15 {
                let x = -radius + Double(column) * gap + offset + stagger
                let across = min(max((x + radius) / (2 * radius), 0), 1)
                let seed = Self.noise(column - Int(moved), row)  // travels with the dot
                let lane = (Double(row) + 0.5) * gap * 0.8 + sin(time * 1.5 + seed * 6.3) * speed * 0.03
                let (y, squeeze) = Self.streamline(lane: abs(lane), x: x, hole: hole)
                let distance = hypot(x, y)
                let edge = min(max((radius - distance) / 14, 0), 1)
                guard edge > 0 else { continue }

                var r = gap * (0.12 + 0.36 * pow(max(level, 0), 0.6) * (1 - 0.75 * across)) * (0.7 + 0.6 * seed)
                r *= 1 + swell * exp(-pow((distance - front) / 14, 2))
                r = min(r, 0.44 * gap / squeeze) * edge  // squeezed lanes would overlap otherwise
                path.addEllipse(in: CGRect(x: radius + x - r, y: radius + (lane < 0 ? -y : y) - r, width: r * 2, height: r * 2))
            }
        }
        return path
    }

    /// Where air that entered at height `lane` is once it reaches `x`, flowing around a round hole
    /// (ideal flow past a cylinder), and how tightly it's squeezed there.
    private static func streamline(lane: Double, x: Double, hole: Double) -> (y: Double, squeeze: Double) {
        var y = lane + hole, slope = 1.0
        for _ in 0..<8 {
            let d2 = x * x + y * y, h2 = hole * hole
            slope = max(1 - h2 * (x * x - y * y) / (d2 * d2), 0.05)
            y = max(y - (y * (1 - h2 / d2) - lane) / slope, 0)
        }
        return (y, max(slope, 1))
    }

    /// A steady pseudo-random 0...1 for each dot.
    private static func noise(_ a: Int, _ b: Int) -> Double {
        let v = sin(Double(a) * 12.9898 + Double(b) * 78.233) * 43758.5453
        return v - v.rounded(.down)
    }
}
