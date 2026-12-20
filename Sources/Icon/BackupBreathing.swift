// When the backup icon breathes, and what each breath costs.
//
// Every frame of the breathing is a new image in the status item, and macOS
// snapshots the status item for the menu bar on every image change, in this
// process (`NSStatusItem _updateReplicants`). Measured on macOS 27 with the
// icon visible: about 9 ms of CPU per frame in a fresh process, and about
// 50 ms in one that had run for 25 days, so a whole backup at four frames a
// second cost 20% of a core. A frame nobody can see is the cheapest one to
// cut, and the meter below puts the cost per frame in the log so a process
// that has grown expensive shows up there rather than in Activity Monitor.

import AppKit
import os

/// Whether the backup icon should be moving.
struct BreathingGate: Equatable, Sendable {
    /// Every display is asleep.
    var screensAsleep = false
    /// The screen is locked.
    var screenLocked = false
    /// Another user has the console (fast user switching).
    var sessionInactive = false
    /// Reduce Motion is on: the icon shows a still backup pose.
    var reduceMotion = false

    /// Somebody could be looking at the menu bar right now.
    var canBeSeen: Bool { !screensAsleep && !screenLocked && !sessionInactive }

    /// The breathing timer should run.
    func breathes(backupRunning: Bool) -> Bool {
        backupRunning && canBeSeen && !reduceMotion
    }

    /// The step the icon shows while a backup runs and the breathing does
    /// not: full opacity, and while Time Machine has no percentage yet the
    /// travelling segment parked in the middle of the bar. Step 0 would park
    /// it before the bar's start, where it draws nothing.
    static let stillPhase = LiftIcon.breatheSteps / 2
}

/// Counts the breathing frames and the CPU they took, for the log and for
/// Instruments (signposts under the app's subsystem, category "MenuBarIcon").
///
/// CPU is the whole process's, so other work during a backup counts too; the
/// tmutil polls run in child processes and do not. That is close enough to
/// tell 9 ms a frame from 50.
@MainActor
final class BreathingMeter {
    struct Summary: Equatable, Sendable {
        var frames: Int
        var seconds: TimeInterval
        var cpuSeconds: TimeInterval
        /// How long the process had been running when the breathing stopped.
        var processAge: TimeInterval

        var cpuShare: Double { seconds > 0 ? cpuSeconds / seconds : 0 }
        var cpuPerFrame: TimeInterval { frames > 0 ? cpuSeconds / Double(frames) : 0 }

        /// One log line. English and fixed-format: it is grepped.
        var logLine: String {
            String(format: "Backup icon breathed %d frames in %.0f s: CPU %.1f s (%.1f%%), %.1f ms a frame, process up %.1f h",
                   frames, seconds, cpuSeconds, cpuShare * 100, cpuPerFrame * 1000, processAge / 3600)
        }
    }

    private let now: () -> TimeInterval
    private let cpu: () -> TimeInterval
    private let launchedAt: TimeInterval
    private var start: (time: TimeInterval, cpu: TimeInterval)?
    private var frames = 0
    private let signposter = OSSignposter(subsystem: "sk.moravcik.tmejectguard", category: "MenuBarIcon")
    private var interval: OSSignpostIntervalState?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         cpu: @escaping () -> TimeInterval = BreathingMeter.processCPUTime) {
        self.now = now
        self.cpu = cpu
        launchedAt = now()
    }

    var isMeasuring: Bool { start != nil }

    func begin() {
        guard start == nil else { return }
        start = (now(), cpu())
        frames = 0
        interval = signposter.beginInterval("Breathing")
    }

    func frame() {
        guard start != nil else { return }
        frames += 1
        signposter.emitEvent("Frame")
    }

    /// Stops measuring. nil when nothing was being measured.
    func end() -> Summary? {
        guard let start else { return nil }
        self.start = nil
        if let interval { signposter.endInterval("Breathing", interval) }
        interval = nil
        let time = now()
        return Summary(frames: frames, seconds: time - start.time,
                       cpuSeconds: cpu() - start.cpu, processAge: time - launchedAt)
    }

    /// User plus system CPU time of this process, in seconds.
    nonisolated static func processCPUTime() -> TimeInterval {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> TimeInterval { TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
