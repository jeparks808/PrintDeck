import Foundation

/// Where Follow in 3D looks from.
public enum FollowViewpoint: String, CaseIterable, Sendable, Identifiable {
    case overview, camera, front, top

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .overview: "Overview"
        case .camera: "Camera"
        case .front: "Front window"
        case .top: "Bird's eye"
        }
    }
}

/// A place to look from, in printer mm (x right, y to the back, z up from the bed).
public struct ViewPose: Sendable, Equatable {
    public var eye: SIMD3<Float>, forward: SIMD3<Float>, up: SIMD3<Float>
    /// What has to fit in the picture: half its width and height, a unit away from the eye.
    public var halfWidth: Float, halfHeight: Float

    var right: SIMD3<Float> {
        let f = forward, u = up
        return SIMD3(f.y * u.z - f.z * u.y, f.z * u.x - f.x * u.z, f.x * u.y - f.y * u.x)
    }

    /// `up` is made square to `forward`, and turned by `roll` (radians).
    init(eye: SIMD3<Float>, forward f: SIMD3<Float>, roll: Float = 0, halfWidth: Float, halfHeight: Float) {
        self.eye = eye
        forward = f / (f * f).sum().squareRoot()
        up = SIMD3(0, 0, 1)
        self.halfWidth = halfWidth
        self.halfHeight = halfHeight
        var u = up - forward * forward.z
        u /= (u * u).sum().squareRoot()
        up = u
        up = u * cos(roll) - right * sin(roll)
    }

    /// Where a point shows, −1…1 across and up the part that has to fit; nil behind the eye.
    func project(_ p: SIMD3<Float>) -> SIMD2<Float>? {
        let d = p - eye, z = (d * forward).sum()
        guard z > 0 else { return nil }
        return SIMD2((d * right).sum() / z / halfWidth, (d * up).sum() / z / halfHeight)
    }
}

extension FollowViewpoint {
    /// How far across the overview, front and top views see, half their angle's tangent (40°).
    private static let half: Float = 0.36397

    /// The view for a print, with the nozzle at `nozzleZ`.
    ///
    /// `camera` is where the Centauri Carbon's own camera sits. It's fixed to the frame, as the nozzle's height is (the
    /// bed is what goes down), so over the bed it rises with the print. Measured from its pictures, with the nozzle at
    /// known positions and the plate's edges; the real lens bends straight lines, which this leaves out, so things are
    /// typically 1 % of the picture's width from where the camera shows them, and up to 4 % at the edges.
    public func pose(for tp: Toolpath, nozzleZ: Float) -> ViewPose {
        let low = SIMD3(tp.minX, tp.minY, 0), high = SIMD3(tp.maxX, tp.maxY, tp.maxZ)
        switch self {
        case .overview:
            let center = SIMD3((low.x + high.x) / 2, (low.y + high.y) / 2, high.z / 3)
            let d = max(40, (high - low).max() * 0.75) * 2.4
            let away = SIMD3<Float>(0.35, -0.75, 0.6) * d
            return ViewPose(eye: center + away, forward: -away, halfWidth: Self.half, halfHeight: Self.half)
        case .camera:
            let yaw: Float = 138.37 * .pi / 180, pitch: Float = -7.78 * .pi / 180
            return ViewPose(eye: SIMD3(307.5, -20.9, nozzleZ + 26.7),
                            forward: SIMD3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)),
                            roll: 0.69 * .pi / 180, halfWidth: 0.7515, halfHeight: 0.7515 * 480 / 864)
        case .front: return Self.facing(low, high, elevation: 12)    // through the door
        case .top: return Self.facing(low, high, elevation: 68)      // through the glass on top, standing in front
        }
    }

    /// From the front, `elevation` degrees up, as close as the whole print fits.
    private static func facing(_ low: SIMD3<Float>, _ high: SIMD3<Float>, elevation: Float) -> ViewPose {
        let a = elevation * .pi / 180, center = (low + high) / 2
        var pose = ViewPose(eye: center, forward: SIMD3(0, cos(a), -sin(a)), halfWidth: half, halfHeight: half)
        let size = (high - low) / 2, reach = SIMD3(max(30, size.x), max(30, size.y), max(5, size.z))
        var distance: Float = 0
        for i in 0..<8 {
            let c = reach * SIMD3(i & 1 == 0 ? 1 : -1, i & 2 == 0 ? 1 : -1, i & 4 == 0 ? 1 : -1)
            let across = max(abs((c * pose.right).sum()), abs((c * pose.up).sum()))
            distance = max(distance, across * 1.08 / half - (c * pose.forward).sum())
        }
        pose.eye = center - pose.forward * distance
        return pose
    }
}
