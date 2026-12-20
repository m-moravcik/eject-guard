import XCTest
@testable import TMEjectGuardIcon

/// Every breathing frame is a menu bar snapshot that costs real CPU, so the
/// breathing must stop whenever nobody can see it, and the still pose it
/// stops on must still say "backing up".
@MainActor
final class BackupBreathingTests: XCTestCase {
    func testBreathesOnlyWhileABackupRunsAndSomebodyCanSeeIt() {
        let visible = BreathingGate()
        XCTAssertTrue(visible.breathes(backupRunning: true))
        XCTAssertFalse(visible.breathes(backupRunning: false))

        let hidden: [BreathingGate] = [
            BreathingGate(screensAsleep: true),
            BreathingGate(screenLocked: true),
            BreathingGate(sessionInactive: true),
            BreathingGate(reduceMotion: true),
        ]
        for gate in hidden {
            XCTAssertFalse(gate.breathes(backupRunning: true), "\(gate)")
        }
    }

    func testReduceMotionIsStillSeen() {
        // Reduce Motion stops the movement, not the icon: it still updates
        // with the percentage.
        XCTAssertTrue(BreathingGate(reduceMotion: true).canBeSeen)
        XCTAssertFalse(BreathingGate(screenLocked: true).canBeSeen)
    }

    func testStillPoseShowsTheBackup() {
        // Without a percentage, step 0 parks the travelling segment before
        // the bar, where it draws nothing: a still backup icon would read as
        // an empty bar. The still step has to show the segment, at full ink.
        let still = LiftIcon.pose(.backingUp, percent: nil, phase: BreathingGate.stillPhase, guarding: true)
        XCTAssertGreaterThan(still.fillTo, 0.1)
        XCTAssertLessThan(still.fillFrom, still.fillTo)
        XCTAssertEqual(still.fillOpacity, 1, accuracy: 0.001)

        let withPercent = LiftIcon.pose(.backingUp, percent: 0.4, phase: BreathingGate.stillPhase, guarding: true)
        XCTAssertEqual(withPercent.fillTo, 0.4, accuracy: 0.001)
        XCTAssertEqual(withPercent.fillOpacity, 1, accuracy: 0.001)
    }

    func testMeterReportsCostPerFrame() {
        var time: TimeInterval = 1000
        var cpu: TimeInterval = 5
        let meter = BreathingMeter(now: { time }, cpu: { cpu })
        XCTAssertNil(meter.end(), "nothing measured yet")

        time += 3600
        meter.begin()
        for _ in 0..<240 { meter.frame() }
        time += 60
        cpu += 12
        // A second begin while measuring does not restart the count.
        meter.begin()
        let summary = meter.end()

        XCTAssertEqual(summary?.frames, 240)
        XCTAssertEqual(summary?.seconds ?? 0, 60, accuracy: 0.001)
        XCTAssertEqual(summary?.cpuPerFrame ?? 0, 0.05, accuracy: 0.0001)
        XCTAssertEqual(summary?.cpuShare ?? 0, 0.2, accuracy: 0.0001)
        XCTAssertEqual(summary?.processAge ?? 0, 3660, accuracy: 0.001)
        XCTAssertEqual(summary?.logLine,
                       "Backup icon breathed 240 frames in 60 s: CPU 12.0 s (20.0%), 50.0 ms a frame, process up 1.0 h")
        XCTAssertFalse(meter.isMeasuring)
        XCTAssertNil(meter.end())
    }

    func testFramesOutsideAMeasurementAreNotCounted() {
        let meter = BreathingMeter(now: { 0 }, cpu: { 0 })
        meter.frame()
        meter.begin()
        meter.frame()
        XCTAssertEqual(meter.end()?.frames, 1)
    }

    func testProcessCPUTimeAdvances() {
        let before = BreathingMeter.processCPUTime()
        var x = 0.0
        for i in 0..<2_000_000 { x += sin(Double(i)) }
        XCTAssertGreaterThan(BreathingMeter.processCPUTime(), before, "\(x)")
    }
}
