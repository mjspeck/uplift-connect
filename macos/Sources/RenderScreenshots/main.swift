// Renders the README's history-window screenshot: the real HistoryView, fed a fixed sample
// week, drawn offscreen at 2x in light mode. Usage: RenderScreenshots <output.png>
// scripts/screenshots/render.sh runs this; CI compares the result with docs/history-window.png.

import AppKit
import SwiftUI
import UpliftHistory
import UpliftTracking

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: RenderScreenshots <output.png>\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])

// Fixed dates (Dec 2–8, 2026, matching the terminal screenshot), so a render doesn't change
// with the day it runs on.
let calendar = Calendar.current
let firstDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2))!
let sittingHours: [Double] = [5, 6, 4, 0, 5.5, 3, 2]
let standingHours: [Double] = [1, 0.5, 2, 0, 1.5, 2.5, 1]
let week = (0..<7).map { day in
    UsageBucket(
        start: calendar.date(byAdding: .day, value: day, to: firstDay)!,
        totals: UsageTotals(sitting: sittingHours[day] * 3600, standing: standingHours[day] * 3600)
    )
}

/// An offscreen window that draws like a focused window on a Retina screen, whatever the
/// machine has: CI runners have a 1x screen (the text came out blurry), and a window that
/// isn't key draws its controls in their inactive, greyed style.
final class RenderWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

MainActor.assumeIsolated {
    let size = NSSize(width: 720, height: 480)
    // The 1:3 preset: 2h a day and 25% standing, so two of the sample days meet it.
    let goal = StandingGoal.presets.first { $0.id == "waterloo" }?.goal
    let view = HistoryView(
        loadDays: { _, _ in week }, loadHours: { _ in [] }, loadTimeline: { _, _ in [] }, loadGoal: { goal }
    )
        .frame(width: size.width, height: size.height)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    host.appearance = NSAppearance(named: .aqua)
    let window = RenderWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    // Draw in sRGB, the space PNGs without a profile are shown in, whatever the screen's
    // color space (Display P3 on recent Macs, possibly none on a CI runner).
    window.colorSpace = .sRGB
    window.contentView = host
    // Let the view load its data and lay out.
    RunLoop.main.run(until: .now + 1)

    // A 2x bitmap, matching the window's scale.
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    do {
        try rep.representation(using: .png, properties: [:])!.write(to: output)
    } catch {
        FileHandle.standardError.write(Data("could not write \(output.path): \(error)\n".utf8))
        exit(1)
    }
}
