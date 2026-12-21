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
    /// Something the app lives through over days, repeated between measured
    /// windows to see whether it makes a frame dearer: "appearance" flips
    /// NSApp.appearance light and dark `churnCount` times; "fullscreen" takes
    /// a window of its own in and out of a full screen Space that many times.
    var churn: String?
    var churnCount = 50.0

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        if let first = it.next() { mode = first }
        while let flag = it.next() {
            if flag == "--appearance" { appearance = it.next(); continue }
            if flag == "--churn" { churn = it.next(); continue }
            guard let value = it.next().flatMap(Double.init) else { break }
            switch flag {
            case "--hz": hz = value
            case "--seconds": seconds = value
            case "--warmup": warmup = value
            case "--rounds": rounds = value
            case "--churn-count": churnCount = value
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

/// How many times AppKit re-snapshotted the status item for the menu bar.
/// Counted by swapping in a wrapper for the private `_updateReplicants`; a
/// bench-only probe, never in the app. Zero if the method is not there.
nonisolated(unsafe) var replicantUpdates = 0

func countReplicantUpdates() {
    let selector = NSSelectorFromString("_updateReplicants")
    guard let method = class_getInstanceMethod(NSStatusItem.self, selector) else { return }
    typealias Imp = @convention(c) (AnyObject, Selector) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Imp.self)
    let wrapper: @convention(block) (AnyObject) -> Void = { item in
        replicantUpdates += 1
        original(item, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(wrapper))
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

/// A full screen Space is a new place the menu bar has to show the icon in.
@MainActor
func fullscreenChurn(_ times: Int, then next: @escaping @MainActor () -> Void) {
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.collectionBehavior = [.fullScreenPrimary]
    window.isReleasedWhenClosed = false
    NSApplication.shared.setActivationPolicy(.regular)
    window.makeKeyAndOrderFront(nil)
    NSApplication.shared.activate()
    var left = times * 2
    func toggle() {
        guard left > 0 else {
            window.orderOut(nil)
            NSApplication.shared.setActivationPolicy(.accessory)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { next() }
            return
        }
        left -= 1
        window.toggleFullScreen(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { toggle() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { toggle() }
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

    @ObservationIgnored private var updatesStart = 0

    private func measure() {
        updatesStart = replicantUpdates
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
        let updates = replicantUpdates - updatesStart
        let perFrame2 = frames > 0 ? String(format: "%.2f", Double(updates) / Double(frames)) : "-"
        print(String(format: "round=%d mode=%@ hz=%.1f frames=%d wall=%.1fs cpu=%.3fs cpu%%=%.2f ms/frame=%@ snapshots=%d snapshots/frame=%@",
                     round, options.mode, options.hz, frames, wall, cpu, cpu / wall * 100, perFrame, updates, perFrame2))
        fflush(stdout)
        if Double(round) >= options.rounds { exit(0) }
        churn { self.measure() }
    }

    /// Runs the churn between two measured windows, outside both.
    private func churn(then next: @escaping @MainActor () -> Void) {
        if options.churn == "fullscreen" { return fullscreenChurn(Int(options.churnCount), then: next) }
        guard options.churn == "appearance" else { return next() }
        var left = Int(options.churnCount) * 2
        func flip() {
            guard left > 0 else {
                NSApplication.shared.appearance = nil
                // Let the last flip's redraws land before measuring again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { next() }
                return
            }
            left -= 1
            NSApplication.shared.appearance = NSAppearance(named: left % 2 == 0 ? .aqua : .darkAqua)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { flip() }
        }
        flip()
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

countReplicantUpdates()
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
