#!/usr/bin/env python3
"""Exercise actual achievement list/model lifecycle in an offscreen SwiftUI host.

No windows, screenshots or UI automation. Graphics and external data use small
stand-ins; the list, selection model, scroll model and geometry group are real.
Run after swift test on macOS.
"""
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
from products import BIN

source = (ROOT / 'Sources/NXLibrary/Views/Spotlight/AchievementsScreen.swift').read_text()
start = source.index('private struct AchievementsList: View')
end = source.index('\n/// The trophies,', start)

host = r'''
import AppKit
import SwiftUI
import NXLibraryCore
import ArcanePorting

struct ProbeCanvas {
    var scale: CGFloat = 1
    func u(_ value: CGFloat) -> CGFloat { value * scale }
}
private struct CanvasKey: EnvironmentKey { static let defaultValue = ProbeCanvas() }
private struct MotionKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var seleneCanvas: ProbeCanvas {
        get { self[CanvasKey.self] } set { self[CanvasKey.self] = newValue }
    }
    var seleneReduceMotion: Bool {
        get { self[MotionKey.self] } set { self[MotionKey.self] = newValue }
    }
}
extension View {
    func seleneFont(_ size: CGFloat) -> some View { font(.system(size: size)) }
    func seleneAnimation<V: Equatable>(_ animation: Animation?, value: V) -> some View {
        self.animation(animation, value: value)
    }
}
enum SeleneTheme { static let ink60 = Color.gray }
enum DetailScroll { static let glide = Animation.spring(response: 0.3, dampingFraction: 1) }
enum AchievementsScreen {
    static let rowHeight: CGFloat = 96, rowSpacing: CGFloat = 16, ring: CGFloat = 6
    static let listWidth: CGFloat = 1700, topFade: CGFloat = 40
    static let bottomFade: CGFloat = 110, hintsBand: CGFloat = 84, bottomRoom: CGFloat = 194
}
struct AchievementsScreenRow: View {
    let row: AchievementRow
    let appID: UInt32
    let focused: Bool
    var body: some View { Text(row.name).frame(width: 1700, height: 96) }
}
let initialSummary = AchievementSummary(achievements: (0..<41).map {
    SteamAchievement(apiName: "generated-\($0)", name: "Row \($0)", description: "Generated fixture",
                     hidden: false, icon: nil, grayIcon: nil, unlockedAt: nil)
}, percents: [:])
let rows = initialSummary.screenProjection(.all).rows

@MainActor final class Owner: ObservableObject {
    @Published var model: AchievementsScreenModel? = AchievementsScreenModel(ids: rows.map(\.id))
    @Published var summary = initialSummary
    @Published var reducedMotion = false
    @Published var height: CGFloat = 400
}
struct ScreenHost: View {
    @ObservedObject var model: AchievementsScreenModel
    let summary: AchievementSummary
    var body: some View {
        let rows = summary.screenProjection(model.state.filter, order: model.state.order).rows
        ZStack {
            AchievementsList(scroll: model.scroll, model: model, rows: rows, focused: model.state.index,
                             appID: 42, onFocus: { model.focus($0) })
            if model.state.isDetailOpen { Color.black.opacity(0.5).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: model.state.isDetailOpen)
    }
}
struct Probe: View {
    @ObservedObject var owner: Owner
    var body: some View {
        ZStack {
            if let model = owner.model { ScreenHost(model: model, summary: owner.summary).transition(.opacity) }
        }
        .frame(width: 1712, height: owner.height)
        .environment(\.seleneReduceMotion, owner.reducedMotion)
        .animation(.timingCurve(0.32, 0.72, 0, 1, duration: 0.32), value: owner.model != nil)
    }
}

@main struct Check {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failures = 0
        func require(_ condition: Bool, _ message: String) {
            if !condition { failures += 1; print("FAIL: " + message) }
        }
        for reducedMotion in [false, true] {
            let owner = Owner()
            owner.reducedMotion = reducedMotion
            let host = NSHostingView(rootView: Probe(owner: owner))
            host.frame = CGRect(x: 0, y: 0, width: 1712, height: 400)
            func settle(_ steps: Int = 10) {
                for _ in 0..<steps {
                    _ = host.fittingSize
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
            }
            func walk(_ label: String) {
                let model = owner.model!
                for _ in 0..<12 { _ = model.handle(.navigateDown, summary: owner.summary) }
                settle()
                require(model.state.index == 12, label + ": selection reaches row 12")
                require(model.scroll.state.content > 4000 && model.scroll.state.visible == owner.height,
                        label + ": current list receives its geometry")
                require(model.scroll.state.offset > 1000, label + ": viewport follows selection")
            }
            settle()
            walk("First open")

            owner.model!.focus(0)
            for _ in 0..<5 {
                _ = owner.model!.handle(.confirm, summary: owner.summary)
                settle(1)
                _ = owner.model!.handle(.cancel, summary: owner.summary)
                settle(1)
            }
            walk("Repeated first-row details")

            // The outgoing view is still in its 320 ms transition when the new model arrives.
            for index in 0..<3 {
                owner.model = nil
                settle(1)
                owner.model = AchievementsScreenModel(ids: rows.map(\.id))
                settle()
                walk("Rapid reopening \(index), reduced motion \(reducedMotion)")
            }

            owner.model = nil
            settle(40)
            owner.model = AchievementsScreenModel(ids: rows.map(\.id))
            settle()
            walk("Reopening after transition")
            owner.height = 320
            host.frame.size.height = 320
            settle()
            require(owner.model!.scroll.state.visible == 320, "Resizing reports the new viewport")
            // The same game's rarity/name/description can arrive after the initial projection.
            let model = owner.model!
            let before = owner.summary.screenProjection(model.state.filter, order: model.state.order)
            let selectedID = model.state.focusedID
            require(model.openDetail(), "Open detail on selected achievement before reread")
            var refreshedRows: [SteamAchievement] = []
            var refreshedPercents: [String: Double] = [:]
            for index in 0..<41 {
                let id = "generated-\(index)"
                let unlockedAt: Date? = index == 40 ? Date(timeIntervalSince1970: 1) : nil
                refreshedRows.append(SteamAchievement(apiName: id, name: "Refreshed \(index)",
                                                       description: "Updated fixture", hidden: false,
                                                       icon: nil, grayIcon: nil, unlockedAt: unlockedAt))
                refreshedPercents[id] = Double(index)
            }
            let refreshed = AchievementSummary(achievements: refreshedRows, percents: refreshedPercents)
            owner.summary = refreshed
            let after = refreshed.screenProjection(model.state.filter, order: model.state.order)
            model.setIDs(after.rows.map(\.id))
            settle()
            require(before !== after, "Refreshed same IDs cannot retain old projection")
            require(model.state.focusedID == selectedID && model.state.isDetailOpen,
                    "Reread retains detail on selected ID after reorder")
            require(after.rows.first?.id == "generated-40" && after.rows.first?.name == "Refreshed 40",
                    "Updated rows contain fresh unlock and title")
            model.closeDetail()
            model.cycleOrder(summary: refreshed)
            settle()
            require(model.state.ids == refreshed.screenProjection(.all, order: .rarest).rows.map(\.id),
                    "Order change uses matching active projection IDs")
            model.setFilter(.locked, summary: refreshed)
            settle()
            require(model.state.ids == refreshed.screenProjection(.locked, order: .rarest).rows.map(\.id)
                    && model.state.index == 0, "Filter change preserves order and resets focus")
            require(host.window == nil, "Probe must never display a window")
        }
        if failures > 0 { exit(1) }
        print("Achievement scroll checks passed: first-row details, rapid/settled reopening, resize, reduced motion, refresh identity and filter/order projections. No windows displayed.")
    }
}
''' + source[start:end]

with tempfile.TemporaryDirectory(prefix='achievement-scroll-check-') as folder:
    scratch = Path(folder)
    swift = scratch / 'check.swift'
    swift.write_text(host)
    executable = scratch / 'check'
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN), str(swift),
                    str(ROOT / 'Sources/NXLibrary/Models/GamepadType.swift'),
                    str(ROOT / 'Sources/NXLibrary/ViewModels/AchievementsScreenModel.swift'),
                    str(ROOT / 'Sources/NXLibrary/ViewModels/ListScroll.swift'),
                    str(ROOT / 'Sources/NXLibrary/Views/Components/GlideGroup.swift'),
                    str(ROOT / 'Sources/NXLibrary/Views/Components/SeleneActionButton.swift'),
                    str(BIN / 'NXLibraryCore.o'), str(BIN / 'ArcanePorting.o'), '-o', str(executable)], cwd=ROOT, check=True)
    subprocess.run([str(executable)], check=True,
                   env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)))
