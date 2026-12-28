#if os(iOS)
import Foundation
import QuartzCore
import PrintDeckCore

/// The real nozzle's movement, for Follow in 3D: listens to the machine's live position and says where the nozzle is on
/// the toolpath right now. Positions arrive every quarter of a second, each stamped with the printer's clock, and some
/// over a second late; from the newest one on, the nozzle goes as the machine plans to (`NozzleFollower`), so it's on
/// time however late they are.
@MainActor final class FollowMotion {
    private var follower: NozzleFollower?
    /// This device's clock minus the printer's, for the promptest message lately.
    private var offset = 0.0
    /// The same, as used: changes are eased in, so they never show as a jump.
    private var lag = 0.0
    private var received = 0
    private var shownTime = 0.0
    private var lostAt: CFTimeInterval?

    /// Listens until cancelled, reconnecting when the connection drops.
    func run(_ client: any PrinterClient, _ toolpath: Toolpath) async {
        defer { follower = nil }
        while !Task.isCancelled {
            guard let feed = client.motion() else { return }
            received = 0
            do {
                for try await s in feed {
                    if received == 0 {   // a new connection starts afresh
                        follower = NozzleFollower(toolpath)
                        shownTime = 0
                    }
                    keepTime(s)
                    follower?.tracker.add(s)
                    lostAt = nil
                }
            } catch {}
            if lostAt == nil { lostAt = CACurrentMediaTime() }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
    }

    private func keepTime(_ s: MotionSample) {
        let d = s.received - s.time
        offset = received == 0 ? d : min(offset + 0.0005, d)   // creeps up, in case the clocks drift apart
        received += 1
        lag = received < 8 ? offset : lag + max(-0.02, min(0.02, offset - lag))
    }

    /// Where the nozzle is at a moment on this device's clock (`CACurrentMediaTime`); nil without live positions.
    func state(at now: CFTimeInterval) -> NozzleTracker.State? {
        if let lostAt, now - lostAt > 4 { return nil }
        shownTime = max(shownTime, now - lag)
        return follower?.step(to: shownTime)
    }
}
#endif
