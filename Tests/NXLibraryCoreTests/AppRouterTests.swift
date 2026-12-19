import XCTest
@testable import NXLibraryCore

final class AppRouterTests: XCTestCase {
    func testFullScreenBackdropCoverFollowsTheVisibleLayerPriority() {
        XCTAssertEqual(ShellBackdropCover.resolve(setup: true, welcome: true, themePicker: true), .setup)
        XCTAssertEqual(ShellBackdropCover.resolve(setup: false, welcome: true, themePicker: true), .welcome)
        XCTAssertEqual(ShellBackdropCover.resolve(setup: false, welcome: false, themePicker: true), .themePicker)
        XCTAssertEqual(ShellBackdropCover.resolve(setup: false, welcome: false, themePicker: false), .none)
        for priority in [0.0, 0.5, 0.8, 1, 2, 2.4] {
            XCTAssertTrue(ShellBackdropCover.setup.covers(priority))
        }
        XCTAssertFalse(ShellBackdropCover.setup.covers(2.5))
        XCTAssertFalse(ShellBackdropCover.setup.covers(3))
        XCTAssertFalse(ShellBackdropCover.setup.covers(4))
        XCTAssertTrue(ShellBackdropCover.welcome.covers(2))
        XCTAssertFalse(ShellBackdropCover.welcome.covers(2.5))
        XCTAssertTrue(ShellBackdropCover.themePicker.covers(0.8))
        XCTAssertFalse(ShellBackdropCover.themePicker.covers(1))
        XCTAssertFalse(ShellBackdropCover.themePicker.covers(2))
        XCTAssertFalse(ShellBackdropCover.none.covers(0))
    }

    func testInitialRoute() {
        let router = AppRouter()
        XCTAssertEqual(router.route, .library)
        XCTAssertFalse(router.isMenuPresented)
    }

    func testNavigationAndBack() {
        let router = AppRouter()
        let id = UUID()
        router.showDetail(id)
        XCTAssertEqual(router.route, .detail(id))
        router.openSettings(.look)
        XCTAssertEqual(router.route, .settings(.look))
        router.back()
        XCTAssertEqual(router.route, .detail(id))
        router.back()
        XCTAssertEqual(router.route, .library)
        router.back()
        XCTAssertEqual(router.route, .library)
    }

    func testRequestSpotlightSelectIsPending() {
        let router = AppRouter()
        let id = UUID()
        router.requestSpotlightSelect(id)
        XCTAssertEqual(router.pendingSpotlightSelect, id)
    }

    func testOpenSpotlightDetailsFromCollectionPreservesBackNavigation() {
        let router = AppRouter()
        let id = UUID()
        router.setInitialRoute(.collection)
        router.openSpotlightDetails(id)
        XCTAssertEqual(router.route, .library)
        XCTAssertEqual(router.pendingSpotlightDetails, id)
        XCTAssertTrue(router.spotlightDetailsReturnsToPreviousRoute)

        router.back()
        XCTAssertEqual(router.route, .collection)
        XCTAssertTrue(router.isReturningFromBack)
        XCTAssertFalse(router.spotlightDetailsReturnsToPreviousRoute)
    }

    func testOpenSpotlightDetailsFromSpotlightDoesNotEnableBackReturn() {
        let router = AppRouter()
        let id = UUID()
        router.openSpotlightDetails(id)
        XCTAssertEqual(router.route, .library)
        XCTAssertEqual(router.pendingSpotlightDetails, id)
        XCTAssertFalse(router.spotlightDetailsReturnsToPreviousRoute)
    }

    func testShowLibraryClearsSpotlightDetailsReturnFlag() {
        let router = AppRouter()
        let id = UUID()
        router.setInitialRoute(.collection)
        router.openSpotlightDetails(id)
        XCTAssertTrue(router.spotlightDetailsReturnsToPreviousRoute)
        router.showLibrary()
        XCTAssertFalse(router.spotlightDetailsReturnsToPreviousRoute)
    }

    func testShowLibraryClearsHistory() {
        let router = AppRouter()
        router.openAddGame()
        router.showLibrary()
        XCTAssertEqual(router.route, .library)
        router.back()
        XCTAssertEqual(router.route, .library)
    }

    func testCollectionAndBackToSpotlight() {
        let router = AppRouter()
        router.openCollection()
        XCTAssertEqual(router.route, .collection)
        router.back()
        XCTAssertEqual(router.route, .library)
    }

    func testMenuOpenClose() {
        let router = AppRouter()
        router.isMenuPresented = true
        router.closeMenu()
        XCTAssertFalse(router.isMenuPresented)
    }

    func testClosingTheMenuClosesTheThemePicker() {
        let router = AppRouter()
        router.isMenuPresented = true
        router.isThemePickerOpen = true
        router.closeMenu()
        XCTAssertFalse(router.isThemePickerOpen)
    }

    func testMoveMenuMovesPillsWhileOpen() {
        let router = AppRouter()
        router.menuSelection.selected = .power
        router.openPowerMenu()
        router.movePowerMenu(by: 1)
        XCTAssertEqual(router.menuSelection.power, .hide)
        XCTAssertEqual(router.menuSelection.selected, .power)
        // Left and Right do nothing while the pills are open.
        router.moveMenu(by: -1)
        XCTAssertEqual(router.menuSelection.selected, .power)
        XCTAssertEqual(router.menuSelection.power, .hide)
        router.closePowerMenu()
        // Up and Down do nothing while the pills are closed.
        router.movePowerMenu(by: 1)
        XCTAssertEqual(router.menuSelection.power, .hide)
        router.moveMenu(by: -1)
        XCTAssertEqual(router.menuSelection.selected, .manageSources)
    }

    func testCloseMenuClosesPowerPills() {
        let router = AppRouter()
        router.isMenuPresented = true
        router.openPowerMenu()
        router.closeMenu()
        XCTAssertFalse(router.isMenuPresented)
        XCTAssertFalse(router.menuSelection.isPowerOpen)
    }
}

final class MenuSelectionModelTests: XCTestCase {
    func testMenuOrder() {
        XCTAssertEqual(MenuAction.allCases,
                       [.windowsGames, .addGame, .refreshLibrary, .settings, .theme, .console, .setupCheck, .manageSources, .power])
        XCTAssertEqual(MenuAction.allCases.map(\.title),
                       ["Windows Games", "Add Game", "Library refresh", "Settings", "Theme", "Console", "Setup check", "Manage sources", "Power"])
        XCTAssertEqual(PowerAction.allCases, [.quit, .hide, .relaunch])
        XCTAssertEqual(PowerAction.allCases.map(\.title), ["Quit", "Hide", "Restart app"])
    }

    func testMoveClampsAtBothEnds() {
        var model = MenuSelectionModel(selected: .windowsGames)
        model.move(by: -1)
        XCTAssertEqual(model.selected, .windowsGames)
        model.move(by: 10)
        XCTAssertEqual(model.selected, .power)
        model.move(by: 1)
        XCTAssertEqual(model.selected, .power)
    }

    func testPowerSubmenuOpensAndCloses() {
        var model = MenuSelectionModel(selected: .power)
        XCTAssertFalse(model.isPowerOpen)
        model.openPower()
        XCTAssertTrue(model.isPowerOpen)
        XCTAssertEqual(model.power, .quit)
        model.movePower(by: 1)
        XCTAssertEqual(model.power, .hide)
        model.movePower(by: 5)
        XCTAssertEqual(model.power, .relaunch)
        model.movePower(by: -9)
        XCTAssertEqual(model.power, .quit)
        model.closePower()
        XCTAssertFalse(model.isPowerOpen)
        XCTAssertEqual(model.selected, .power)
    }
}

final class AppRouterSpotlightMoveTests: XCTestCase {
    func testRequestSpotlightMoveSetsPendingKey() {
        let router = AppRouter()
        XCTAssertNil(router.pendingSpotlightMove)
        router.requestSpotlightMove("card:activity")
        XCTAssertEqual(router.pendingSpotlightMove, "card:activity")
    }

    func testInitialRouteHonorsStartOn() {
        XCTAssertEqual(AppRouter.initialRoute(for: .spotlight, last: .collection), .library)
        XCTAssertEqual(AppRouter.initialRoute(for: .collection, last: .spotlight), .collection)
        XCTAssertEqual(AppRouter.initialRoute(for: .last, last: .collection), .collection)
        XCTAssertEqual(AppRouter.initialRoute(for: .last, last: .spotlight), .library)
        // `last` is never a place; a stray one falls back to Spotlight.
        XCTAssertEqual(AppRouter.initialRoute(for: .last, last: .last), .library)
    }

    func testSetInitialRouteLeavesNoHistory() {
        let router = AppRouter()
        router.setInitialRoute(.collection)
        XCTAssertEqual(router.route, .collection)
        router.back()
        XCTAssertEqual(router.route, .collection)
    }

    func testUnderlyingRouteSkipsAddGameAndConsole() {
        let router = AppRouter()
        router.openCollection()
        router.openAddGame()
        router.openConsole()
        XCTAssertEqual(router.route, .console)
        // The console opened from Add game blurs the home, not Add game.
        XCTAssertEqual(router.underlyingRoute, .collection)
        router.back()
        XCTAssertEqual(router.route, .addGame)
        XCTAssertEqual(router.underlyingRoute, .collection)
    }

    func testOverlayRoutes() {
        XCTAssertTrue(AppRoute.addGame.isOverlay)
        XCTAssertTrue(AppRoute.console.isOverlay)
        XCTAssertFalse(AppRoute.library.isOverlay)
        XCTAssertFalse(AppRoute.collection.isOverlay)
    }
}
