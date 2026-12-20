// What one frame of the backup breathing costs in the menu bar, measured
// rather than guessed. See bench.sh.
//
// Puts a real status item in the menu bar and swaps its image at a fixed
// rate, through one of two paths:
//
//   swiftui  a MenuBarExtra whose label is the same Image the app draws
//   appkit   an NSStatusItem whose button.image is set directly
//   idle     the MenuBarExtra, never changed: the floor to subtract
//
// After a warm-up it reads this process's CPU time (user + system) over the
// measured window and prints the CPU share and the cost of one frame. The
// frames are the app's own LiftIcon poses, cached exactly as the app caches
// them, so only the path to the menu bar differs between the modes.

import AppKit
import SwiftUI

struct Options {
    var mode = "swiftui"
    var hz = 4.0
    var seconds = 20.0
    var warmup = 3.0
    /// Measured windows in a row, to see whether a frame gets dearer the
    /// longer the process runs.
    var rounds = 1.0
    /// "light" or "dark" forces NSApp.appearance, to test a process whose
    /// appearance differs from the menu bar's.
    var appearance: String?

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        if let first = it.next() { mode = first }
        while let flag = it.next() {
            if flag == "--appearance" { appearance = it.next(); continue }
            guard let value = it.next().flatMap(Double.init) else { break }
            switch flag {
            case "--hz": hz = value
            case "--seconds": seconds = value
            case "--warmup": warmup = value
            case "--rounds": rounds = value
            default: break
            }
        }
    }
}

let options = Options(CommandLine.arguments)
guard ["swiftui", "appkit", "idle"].contains(options.mode) else {
    FileHandle.standardError.write(Data("usage: bench swiftui|appkit|idle [--hz N] [--seconds N] [--warmup N]\n".utf8))
    exit(2)
}

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

@MainActor
func benchPose(_ phase: Int) -> LiftIcon.Pose {
    LiftIcon.pose(.backingUp, percent: nil, phase: phase, guarding: true)
}

/// Drives the frames and keeps the score.
@MainActor @Observable
final class Driver {
    private(set) var phase = 0
    @ObservationIgnored var onFrame: (@MainActor (Int) -> Void)?
    @ObservationIgnored private var frames = 0
    @ObservationIgnored private var cpuStart = 0.0
    @ObservationIgnored private var wallStart = 0.0
    @ObservationIgnored private var round = 0

    func start() {
        // Every pose drawn once up front, as the app's cache would hold them
        // after the first cycle.
        for step in 0..<LiftIcon.breatheSteps { _ = LiftIcon.image(benchPose(step)) }
        if options.mode != "idle" {
            let timer = Timer(timeInterval: 1 / options.hz, repeats: true) { _ in
                MainActor.assumeIsolated { self.advance() }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + options.warmup) { self.measure() }
    }

    private func measure() {
        frames = 0
        cpuStart = cpuSeconds()
        wallStart = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + options.seconds) { self.report() }
    }

    private func advance() {
        phase = (phase + 1) % LiftIcon.breatheSteps
        frames += 1
        onFrame?(phase)
    }

    private func report() {
        let cpu = cpuSeconds() - cpuStart
        let wall = ProcessInfo.processInfo.systemUptime - wallStart
        let perFrame = frames > 0 ? String(format: "%.2f", cpu / Double(frames) * 1000) : "-"
        round += 1
        print(String(format: "round=%d mode=%@ hz=%.1f frames=%d wall=%.1fs cpu=%.3fs cpu%%=%.2f ms/frame=%@",
                     round, options.mode, options.hz, frames, wall, cpu, cpu / wall * 100, perFrame))
        fflush(stdout)
        if Double(round) >= options.rounds { exit(0) }
        measure()
    }
}

let driver = MainActor.assumeIsolated { Driver() }

struct BenchApp: App {
    var body: some Scene {
        MenuBarExtra {
            Text(verbatim: "bench")
        } label: {
            // StatusIconArt's body, verbatim.
            Image(nsImage: LiftIcon.image(benchPose(driver.phase)))
                .renderingMode(.template)
                .accessibilityLabel(Text(verbatim: "Eject Guard bench"))
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppKitBench: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = LiftIcon.image(benchPose(0))
        item.button?.setAccessibilityLabel("Eject Guard bench")
        self.item = item
        driver.onFrame = { [weak self] phase in
            self?.item?.button?.image = LiftIcon.image(benchPose(phase))
        }
        driver.start()
    }
}

MainActor.assumeIsolated {
    switch options.appearance {
    case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
    case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    default: break
    }
    switch options.mode {
    case "appkit":
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppKitBench()
        app.delegate = delegate
        app.run()
    default:
        NSApplication.shared.setActivationPolicy(.accessory)
        DispatchQueue.main.async { driver.start() }
        BenchApp.main()
    }
}
