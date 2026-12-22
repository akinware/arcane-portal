#!/usr/bin/env python3
"""Exercise larger text, keyboard focus and reduced motion in migrated Selene views.

Compiles the real SwiftUI views and SetupCheckView+Input methods offscreen with
NSHostingView (no windows, player data, screenshots or UI automation).
Run after swift test on macOS.
"""
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
from products import BIN


def declaration(path, signature):
    source = (ROOT / path).read_text()
    start = source.index(signature)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


setup_input = 'Sources/NXLibrary/Views/Setup/SetupCheckView+Input.swift'
setup_methods = '\n'.join(
    declaration(setup_input, sig)
    for sig in (
        '    func handle(',
        '    func move(',
        '    func placeInitialFocus(',
        '    private func navigate(',
        '    func activate(',
        '    func backToFound(',
        '    func close(',
        '    func shake(',
    )
)

host = r'''
import AppKit
import Foundation
import SwiftUI
import NXLibraryCore
import ArcanePorting

// MARK: - Minimal stand-ins for app-level services & external backdrop surfaces

final class ThemeStoreStub {
    var palette: SelenePalette = .fallback
}
enum ThemeStore {
    static let shared = ThemeStoreStub()
}

@MainActor final class SoundEffectService {
    enum Cue: Equatable { case focus, key, click, back, error }
    static let shared = SoundEffectService()
    var played: [Cue] = []
    func play(_ cue: Cue) { played.append(cue) }
}

struct SeleneBackdropStyle: Equatable {
    var palette: SelenePalette = .fallback
    var wallpaperURL: URL?
    var sizing: BackgroundSizing = .fill
    var animated = true
    var brightness: WallpaperBrightness = .balanced
}
extension WallpaperBrightness {
    var mask: LinearGradient {
        LinearGradient(stops: stops.map { .init(color: .black.opacity($0.opacity), location: $0.location) },
                       startPoint: .leading, endPoint: .trailing)
    }
}
private struct SeleneBackdropStyleKey: EnvironmentKey {
    static let defaultValue = SeleneBackdropStyle()
}
extension EnvironmentValues {
    var seleneBackdropStyle: SeleneBackdropStyle {
        get { self[SeleneBackdropStyleKey.self] }
        set { self[SeleneBackdropStyleKey.self] = newValue }
    }
}

struct WallpaperThumb: View {
    let url: URL
    var body: some View { Color.clear }
}

@MainActor enum LiveBackdropProbe {
    static var mounts = 0
    static var lastPlaying: Bool? = nil
    static func reset() { mounts = 0; lastPlaying = nil }
    static func record(playing: Bool) { mounts += 1; lastPlaying = playing }
}
struct LiveBackdrop: View {
    let url: URL
    let playing: Bool
    let onReady: (Bool) -> Void
    var body: some View {
        let _ = LiveBackdropProbe.record(playing: playing)
        Color.clear
    }
}

@MainActor enum MoonlightBackdropProbe {
    static var lastMoving: Bool? = nil
    static var lastAsImage: Bool? = nil
    static func reset() { lastMoving = nil; lastAsImage = nil }
    static func record(moving: Bool, asImage: Bool) { lastMoving = moving; lastAsImage = asImage }
}
struct MoonlightBackdrop: View {
    let accent: Color
    let ink: Color
    let moving: Bool
    let asImage: Bool
    let surface: MoonlightSurface
    var body: some View {
        let _ = MoonlightBackdropProbe.record(moving: moving, asImage: asImage)
        Color.clear
    }
}

struct SeleneShades: View {
    let shade: BackgroundShade
    let scrim: Color
    var body: some View { Color.clear }
}

enum GameIconProvider {
    // The layout fixture supplies fixed artwork and does not invalidate it.
    static func generation(for game: PortedGame) -> UInt64 { 0 }
    static func loadSquareArt(for game: PortedGame) async -> NSImage? { nil }
    static func loadIcon(for game: PortedGame) async -> NSImage? { NSImage(size: NSSize(width: 64, height: 64)) }
}

enum PromptButton { case a, b }
struct HintItem {
    let button: PromptButton
    let label: String
    var action: (() -> Void)? = nil
    init(_ button: PromptButton, _ label: String, action: (() -> Void)? = nil) {
        self.button = button
        self.label = label
        self.action = action
    }
}
enum SeleneBottomScrim { static let hintsBottom: CGFloat = 32 }
struct SeleneHintsBar: View {
    var left: [HintItem] = []
    var right: [HintItem] = []
    var bottom: CGFloat = 32
    var leftInset: CGFloat = 0
    var body: some View { Color.clear.frame(height: 1) }
}

// MARK: - SetupCheckView+Input host (real navigation, focus, activation and shake gating)

enum SetupFocus: Equatable {
    case card(Int), installAll, carryOn
}

struct SetupFirstRunStub {
    var page: FirstRunSetup.Page = .requirements
}

@MainActor final class SetupViewModelStub {
    var showSetupCheck = true
    var firstRunSetup = SetupFirstRunStub()
    var advancedToGames = 0
    var returnedToFound = 0
    func advanceSetupToGames() { advancedToGames += 1 }
    func returnToFound() { returnedToFound += 1 }
}

@MainActor final class SetupModelStub {
    var missingAutomatic: [SetupItemID] = [.engine]
    var installAllRunning = false
    var activated: [SetupItemID] = []
    var installAllCalls = 0
    func activate(_ id: SetupItemID) { activated.append(id) }
    func installAll() { installAllCalls += 1 }
}

@MainActor final class SetupInputHost {
    let viewModel = SetupViewModelStub()
    let setup = SetupModelStub()
    var isFirstRun = false
    var reduceMotion = false
    var focus: SetupFocus = .carryOn
    var focusPlaced = false
    var shakes = 0
    var items: [SetupItem]
    var rows: [Int] { SetupGrid.rowCounts(items.count, maxPerRow: 3) }

    init(items: [SetupItem]) {
        self.items = items
    }

    // ACTUAL_SETUP_INPUT
}

// MARK: - Offscreen SwiftUI helpers

@MainActor func measure<V: View>(_ view: V, width: CGFloat? = nil, height: CGFloat? = nil) -> CGSize {
    let host = NSHostingView(rootView: view)
    if let width, let height {
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
    } else if let width {
        host.frame = CGRect(x: 0, y: 0, width: width, height: 1000)
    }
    for _ in 0..<5 {
        _ = host.fittingSize
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    precondition(host.window == nil, "Probe must never display a window")
    return host.fittingSize
}

@main struct Check {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failures = 0
        func require(_ condition: @autoclosure () -> Bool, _ message: String) {
            if !condition() {
                failures += 1
                print("FAIL: " + message)
            }
        }

        // 1. DynamicTypeSize.seleneScaleFactor monotonicity and 200% upper bound.
        let orderedSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5,
        ]
        require(DynamicTypeSize.large.seleneScaleFactor == 1.0, "Default Dynamic Type (.large) must preserve 1.0x scale")
        require(DynamicTypeSize.accessibility5.seleneScaleFactor == SeleneCanvas.maxDynamicTypeScale,
                ".accessibility5 must reach 200% scale")
        for idx in 1..<orderedSizes.count {
            require(orderedSizes[idx].seleneScaleFactor > orderedSizes[idx - 1].seleneScaleFactor,
                    "Dynamic Type scale factors must increase monotonically")
        }

        // 2. Larger text wrapping & scaling in SeleneOptionRow, SeleneCycleRow, SelenePillButton, IconOnCaps.
        let designCanvas = SeleneCanvas(size: SeleneCanvas.design)
        let smallCanvas = SeleneCanvas(size: CGSize(width: 960, height: 540))
        let longTitle = "Keep Steam running in the background while checking library updates"
        let longAbout = "Arcane Portal monitors your local library folders and refreshes game metadata automatically."

        let rowDefault = measure(
            SeleneOptionRow(icon: .settings, title: longTitle, about: longAbout, focused: false) {
                SeleneValueChip(text: "Automatic")
            }
            .frame(width: 460)
            .environment(\.seleneCanvas, designCanvas)
            .environment(\.dynamicTypeSize, .large)
        )
        let rowLargeText = measure(
            SeleneOptionRow(icon: .settings, title: longTitle, about: longAbout, focused: false) {
                SeleneValueChip(text: "Automatic")
            }
            .frame(width: 460)
            .environment(\.seleneCanvas, designCanvas)
            .environment(\.dynamicTypeSize, .accessibility5)
        )
        require(rowLargeText.height > rowDefault.height * 1.35,
                "SeleneOptionRow must grow vertically and wrap title text at 200% Dynamic Type (\(rowDefault.height) -> \(rowLargeText.height))")

        let pillDefault = measure(
            SelenePillButton(title: "Continue", icon: .play, focused: false) {}
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.dynamicTypeSize, .large)
        )
        let pillLargeText = measure(
            SelenePillButton(title: "Continue", icon: .play, focused: true) {}
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.dynamicTypeSize, .accessibility5)
                .environment(\.seleneReduceMotion, true)
        )
        require(pillLargeText.width > pillDefault.width,
                "SelenePillButton must expand width for 200% Dynamic Type text (\(pillDefault.width) -> \(pillLargeText.width))")

        let iconCapsDefault = measure(
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                MaterialIconView(.settings, size: 20).iconOnCaps(of: 21, .semibold)
                Text("Settings").seleneFont(21, .semibold)
            }
            .environment(\.seleneCanvas, designCanvas)
            .environment(\.dynamicTypeSize, .large)
        )
        let iconCapsLarge = measure(
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                MaterialIconView(.settings, size: 20).iconOnCaps(of: 21, .semibold)
                Text("Settings").seleneFont(21, .semibold)
            }
            .environment(\.seleneCanvas, designCanvas)
            .environment(\.dynamicTypeSize, .accessibility5)
        )
        require(iconCapsLarge.height > iconCapsDefault.height * 1.4,
                "IconOnCaps row must grow with Dynamic Type (\(iconCapsDefault.height) -> \(iconCapsLarge.height))")

        // 3. Minimum 24x24pt hit targets on small windows (scale 0.5).
        let infoTipSize = measure(
            SeleneInfoTip("Helpful explanation")
                .environment(\.seleneCanvas, smallCanvas)
        )
        require(infoTipSize.width >= SeleneCanvas.minimumHitTarget && infoTipSize.height >= SeleneCanvas.minimumHitTarget,
                "SeleneInfoTip must maintain >= 24x24pt hit target on small windows (\(infoTipSize))")

        let switchSize = measure(
            SeleneSwitch(isOn: .constant(true), label: "Reduce motion")
                .environment(\.seleneCanvas, smallCanvas)
                .environment(\.seleneReduceMotion, true)
        )
        require(switchSize.width >= SeleneCanvas.minimumHitTarget && switchSize.height >= SeleneCanvas.minimumHitTarget,
                "SeleneSwitch must maintain >= 24x24pt hit target on small windows (\(switchSize))")

        let cycleDefault = measure(
            SeleneCycleRow("Theme", value: "Selene", cycle: { _ in })
                .frame(width: 500)
                .environment(\.seleneCanvas, smallCanvas)
                .environment(\.dynamicTypeSize, .large)
        )
        let cycleLarge = measure(
            SeleneCycleRow("Theme", value: "Selene", cycle: { _ in })
                .frame(width: 500)
                .environment(\.seleneCanvas, smallCanvas)
                .environment(\.dynamicTypeSize, .accessibility5)
        )
        require(cycleLarge.height > cycleDefault.height,
                "SeleneCycleRow must grow with larger text on small windows (\(cycleDefault.height) -> \(cycleLarge.height))")

        // 4. Keyboard focus on migrated rows, MenuOverlayView and SetupCheckView+Input.
        let longDescription = String(repeating: "Detailed description of this option across multiple sentences. ", count: 8)
        let previewDescription = String(longDescription.prefix(60)) + "…"
        for reducedMotion in [false, true] {
            let unfocusedRow = measure(
                SeleneOptionRow(icon: nil, title: "Option", about: longDescription, focused: false, aboutPreview: previewDescription) {
                    EmptyView()
                }
                .frame(width: 420)
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.seleneReduceMotion, reducedMotion)
            )
            let focusedRow = measure(
                SeleneOptionRow(icon: nil, title: "Option", about: longDescription, focused: true, aboutPreview: previewDescription) {
                    EmptyView()
                }
                .frame(width: 420)
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.seleneReduceMotion, reducedMotion)
            )
            require(focusedRow.height > unfocusedRow.height,
                    "Focused SeleneOptionRow must expand aboutPreview under reduceMotion=\(reducedMotion)")

            let focusedSettingsRow = measure(
                SeleneRow("Appearance", id: "appearance", subtitle: "Theme and motion") {
                    SeleneSwitch(isOn: .constant(false), label: "Appearance")
                }
                .frame(width: 500)
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.seleneFocusedRowID, "appearance")
                .environment(\.seleneReduceMotion, reducedMotion)
            )
            require(focusedSettingsRow.height > 0, "SeleneRow with seleneFocusedRowID must lay out cleanly")
        }

        // MenuOverlayView keyboard focus & reduced motion & larger text.
        let router = AppRouter()
        for reducedMotion in [false, true] {
            for dynamicType: DynamicTypeSize in [.large, .accessibility5] {
                for action in MenuAction.allCases {
                    router.menuSelection.selected = action
                    if action == .power {
                        router.menuSelection.openPower()
                    } else {
                        router.menuSelection.closePower()
                    }
                    let menuSize = measure(
                        MenuOverlayView(router: router, onSelect: { _ in }, onSelectPower: { _ in })
                            .environment(\.seleneCanvas, designCanvas)
                            .environment(\.seleneReduceMotion, reducedMotion)
                            .environment(\.dynamicTypeSize, dynamicType),
                        width: 1280,
                        height: 720
                    )
                    require(menuSize.width > 0 && menuSize.height > 0,
                            "MenuOverlayView must render cleanly for focus=\(action), reduceMotion=\(reducedMotion), type=\(dynamicType)")
                }
            }
        }

        // SetupCheckView+Input keyboard/gamepad focus navigation and reduced-motion shake gating.
        let certified = ToolchainRequirements.current.fallbackMetal
        let facts = SetupFacts(
            xcodeStatus: 0,
            metalVersion: certified,
            certifiedMetal: certified,
            allowUntested: false,
            engine: .missing,
            engineFolder: URL(fileURLWithPath: "/synthetic/nxnative"),
            pinnedCommit: "deadbeef",
            runtimeProblem: nil,
            keys: nil,
            keysError: "Missing prod.keys",
            libraryReadable: true
        )
        let setupItems = SetupCheck.requirements(SetupCheck.items(from: facts))
        let setupHost = SetupInputHost(items: setupItems)
        setupHost.placeInitialFocus()
        let firstUnreadyIndex = setupItems.firstIndex(where: { $0.isRequired && $0.state != .ready })!
        require(setupHost.focus == .card(firstUnreadyIndex),
                "SetupCheckView initial focus must land on first incomplete required card")

        SoundEffectService.shared.played.removeAll()
        setupHost.handle(.navigateLeft)
        require(setupHost.focus == .card(firstUnreadyIndex - 1) && SoundEffectService.shared.played.contains(.focus),
                "Left navigation must move SetupCheckView keyboard focus and play focus cue")

        // Ready card activation triggers shake() — increments shakes when reduceMotion == false.
        setupHost.focus = .card(0)
        setupHost.reduceMotion = false
        SoundEffectService.shared.played.removeAll()
        setupHost.handle(.confirm)
        require(setupHost.shakes == 1 && SoundEffectService.shared.played.contains(.error),
                "Invalid activation with reduceMotion=false must play error cue and increment shakes")

        // Same invalid activation with reduceMotion == true keeps audio cue and suppresses shake motion.
        setupHost.reduceMotion = true
        SoundEffectService.shared.played.removeAll()
        setupHost.handle(.confirm)
        require(setupHost.shakes == 1 && SoundEffectService.shared.played.contains(.error),
                "Invalid activation with reduceMotion=true must play error cue without incrementing shakes")

        // Navigate down to action buttons and across installAll <-> carryOn.
        setupHost.focus = .card(setupItems.count - 1)
        setupHost.handle(.navigateDown)
        require(setupHost.focus == .installAll || setupHost.focus == .carryOn,
                "Down navigation from bottom card row must move focus to action buttons")
        let buttonFocus = setupHost.focus
        setupHost.handle(buttonFocus == .installAll ? .navigateRight : .navigateLeft)
        require(setupHost.focus != buttonFocus, "Horizontal navigation must move between Install all and Continue")
        setupHost.handle(.navigateUp)
        if case .card = setupHost.focus {
            // Expected: returned to card grid.
        } else {
            require(false, "Up navigation from action buttons must return focus to card grid")
        }

        // 5. Reduced motion & larger text in ThemePreview (LiveBackdrop and MoonlightBackdrop gating) and SeleneReveal.
        let wallpaper = URL(fileURLWithPath: "/synthetic/wallpaper.png")
        let video = URL(fileURLWithPath: "/synthetic/live.mp4")

        LiveBackdropProbe.reset()
        let previewMotionOnDefault = measure(
            ThemePreview(palette: .fallback, wallpaperURL: wallpaper, games: [], width: 520, videoURL: video)
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.seleneReduceMotion, false)
                .environment(\.dynamicTypeSize, .large)
        )
        require(LiveBackdropProbe.mounts >= 1 && LiveBackdropProbe.lastPlaying == true,
                "ThemePreview must mount LiveBackdrop with playing=true when reduceMotion=false")

        LiveBackdropProbe.reset()
        let previewMotionOnLargeText = measure(
            ThemePreview(palette: .fallback, wallpaperURL: wallpaper, games: [], width: 520, videoURL: video)
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.seleneReduceMotion, false)
                .environment(\.dynamicTypeSize, .accessibility5)
        )
        require(previewMotionOnLargeText.height > previewMotionOnDefault.height,
                "ThemePreview header and Pause/Play control must scale with Dynamic Type (\(previewMotionOnDefault.height) -> \(previewMotionOnLargeText.height))")

        LiveBackdropProbe.reset()
        _ = measure(
            ThemePreview(palette: .fallback, wallpaperURL: wallpaper, games: [], width: 520, videoURL: video)
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.seleneReduceMotion, true)
                .environment(\.dynamicTypeSize, .large)
        )
        require(LiveBackdropProbe.mounts == 0,
                "ThemePreview must not mount LiveBackdrop when reduceMotion=true")

        MoonlightBackdropProbe.reset()
        _ = measure(
            ThemePreview(palette: .fallback, wallpaperURL: nil, games: [], width: 520, animated: true)
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.seleneReduceMotion, false)
        )
        require(MoonlightBackdropProbe.lastMoving == true && MoonlightBackdropProbe.lastAsImage == false,
                "ThemePreview MoonlightBackdrop must animate when animated=true and reduceMotion=false")

        MoonlightBackdropProbe.reset()
        _ = measure(
            ThemePreview(palette: .fallback, wallpaperURL: nil, games: [], width: 520, animated: true)
                .environment(\.seleneCanvas, designCanvas)
                .environment(\.seleneReduceMotion, true)
        )
        require(MoonlightBackdropProbe.lastMoving == false && MoonlightBackdropProbe.lastAsImage == true,
                "ThemePreview MoonlightBackdrop must render still image when reduceMotion=true")

        for reducedMotion in [false, true] {
            let revealSize = measure(
                Text("Revealed")
                    .seleneFont(18)
                    .seleneReveal(delay: 0.2)
                    .environment(\.seleneCanvas, designCanvas)
                    .environment(\.seleneReduceMotion, reducedMotion)
            )
            require(revealSize.width > 0 && revealSize.height > 0,
                    "SeleneReveal must lay out cleanly under reduceMotion=\(reducedMotion)")
        }

        if failures > 0 { exit(1) }
        print("Accessibility view checks passed: larger text (200%), 24pt hit targets, keyboard focus and reduced motion across migrated views. No windows displayed.")
    }
}
'''

host = host.replace('// ACTUAL_SETUP_INPUT', setup_methods)

with tempfile.TemporaryDirectory(prefix='accessibility-views-check-') as folder:
    scratch = Path(folder)
    swift = scratch / 'check.swift'
    swift.write_text(host)
    executable = scratch / 'check'
    subprocess.run([
        'xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN),
        str(swift),
        str(ROOT / 'Sources/NXLibrary/Models/GamepadType.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Theme/SeleneCanvasEnvironment.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Theme/SeleneFonts.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Theme/SeleneTheme.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Theme/AppLocaleEnvironment.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Components/SeleneExpandableText.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Components/SeleneOptionRow.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Components/SeleneSwitch.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Components/SelenePillButton.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Components/SeleneReveal.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Components/SeleneValueChip.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Components/SeleneSettingsRow.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Theme/ThemePreview.swift'),
        str(ROOT / 'Sources/NXLibrary/Views/Shell/MenuOverlayView.swift'),
        str(BIN / 'NXLibraryCore.o'),
        str(BIN / 'ArcanePorting.o'),
        '-o', str(executable),
    ], cwd=ROOT, check=True)
    subprocess.run([str(executable)], check=True,
                   env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)))
