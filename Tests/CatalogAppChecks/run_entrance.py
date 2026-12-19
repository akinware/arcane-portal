#!/usr/bin/env python3
"""Exercise entrance input and drawable readiness with no windows, GPU or player data.

Compile the actual receiver, input prelude and render/reveal methods. Only their
surrounding view state and Metal submission/presentation boundary are substituted.
"""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
from products import BIN


def type_source(path):
    """A type's source split over `Name.swift` and its `Name+Part.swift` extensions (conventions.md)."""
    main = ROOT / path
    return ''.join(p.read_text() for p in [main] + sorted(main.parent.glob(main.stem + '+*.swift')))


def find(source, signature):
    """A member's start; a member made internal by a split is found without its old `private `."""
    if signature in source:
        return source.index(signature)
    return source.index(signature.replace('private ', '', 1))


def declaration(path, signature):
    source = type_source(path)
    start = find(source, signature)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


host = r'''
import AppKit
import Foundation
import NXLibraryCore
import ArcanePorting

@MainActor enum LaunchReveal {
    static var frames = 0
    static func moonlightShown() { frames += 1 }
}
final class CAMetalDrawable {
    private var handlers: [(CAMetalDrawable) -> Void] = []
    func addPresentedHandler(_ handler: @escaping (CAMetalDrawable) -> Void) { handlers.append(handler) }
    func present() { let callbacks = handlers; handlers = []; callbacks.forEach { $0(self) } }
}
final class CAMetalLayer {
    var drawableSize = CGSize(width: 1920, height: 1080)
}
final class MoonlightEngine {
    static let breathPeriod = 1.0
    static func uniforms(width: Int, height: Int, time: Float, breath: Float, colors: Int) -> Int { 0 }
    var submissions = 0
    func render(into drawable: CAMetalDrawable, uniforms: Int) { submissions += 1 }
}
final class MoonlightHost {
    struct State {
        var moving = false
        var lastTick: Double?
        var clock = 0.0
        var from: Int?
        var stillPending = false
    }
    var state = State()
    let lock = NSLock()
    let metalLayer = CAMetalLayer()
    let engine = MoonlightEngine()
    static var firstFrameAnnounced = false
    static let firstFrameLock = NSLock()
    static func blended(_ state: State, at now: Double) -> Int { 0 }
    func blending(at now: Double) -> Bool { false }
    func updateLink() {}
    func traceFirstPresentation(_ drawable: CAMetalDrawable) {}
    func draw(_ drawable: CAMetalDrawable) { renderFrame(at: 1, drawable: drawable) }
    // ACTUAL_RENDER
    // ACTUAL_READY
}
final class InputState {
    var alertMessage: String?
    var settingsNotice: Int?
    var isWelcomeOpen = false
    var showSetupCheck = false
    var isWindowSettling = true
    var spotlight = SpotlightState()
}
struct CanvasStub {
    func u(_ value: CGFloat) -> CGFloat { value }
}
final class AchievementsScreenStub {
    func wheel(by delta: CGFloat, animated: Bool) {}
}
final class ModPanelStub {
    var isPanelOpen = false
    func scrollDetail(by delta: CGFloat, precise: Bool) {}
}
final class StoreHostStub {
    let panel = ModPanelStub()
    var isPanelOpen: Bool { panel.isPanelOpen }
}
enum ModsBandHost {
    static func panelAction(keyCode: UInt16) -> GamepadAction? { nil }
}
// ACTUAL_KEY_DOWN_MAPPER
final class InputHost {
    let viewModel = InputState()
    let canvas = CanvasStub()
    let modsHost = ModPanelStub()
    let storeHost = StoreHostStub()
    var achievementsScreen: AchievementsScreenStub? = nil
    var viewer: Int? = nil
    var cardMenu: Int? = nil
    var selectedItem: SpotlightItem? = nil
    var reduceMotion = false
    var entrance = SpotlightEntrance.Phase.covered
    var handled: [GamepadAction] = []
    var scrolled = 0
    // ACTUAL_OVERLAID
    // ACTUAL_COVERED
    func landEntrance() { entrance.land() }
    func scrollStore(with event: NSEvent) -> NSEvent? { scrolled += 1; return nil }
    func scrollPage(with event: NSEvent) -> NSEvent? { scrolled += 1; return nil }
    func handle(_ action: GamepadAction) {
        // ACTUAL_INPUT_PRELUDE
        handled.append(action)
    }
    // ACTUAL_MONITOR_EVENT
    func receive(_ note: Notification) {
        // ACTUAL_RECEIVER
    }
}

func makeKeyEvent(keyCode: UInt16, characters: String = "", modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                     windowNumber: 0, context: nil, characters: characters,
                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
}

func makeLeftClick() -> NSEvent {
    NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 120, y: 120), modifierFlags: [],
                       timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                       clickCount: 1, pressure: 1)!
}

func makeScrollEvent(deltaY: Int32) -> NSEvent {
    let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                     wheel1: deltaY, wheel2: 0, wheel3: 0)!
    return NSEvent(cgEvent: cg)!
}

@main struct Check {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failures = 0
        func require(_ ok: @autoclosure () -> Bool, _ message: String) {
            if !ok() { failures += 1; print("FAIL: " + message) }
        }

        // Covered: neither controller nor keyboard/scroll skips or activates; shortcuts pass through.
        let covered = InputHost()
        covered.entrance = .covered
        covered.receive(Notification(name: .init("fixture"), object: GamepadAction.confirm))
        covered.receive(Notification(name: .init("fixture"), object: GamepadAction.navigateRight))
        let coveredReturn = covered.handleSpotlightMonitorEvent(makeKeyEvent(keyCode: 36, characters: "\r"))
        let coveredRight = covered.handleSpotlightMonitorEvent(makeKeyEvent(keyCode: 124))
        let coveredScroll = covered.handleSpotlightMonitorEvent(makeScrollEvent(deltaY: -1))
        let coveredShortcut = covered.handleSpotlightMonitorEvent(makeKeyEvent(keyCode: 43, characters: ",", modifiers: .command))
        let coveredClick = covered.handleSpotlightMonitorEvent(makeLeftClick())
        require(covered.handled.isEmpty && covered.scrolled == 0 && covered.entrance == .covered,
                "Input while covered must neither act nor skip the entrance")
        require(coveredReturn == nil && coveredRight == nil && coveredScroll == nil,
                "Non-shortcut key and scroll events must be consumed while covered")
        require(coveredShortcut != nil && coveredClick != nil && !covered.entrance.takesInput,
                "Shortcuts and clicks pass through while covered (views stay non-hit-testable until landed)")

        // Both waiting and actively playing: first click, Return, Space, or controller confirm lands the entrance
        // and MUST NOT activate an obscured or moving tile; the next input once landed acts normally.
        for phase: SpotlightEntrance.Phase in [.waiting, .playing] {
            let confirmPad = InputHost()
            confirmPad.entrance = phase
            confirmPad.receive(Notification(name: .init("fixture"), object: GamepadAction.confirm))
            require(confirmPad.handled.isEmpty && confirmPad.entrance == .landed,
                    "Controller confirm during \(phase) must land without activating an obscured or moving tile")
            confirmPad.receive(Notification(name: .init("fixture"), object: GamepadAction.confirm))
            require(confirmPad.handled == [.confirm],
                    "Second controller confirm after landing from \(phase) must activate normally")

            let returnKey = InputHost()
            returnKey.entrance = phase
            let firstReturn = returnKey.handleSpotlightMonitorEvent(makeKeyEvent(keyCode: 36, characters: "\r"))
            require(firstReturn == nil && returnKey.handled.isEmpty && returnKey.entrance == .landed,
                    "First Return during \(phase) must land and be consumed without activating a tile")
            let secondReturn = returnKey.handleSpotlightMonitorEvent(makeKeyEvent(keyCode: 36, characters: "\r"))
            require(secondReturn == nil && returnKey.handled == [.confirm],
                    "Second Return after landing from \(phase) must dispatch confirm")

            let spaceKey = InputHost()
            spaceKey.entrance = phase
            let firstSpace = spaceKey.handleSpotlightMonitorEvent(makeKeyEvent(keyCode: 49, characters: " "))
            require(firstSpace == nil && spaceKey.handled.isEmpty && spaceKey.entrance == .landed,
                    "First Space during \(phase) must land and be consumed without activating a tile")

            let click = InputHost()
            click.entrance = phase
            let firstClick = click.handleSpotlightMonitorEvent(makeLeftClick())
            require(firstClick == nil && click.handled.isEmpty && click.entrance == .landed,
                    "First left click during \(phase) must land and be consumed before reaching any tile")
            let secondClick = click.handleSpotlightMonitorEvent(makeLeftClick())
            require(secondClick != nil && click.entrance.takesInput,
                    "Second left click after landing from \(phase) must pass through to landed tiles")

            let movePad = InputHost()
            movePad.entrance = phase
            movePad.receive(Notification(name: .init("fixture"), object: GamepadAction.navigateRight))
            require(movePad.handled == [.navigateRight] && movePad.entrance == .landed,
                    "Controller navigation during \(phase) must land and act immediately")

            let moveKey = InputHost()
            moveKey.entrance = phase
            let rightResult = moveKey.handleSpotlightMonitorEvent(makeKeyEvent(keyCode: 124))
            require(rightResult == nil && moveKey.handled == [.navigateRight] && moveKey.entrance == .landed,
                    "Arrow navigation during \(phase) must land and act immediately")

            let shortcut = InputHost()
            shortcut.entrance = phase
            let cmdComma = shortcut.handleSpotlightMonitorEvent(makeKeyEvent(keyCode: 43, characters: ",", modifiers: .command))
            require(cmdComma != nil && shortcut.handled.isEmpty && shortcut.entrance == phase,
                    "Command shortcut during \(phase) must pass through without skipping")

            let scroll = InputHost()
            scroll.entrance = phase
            let zeroScroll = scroll.handleSpotlightMonitorEvent(makeScrollEvent(deltaY: 0))
            require(zeroScroll == nil && scroll.scrolled == 0 && scroll.entrance == phase,
                    "Zero-delta scroll during \(phase) must not skip the entrance")
            let activeScroll = scroll.handleSpotlightMonitorEvent(makeScrollEvent(deltaY: -1))
            require(activeScroll == nil && scroll.scrolled == 1 && scroll.entrance == .landed,
                    "Non-zero scroll during \(phase) must land and scroll immediately")
        }

        let landed = InputHost()
        landed.entrance = .landed
        landed.receive(Notification(name: .init("fixture"), object: GamepadAction.confirm))
        require(landed.handled == [.confirm], "Once landed, a press acts as usual")
        for setup in [false, true] {
            let input = InputHost()
            input.viewModel.showSetupCheck = setup
            input.viewModel.isWelcomeOpen = !setup
            input.receive(Notification(name: .init("fixture"), object: GamepadAction.confirm))
            require(input.handled.isEmpty && input.entrance == .covered,
                    "A real welcome/Setup cover must still block Spotlight input")
        }
        do {
            MoonlightHost.firstFrameAnnounced = false
            LaunchReveal.frames = 0
            let renderer = MoonlightHost()
            let drawable = CAMetalDrawable()
            renderer.draw(drawable)
            for _ in 0..<20 { await Task.yield() }
            require(renderer.engine.submissions == 1 && LaunchReveal.frames == 0,
                    "Submitting a frame must not announce presentation")
            drawable.present()
            for _ in 0..<100 where LaunchReveal.frames == 0 { await Task.yield() }
            require(LaunchReveal.frames == 1, "The first presented drawable must release the reveal gate")
            let another = CAMetalDrawable()
            renderer.draw(another)
            another.present()
            for _ in 0..<20 { await Task.yield() }
            require(LaunchReveal.frames == 1, "Later frames must not release the reveal gate twice")
        }
        if failures > 0 { exit(1) }
        print("Entrance checks passed: skippable waiting/playing without activating obscured or moving tiles, covered stays blocked, presentation readiness of the link's drawable.")
    }
}
'''
entrance = 'Sources/NXLibrary/Views/Spotlight/SpotlightView+Entrance.swift'
renderer = 'Sources/NXLibrary/Views/Theme/MoonlightRenderer.swift'
input_source = 'Sources/NXLibrary/Views/Spotlight/SpotlightView+Input.swift'
monitor_source = 'Sources/NXLibrary/Views/Components/LocalKeyDownMonitor.swift'
for marker, path, signature in (
    ('// ACTUAL_OVERLAID', entrance, '    var isOverlaid:'),
    ('// ACTUAL_COVERED', entrance, '    var isCovered:'),
    ('// ACTUAL_RENDER', renderer, '    private func renderFrame('),
    ('// ACTUAL_READY', renderer, '    private static func announceFirstFrame('),
    ('// ACTUAL_KEY_DOWN_MAPPER', monitor_source, 'enum KeyDownActionMapper'),
    ('// ACTUAL_MONITOR_EVENT', input_source, '    func handleSpotlightMonitorEvent('),
):
    host = host.replace(marker, declaration(path, signature))
receiver = declaration('Sources/NXLibrary/Views/Spotlight/SpotlightView.swift',
                       '        .onReceive(NotificationCenter.default.publisher(for: .nxSpotlightGamepadAction))')
host = host.replace('// ACTUAL_RECEIVER', receiver.split('{ note in', 1)[1].rsplit('}', 1)[0])
handler = declaration(input_source, '    func handle(_ action: GamepadAction)')
prelude = handler[handler.index('{') + 1:handler.index('        if viewer != nil')]
host = host.replace('// ACTUAL_INPUT_PRELUDE', prelude)
with tempfile.TemporaryDirectory(prefix='entrance-check-') as folder:
    scratch = Path(folder)
    swift = scratch / 'check.swift'
    swift.write_text(host)
    executable = scratch / 'check'
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN), str(swift),
                    str(ROOT / 'Sources/NXLibrary/Models/GamepadType.swift'),
                    str(BIN / 'NXLibraryCore.o'), str(BIN / 'ArcanePorting.o'), '-o', str(executable)], cwd=ROOT, check=True)
    subprocess.run([str(executable)], env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)), check=True)
