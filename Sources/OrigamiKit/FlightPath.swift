import CoreGraphics
import Foundation
import simd

/// A random way for the finished plane or crane to leave the screen, in 3D. It takes off to
/// the right, then either glides on, climbing or sinking, or makes one long turn away from the
/// viewer and leaves to the left. It never turns more than once. It always travels the way
/// its nose points, so easing the nose round is what bends the path. Pure maths, and the same
/// seed always gives the same flight.
struct FlightPath {

    /// The fastest anything may turn, in radians a second. Much faster than this looks like a
    /// glitch rather than flying.
    static let fastestTurn = 160 * Double.pi / 180
    /// The same for a flight that only glides, which has no need to hurry.
    static let fastestGlide = 90 * Double.pi / 180
    /// The longest a glide may last, and a flight that turns round.
    static let longestGlide = 1.6
    static let longest = 2.6

    /// How the plane is turned, in radians, on top of the camera's downward tilt. Applied
    /// yaw, then pitch, then roll.
    struct Attitude {
        /// Positive swings the nose away from the viewer and round to the left.
        var yaw: Double
        /// Positive lifts the nose.
        var pitch: Double
        /// Leans to one side about the nose; turning left leans it negative.
        var roll: Double
    }

    struct Pose {
        var position: SIMD3<Double>
        var attitude: Attitude
    }

    /// What the flight has to fit around. Positions are relative to the window's centre.
    struct Setting {
        let window: CGRect
        let canvas: CGSize
        let eyeDistance: Double
        /// The size flights are measured in: about the plane's own.
        let length: Double
        /// The corners of a box round the plane, from its middle, nose along x and wings
        /// raised towards y.
        let box: [SIMD3<Double>]
        /// The middle of the plane as it takes off.
        let start: SIMD3<Double>
        /// A shift applied on screen, after perspective.
        let offset: SIMD2<Double>
        let cameraTilt: Double
        let attitude: Attitude

        func onScreen(_ point: SIMD3<Double>) -> SIMD2<Double> {
            let centre = SIMD2<Double>(window.midX, window.midY)
            return centre + offset + SIMD2(point.x, point.y) / (1 - point.z / eyeDistance)
        }
    }

    let duration: Double
    /// Evenly spaced in time.
    private let poses: [Pose]

    /// Where it is a given time after take-off. It leaves at once and only ever speeds up.
    func pose(at time: Double) -> Pose {
        let progress = min(max(time / duration, 0), 1) * Double(poses.count - 1)
        let index = min(Int(progress), poses.count - 2)
        let part = progress - Double(index)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * part }
        let a = poses[index]
        let b = poses[index + 1]
        return Pose(
            position: a.position + (b.position - a.position) * part,
            attitude: Attitude(
                yaw: mix(a.attitude.yaw, b.attitude.yaw),
                pitch: mix(a.attitude.pitch, b.attitude.pitch),
                roll: mix(a.attitude.roll, b.attitude.roll)
            )
        )
    }

    init(setting: Setting, seed: UInt64) {
        var random = SplitMix(state: seed)
        // Not every route fits every window: some would come too close, or have to be slowed
        // down too much to bend gently. Keep to the kind picked first while there is hope.
        let first = Route.allCases.randomElement(using: &random)!
        for route in [first] + Route.allCases.shuffled(using: &random) {
            let turns = route.turnsRound
            for _ in 0..<60 {
                let glide = Glide(route, setting, &random)
                guard let poses = Self.fly(glide, setting) else { continue }
                let flight = FlightPath(poses: poses, along: glide, setting: setting, turnsRound: turns)
                if flight.duration <= (turns ? Self.longest : Self.longestGlide) {
                    self = flight
                    return
                }
            }
        }
        let glide = Glide.plain(setting)
        self.init(
            poses: Self.fly(glide, setting, checked: false)!, along: glide, setting: setting,
            turnsRound: false
        )
    }

    private init(poses: [Pose], along glide: Glide, setting: Setting, turnsRound: Bool) {
        self.poses = poses
        // Longer routes take longer, but not in proportion. Then slow down as much as it takes
        // for the bend to stay gentle.
        let distance = glide.distance(at: Double(poses.count - 1) * Self.step) * setting.length
        let natural = 0.45 + 0.35 * distance / setting.canvas.width
        let limit = turnsRound ? Self.fastestTurn : Self.fastestGlide
        duration = max(natural, Self.sharpestTurn(poses) / limit)
    }

    /// The fastest it would turn if the whole flight took one second.
    private static func sharpestTurn(_ poses: [Pose]) -> Double {
        let turned = poses.map { rotation(cameraTilt: 0, $0.attitude) }
        return zip(turned.dropFirst(), turned).map { later, earlier in
            let change = earlier.inverse * later
            return 2 * atan2(simd_length(change.imag), abs(change.real)) * Double(poses.count - 1)
        }.max() ?? 0
    }

    // MARK: - Steering

    private enum Route: CaseIterable {
        case rightAndUp, rightAndDown, leftAndUp, leftAndDown

        var turnsRound: Bool { self == .leftAndUp || self == .leftAndDown }
    }

    /// The flight's one bend, which it eases into, holds and eases out of. Heading and climb
    /// change together, so it reads as a single movement. Distances are in plane lengths, so
    /// small and large windows fly alike. Time is counted in bends: 1 is when the bend is over.
    private struct Glide {
        let length: Double
        /// How far it turns and tips over that length, in radians.
        let yaw: Double
        let pitch: Double
        /// How strongly it speeds up. Turning round starts slower, to turn in less room, and
        /// then races away.
        let acceleration: Double
        /// How much of the bend's length is flown at a steady speed, so a slow start still
        /// leaves at once.
        let steady: Double

        /// - Parameters:
        ///   - yaw: the way to be heading afterwards, as is `pitch`.
        init(
            length: Double, yaw: Double, pitch: Double, turnsRound: Bool = false, _ setting: Setting
        ) {
            self.length = length
            self.yaw = yaw - setting.attitude.yaw
            self.pitch = pitch - setting.attitude.pitch
            acceleration = turnsRound ? 2.6 : 1.8
            steady = turnsRound ? 0.25 : 0
        }

        /// How far it has flown.
        func distance(at time: Double) -> Double {
            length * (steady * time + (1 - steady) * pow(time, acceleration))
        }

        static func plain(_ setting: Setting) -> Glide {
            Glide(length: 2, yaw: 0.15, pitch: 0.2, setting)
        }

        init(_ route: Route, _ setting: Setting, _ random: inout SplitMix) {
            func roll(_ range: ClosedRange<Double>) -> Double { .random(in: range, using: &random) }
            // It takes off with its nose towards the viewer, so it has to ease away again, and
            // with the camera looking down, a steeper climb brings it nearer too.
            switch route {
            case .rightAndUp:
                let pitch = roll(0.08...0.65)
                self.init(
                    length: roll(2...4), yaw: 0.25 * pitch + roll(0.02...0.25), pitch: pitch, setting
                )
            case .rightAndDown:
                self.init(length: roll(2...4), yaw: roll(0...0.3), pitch: roll(-0.7 ... -0.1), setting)
            case .leftAndUp, .leftAndDown:
                // Small windows have further to go, so they can take a wider turn.
                let widest = min(max(2.5, setting.canvas.width / setting.length), 4)
                self.init(
                    length: roll(1.2...widest), yaw: roll(2.4...3.6),
                    pitch: route == .leftAndUp ? roll(0.05...0.5) : roll(-0.8 ... -0.2),
                    turnsRound: true, setting
                )
            }
        }

        func attitude(at time: Double, from start: Attitude) -> Attitude {
            let (done, rate) = Self.bend(min(time, 1))
            return Attitude(
                yaw: start.yaw + yaw * done,
                pitch: start.pitch + pitch * done,
                // Lean into the bend and back out, by how hard it is bending.
                roll: start.roll - rate * yaw * 0.12
            )
        }

        /// How much of the bend is done, and how fast it is going, partway along. A long even
        /// curve with soft ends, rather than one sharp moment in the middle.
        private static func bend(_ x: Double) -> (done: Double, rate: Double) {
            let ease = 0.3
            let near = min(x, 1 - x)
            let u = min(near / ease, 1)
            let done = (ease * (u * u * u - u * u * u * u / 2) + max(0, near - ease)) / (1 - ease)
            return (x <= 0.5 ? done : 1 - done, u * u * (3 - 2 * u) / (1 - ease))
        }
    }

    /// How finely the path is sampled, in bends.
    private static let step = 0.01

    /// Follows a glide until the plane is off the canvas. Nil if it would come too near the
    /// viewer or shrink too far into the distance.
    private static func fly(_ glide: Glide, _ setting: Setting, checked: Bool = true) -> [Pose]? {
        let length = setting.length
        let nearLimit = min(0.95 * length, 0.576 * setting.eyeDistance)
        var position = setting.start
        var poses: [Pose] = []
        for index in 0..<1000 {
            let time = Double(index) * step
            let attitude = glide.attitude(at: time, from: setting.attitude)
            poses.append(Pose(position: position, attitude: attitude))

            let turned = rotation(cameraTilt: setting.cameraTilt, attitude)
            let corners = setting.box.map { position + turned.act($0) }
            if checked {
                let nearest = corners.map(\.z).max() ?? 0
                if nearest > nearLimit || position.z < -2.6 * length { return nil }
            }

            let seen = corners.map(setting.onScreen)
            let gone = seen.allSatisfy { $0.x > setting.canvas.width } || seen.allSatisfy { $0.x < 0 }
                || seen.allSatisfy { $0.y > setting.canvas.height } || seen.allSatisfy { $0.y < 0 }
            // A window hanging off the edge can start out of sight; it still needs a path.
            if gone, poses.count > 1 { return poses }
            let flown = glide.distance(at: time + step) - glide.distance(at: time)
            position += turned.act(SIMD3(1, 0, 0)) * flown * length
        }
        return checked ? nil : poses
    }

    static func rotation(cameraTilt: Double, _ attitude: Attitude) -> simd_quatd {
        simd_quatd(angle: cameraTilt, axis: SIMD3(1, 0, 0))
            * simd_quatd(angle: attitude.yaw, axis: SIMD3(0, 1, 0))
            * simd_quatd(angle: attitude.pitch, axis: SIMD3(0, 0, 1))
            * simd_quatd(angle: attitude.roll, axis: SIMD3(1, 0, 0))
    }
}

/// A small seedable generator, so a flight can be repeated in tests.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
