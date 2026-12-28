import Foundation
import Testing
@testable import PrintDeckCore

/// Three layers: a 10 × 10 square of outer wall and one infill line in each.
private func squareTower(layers: Int = 3) -> Toolpath {
    var g = "M83\n"
    for l in 0..<layers {
        let z = Double(l + 1) * 0.2
        g += """
        ;LAYER_CHANGE
        ;Z:\(z)
        G1 X0 Y0 Z\(z) F1200
        ;TYPE:Outer wall
        G1 X10 Y0 E1
        G1 X10 Y10 E1
        G1 X0 Y10 E1
        G1 X0 Y0 E1
        ;TYPE:Sparse infill
        G1 X10 Y10 E1

        """
    }
    return Toolpath.parse(Data(g.utf8))
}

@Test func beadMeshIsSolidAndFacesOutward() {
    let tp = squareTower()
    let m = ToolpathMesh(tp, width: 0.5, bed: 256)
    #expect(m.solid)
    #expect(tp.segmentCount == 15)
    #expect(m.positions.count == 15 * 12 * 3)
    #expect(m.normals.count == m.positions.count)
    #expect(m.indices.count == 15 * 18)
    #expect(m.indices.max() == UInt32(15 * 12 - 1))
    // The first segment, X0→10 at Y0 on the first layer: 0.5 wide, 0.2 high, a little longer than the move.
    let v = (0..<12).map { SIMD3(m.positions[$0 * 3], m.positions[$0 * 3 + 1], m.positions[$0 * 3 + 2]) }
    #expect(abs(v.map(\.y).max()! - 0.2) < 1e-4 && abs(v.map(\.y).min()!) < 1e-4)
    #expect(abs(v.map(\.z).max()! - v.map(\.z).min()! - 0.5) < 1e-3)
    #expect(v.map(\.x).min()! < -128 && v.map(\.x).max()! > -118)
    // Every triangle turns counterclockwise around its normal, so lighting treats it as facing out.
    func at(_ a: [Float], _ i: UInt32) -> SIMD3<Float> { let k = Int(i) * 3; return SIMD3(a[k], a[k + 1], a[k + 2]) }
    for t in stride(from: 0, to: m.indices.count, by: 3) {
        let a = at(m.positions, m.indices[t]), b = at(m.positions, m.indices[t + 1]), c = at(m.positions, m.indices[t + 2])
        let u = b - a, w = c - a
        let n = SIMD3(u.y * w.z - u.z * w.y, u.z * w.x - u.x * w.z, u.x * w.y - u.y * w.x)
        #expect((n * at(m.normals, m.indices[t])).sum() > 0)
    }
    #expect(m.colors { Float($0) == 0 ? (1, 0, 0) : (0, 1, 0) }.count == m.positions.count)
}

@Test func bigFilesFallBackToLines() {
    let tp = squareTower()
    let m = ToolpathMesh(tp, width: 0.5, maxSolidSegments: 10)
    #expect(!m.solid)
    #expect(m.positions.count == 15 * 2 * 3)
    #expect(m.normals.isEmpty)
    #expect(m.indices == (0..<30).map { UInt32($0) })
}

@Test func playheadMovesAlongTheLines() {
    let tp = squareTower()
    var h = ToolpathPlayhead(done: 0)
    #expect(abs(h.distance(to: 4, in: tp) - 40) < 1e-3)
    h.advance(15, in: tp, to: 4)
    #expect(h.done == 1)
    let p = h.position(in: tp)!
    #expect(abs(p.x - 10) < 1e-4 && abs(p.y - 5) < 1e-4 && abs(p.z - 0.2) < 1e-4)
    // The line being laid down reaches exactly that far.
    let part = ToolpathMesh(tp, upTo: h, solid: false, width: 0.5, bed: 0)!
    #expect(part.positions.count == 6 && abs(part.positions[5] + 5) < 1e-4)
    // It never passes what the printer has reached, and stays there.
    h.advance(1000, in: tp, to: 4)
    #expect(h.done == 4 && h.along == 0)
    #expect(h.distance(to: 4, in: tp) == 0)
    #expect(ToolpathMesh(tp, upTo: h, solid: true, width: 0.5) == nil)
    h.advance(1000, in: tp, to: 999)
    #expect(h.done == tp.segmentCount)
    #expect(h.position(in: tp) != nil)
    #expect(ToolpathPlayhead(done: 0).position(in: Toolpath()) == nil)
}

@Test func measuresLineSpacing() {
    // Solid infill going back and forth, 0.62 mm apart, joined by short moves at the ends.
    var g = "M83\n;LAYER_CHANGE\n;Z:0.2\nG1 X0 Y0 Z0.2\n;TYPE:Internal solid infill\n"
    for i in 0..<20 {
        let y = Double(i) * 0.62
        g += "G1 X\(i % 2 == 0 ? 0 : 30) Y\(y) E0.1\nG1 X\(i % 2 == 0 ? 30 : 0) Y\(y) E1\n"
    }
    #expect(abs(Toolpath.parse(Data(g.utf8)).lineSpacing() - 0.62) < 0.01)
    #expect(squareTower().lineSpacing() == 0.45)   // no solid areas to measure
}

@Test func outlineShowsWallsUpToTheTop() {
    let tp = squareTower(layers: 40)
    let o = tp.outline(above: 9, maxLayers: 10)
    let layers = Set(o.map { tp.layer(ofSegment: $0) })
    #expect(layers.count == 10)
    #expect(layers.contains(39) && layers.min()! > 9)
    #expect(o == o.sorted())
    #expect(o.allSatisfy { tp.lineType($0) == .outerWall })
    #expect(tp.outline(above: 39).isEmpty)
}

@Test func followColoursStandOut() {
    let black = FollowColors.visible((0, 0, 0))
    #expect(black.0 >= 0.39)
    #expect(FollowColors.visible((1, 1, 0)) == (1, 1, 0))
    #expect(FollowColors.highlight(on: (0, 0, 0)).0 == 1)       // orange on black
    #expect(FollowColors.highlight(on: (1, 0.5, 0.1)).2 == 1)   // blue on orange
}

/// Drives a pretend machine along the tower's path (hops included) and samples it as Klipper would.
private func drive(_ tp: Toolpath, speed: Float, step: Double = 0.25, count: Int) -> [MotionSample] {
    let end = PathPoint(element: tp.segmentCount * 2 - 1, along: 1000)
    return (0..<count).map { i in
        let p = tp.advance(PathPoint(element: 0, along: 0), by: speed * Float(Double(i) * step), limit: end), q = tp.position(p)
        let read = min(tp.segmentCount - 1, tp.advance(p, by: speed * 2, limit: end).segmentsDone)   // read 2 s ahead
        return MotionSample(time: 100 + Double(i) * step, x: q.x, y: q.y, z: q.z, velocity: speed, filePosition: Int(tp.ends[read]))
    }
}

@Test func trackerFollowsTheMachine() {
    let tp = squareTower(layers: 6)
    let samples = drive(tp, speed: 22, count: 40)
    var t = NozzleTracker(tp), last = PathPoint(element: 0, along: 0)
    let end = PathPoint(element: tp.segmentCount * 2 - 1, along: 1000)
    for (i, s) in samples.enumerated() {
        t.add(s)
        #expect(t.lastOffset != nil && t.lastOffset! < 0.01)
        guard i > 0 else { continue }
        // Halfway between two samples it is where the machine was, round the corners too.
        let time = s.time - 0.125, g = t.state(at: time)!
        let real = tp.position(tp.advance(PathPoint(element: 0, along: 0), by: 22 * Float(time - 100), limit: end))
        #expect(abs(g.x - real.x) < 0.1 && abs(g.y - real.y) < 0.1 && abs(g.z - real.z) < 0.02 && g.onPath, "sample \(i): \(g) for \(real), matched \(t.state(at: s.time)!)")
        #expect(g.progress >= last)
        last = g.progress
    }
    #expect(last.segmentsDone > 10)
}

@Test func trackerCarriesOnWhenMessagesAreLate() {
    let tp = squareTower(layers: 6)
    var t = NozzleTracker(tp)
    for s in drive(tp, speed: 20, count: 6) { t.add(s) }   // the last at 1.25 s, 25 mm along
    func real(_ mm: Float) -> (x: Float, y: Float, z: Float) {
        tp.position(tp.advance(PathPoint(element: 0, along: 0), by: mm, limit: PathPoint(element: tp.segmentCount * 2 - 1, along: 0)))
    }
    let late = t.state(at: 102.25)!, r = real(45)   // a second without news: 20 mm further, round two corners
    #expect(abs(late.x - r.x) < 0.1 && abs(late.y - r.y) < 0.1)
    #expect(t.state(at: 110)! == t.state(at: 102.75)!)   // and no further than 1.5 s
    var stopped = NozzleTracker(tp)
    for s in drive(tp, speed: 20, count: 6) { var s = s; if s.time > 101.2 { s.velocity = 0 }; stopped.add(s) }
    #expect(stopped.state(at: 103)! == stopped.state(at: 101.25)!)
}

@Test func planTimesMovesAsKlipperDoes() {
    // 100 mm at 100 mm/s, then back: from rest at 5000 mm/s² it takes 100/100 + 100/5000 s, and it stops to turn round.
    let tp = Toolpath.parse(Data("M83\n;LAYER_CHANGE\n;Z:0.2\nG1 X0 Y0 Z0.2 F6000\n;TYPE:Outer wall\nG1 X100 E5\nG1 X0 E5\n".utf8))
    #expect(tp.feeds == [1000, 1000])
    var limits = MachineLimits()
    limits.cornerVelocity = 9
    let start = PathPoint(element: 1, along: 0)
    let plan = MotionPlan(tp, from: start, speed: 0, time: 50, limits: limits)
    #expect(abs(tp.distance(start, plan.point(at: 50.01)) - 0.25) < 0.02)    // still speeding up
    #expect(abs(tp.distance(start, plan.point(at: 50.51)) - 50) < 0.1)
    #expect(abs(tp.distance(start, plan.point(at: 51.02)) - 100) < 0.1)     // turning round
    #expect(abs(tp.distance(start, plan.point(at: 51.04)) - 101) < 0.1)     // and speeding up again
    // A quarter of the print speed, already moving.
    limits.speedFactor = 0.25
    let slow = MotionPlan(tp, from: PathPoint(element: 1, along: 10), speed: 25, time: 50, limits: limits)
    #expect(abs(tp.position(slow.point(at: 51)).x - 35) < 0.1)
}

@Test func planGoesOnPastTheEndOfALongLine() {
    // Two 250 mm lines at 37.5 mm/s, 1 mm apart: 5 mm before the end of the first, a second on is well into the other.
    let tp = Toolpath.parse(Data("M83\n;LAYER_CHANGE\n;Z:0.2\nG1 X0 Y0 Z0.2 F9000\n;TYPE:SKIN\nG1 X250 E9\nG0 F30000 Y1\nG1 F9000 X0 E9\n".utf8))
    var limits = MachineLimits()
    limits.speedFactor = 0.25
    let plan = MotionPlan(tp, from: PathPoint(element: 1, along: 245), speed: 37.5, time: 0, limits: limits)
    let p = plan.point(at: 1)
    #expect(p.element == 3)
    #expect(abs(p.along - 31.5) < 1.5)
}

@Test func planTakesCornersAndPauses() {
    let tp = Toolpath.parse(Data("""
    M83
    ;LAYER_CHANGE
    ;Z:0.2
    G1 X0 Y0 Z0.2 F6000
    ;TYPE:Outer wall
    G1 X20 E1
    G1 Y20 E1
    G1 E-1 F600
    G0 X0 Y20 F12000
    G1 E1 F600
    G1 X0 Y0 E1 F3000
    """.utf8))
    #expect(tp.feeds == [1000, 1000, 500])
    #expect(tp.hopFeeds.last == 2000)
    #expect(tp.pauses == [2, 0, 200])   // the 0.2 mm lift at the start, and both retractions
    var limits = MachineLimits()
    limits.cornerVelocity = 9
    let a = PathPoint(element: 1, along: 0), plan = MotionPlan(tp, from: a, speed: 100, time: 0, limits: limits)
    // The right angle is taken at the corner speed, 9 mm/s: 20 mm take 0.2 s and slowing down 0.0166 s more.
    let corner = (stride(from: 0.0, to: 1, by: 0.0005).first { plan.point(at: $0).element >= 3 })!
    #expect(abs(corner - 0.2083) < 0.002)
    // It stands still for the retraction before the last line.
    let there = (stride(from: 0.0, to: 1.5, by: 0.0005).first { plan.point(at: $0).element >= 5 })!
    #expect(there > corner + 0.2 + 0.2)
}

@Test func followerIsOnTimeAndSmooth() {
    let tp = squareTower(layers: 6)
    // Readings that come up to 0.6 s late, from a machine doing exactly what the plan says.
    var limits = MachineLimits()
    limits.speedFactor = 0.5
    let start = PathPoint(element: 1, along: 0)
    let real = MotionPlan(tp, from: start, speed: 0, time: 100, limits: limits, seconds: 8)
    var f = NozzleFollower(tp), next = 0, last: PathPoint?, worst: Float = 0
    let end = PathPoint(element: tp.segmentCount * 2 - 1, along: 0)
    let samples = (0..<28).map { i -> MotionSample in
        let t = 100 + Double(i) * 0.25, p = real.point(at: t), q = tp.position(p), d = tp.distance(p, real.point(at: t + 0.001)) * 1000
        var s = MotionSample(time: t, x: q.x, y: q.y, z: q.z, velocity: max(0.1, d),
                             filePosition: Int(tp.ends[min(tp.segmentCount - 1, tp.advance(p, by: 60, limit: end).segmentsDone)]))
        s.limits = limits
        s.received = t + [0, 0.05, 0.6, 0.35, 0.1][i % 5]
        return s
    }
    for k in 0..<(6 * 60) {
        let now = 100 + Double(k) / 60
        while next < samples.count, samples[next].received <= now { f.tracker.add(samples[next]); next += 1 }
        guard let s = f.step(to: now), now > 102 else { continue }
        let r = tp.position(real.point(at: now))
        worst = max(worst, abs(s.x - r.x) + abs(s.y - r.y))
        if let last { #expect(s.progress >= last) }
        last = s.progress
    }
    #expect(worst < 1.5, "worst \(worst)")
}

@Test func trackerHoldsAndLeavesThePath() {
    let tp = squareTower(layers: 6)
    var t = NozzleTracker(tp)
    let samples = drive(tp, speed: 20, count: 9)
    for s in samples { t.add(s) }
    let before = t.state(at: samples.last!.time)!
    // Parked away from the print: the nozzle goes there and nothing more counts as printed.
    var park = samples.last!
    park.time += 0.25
    park.x = 60
    park.y = 80
    t.add(park)
    let away = t.state(at: park.time)!
    #expect(!away.onPath && away.x == 60 && away.y == 80 && away.progress == before.progress)
    // Four seconds without news: still there, then straight on when it returns.
    #expect(t.state(at: park.time + 4)!.x == 60)
    var back = samples.last!
    back.time = park.time + 5
    t.add(back)
    #expect(t.state(at: park.time + 4)!.x == 60)
    #expect(t.state(at: back.time)!.onPath)
}

@Test func motionMessages() {
    var p = MotionParser()
    let first = p.sample(from: #"{"jsonrpc":"2.0","result":{"eventtime":10.5,"status":{"motion_report":{"live_position":[11,20,1.2,5],"live_velocity":37.5},"virtual_sdcard":{"file_position":900},"gcode_move":{"homing_origin":[1,0,0,0]}}},"id":1}"#)
    #expect(first == MotionSample(time: 10.5, x: 10, y: 20, z: 1.2, velocity: 37.5, filePosition: 900))
    // Later messages only carry what changed; without a new position there's nothing to add.
    #expect(p.sample(from: #"{"jsonrpc":"2.0","method":"notify_status_update","params":[{"virtual_sdcard":{"file_position":950}},10.75]}"#) == nil)
    let next = p.sample(from: #"{"jsonrpc":"2.0","method":"notify_status_update","params":[{"motion_report":{"live_position":[12,20,1.2,5]}},11.0]}"#)
    #expect(next == MotionSample(time: 11, x: 11, y: 20, z: 1.2, velocity: 37.5, filePosition: 950))
    #expect(p.sample(from: #"{"jsonrpc":"2.0","method":"notify_proc_stat_update","params":[{}]}"#) == nil)
}

@Test func cameraViewMatchesThePrintersCamera() {
    // The nozzle's place on the bed, and where the tip was in the camera's 864 × 480 picture.
    let seen: [(Float, Float, Float, Float)] = [(7.1, 170.5, 331, 204), (34.9, 141.8, 314, 207), (72.2, 105.4, 286, 218), (88.8, 87, 265, 223),
                                                (99.3, 77.4, 254, 227), (122.5, 53.3, 220, 237), (138.2, 36, 181, 250)]
    for z: Float in [1.92, 100] {   // it moves with the nozzle's height
        let pose = FollowViewpoint.camera.pose(for: squareTower(), nozzleZ: z)
        for s in seen {
            let p = pose.project(SIMD3(s.0, s.1, z))!
            #expect(abs(432 + p.x * 432 - s.2) < 26 && abs(240 - p.y * 240 - s.3) < 26)
        }
    }
}

@Test func frontAndTopViewsFitThePrint() {
    let tp = Toolpath.parse(Data("M83\n;LAYER_CHANGE\nG1 X20 Y40 Z60 F1200\n;TYPE:Outer wall\nG1 X220 E5\nG1 Y120 E5\n".utf8))
    for v in [FollowViewpoint.front, .top] {
        let pose = v.pose(for: tp, nozzleZ: 60)
        var most: Float = 0
        for x: Float in [20, 220] { for y: Float in [40, 120] { for z: Float in [0, 60] {
            let p = pose.project(SIMD3(x, y, z))!
            most = max(most, abs(p.x), abs(p.y))
            #expect((p.x > 0) == (x > 120))   // seen from the front: x runs to the right
        } } }
        #expect(most > 0.9 && most < 0.95)
        #expect(pose.eye.y < 40 && pose.eye.z > 60)
        #expect(pose.project(SIMD3(120, 120, 60))!.y > pose.project(SIMD3(120, 40, 60))!.y)   // the back is further up
    }
}
