// ABOUTME: Verifies opening a tab for a caller outside montty: it lands in the window in front,
// ABOUTME: comes forward only when asked, and opens a window when there is none.

import Foundation
import Testing
@testable import montty_unit

@Suite struct WindowUseCasesOpenTabInFrontTests {
    private struct Windows {
        let behind: WindowModel
        let front: WindowModel
    }

    /// Two windows of two tabs each, their first tab active. The second window
    /// is in front, so a tab landing in the first one in the list shows.
    private func makeUseCases() -> (WindowUseCases, Windows) {
        let useCases = WindowUseCases(registry: WindowRegistry())
        let windows = [WindowModel(), WindowModel()].map { useCases.registry.add($0) }
        for window in windows {
            window.tabStore.append(tab: Tab(position: 0, surfaceID: UUID()))
            window.tabStore.append(tab: Tab(position: 1, surfaceID: UUID()))
        }
        useCases.registry.keyWindowID = windows[1].id
        return (useCases, Windows(behind: windows[0], front: windows[1]))
    }

    @Test func theTabOpensAfterTheFrontWindowsOtherTabs() {
        let (useCases, windows) = makeUseCases()

        let outcome = useCases.openTabInFrontWindow(NewTab(name: "review"))

        #expect(windows.behind.tabStore.tabs.count == 2)
        #expect(windows.front.tabStore.tabs.map(\.position) == [0, 1, 2])
        #expect(windows.front.tabStore.tabs.last?.name == "review")
        #expect(outcome.createSurfaces.map(\.windowID) == [windows.front.id])
        #expect(outcome.createSurfaces.map(\.tabID) == [windows.front.tabStore.tabs.last?.id])
        #expect(outcome.createWindows.isEmpty)
    }

    /// A program that opens a tab unasked must not take the user away from the
    /// app they are in.
    @Test func withoutFocusNothingComesForward() {
        let (useCases, windows) = makeUseCases()
        let before = windows.front.tabStore.activeTabID

        let outcome = useCases.openTabInFrontWindow(NewTab())

        #expect(windows.front.tabStore.activeTabID == before)
        #expect(outcome.raiseWindow == nil)
        #expect(outcome.activateApp == false)
    }

    @Test func focusSelectsTheTabRaisesItsWindowAndActivatesTheApp() {
        let (useCases, windows) = makeUseCases()

        let outcome = useCases.openTabInFrontWindow(NewTab(focus: true))

        #expect(windows.front.tabStore.activeTabID == windows.front.tabStore.tabs.last?.id)
        #expect(outcome.raiseWindow == windows.front.id)
        #expect(outcome.activateApp == true)
    }

    /// A pane that asks for focus already has the app in front of it, or was
    /// left running behind another app, which it must not displace.
    @Test func focusAskedForByAPaneLeavesTheAppWhereItIs() {
        let (useCases, windows) = makeUseCases()
        let caller = windows.front.tabStore.tabs[0]
        caller.surfaceToMonttyID[caller.allSurfaceIDs[0]] = "CALLER"

        let outcome = useCases.openTab(NewTab(focus: true), fromMonttyID: "CALLER")

        #expect(outcome.createSurfaces.count == 1)
        #expect(outcome.raiseWindow == nil)
        #expect(outcome.activateApp == false)
    }

    @Test func theTabStartsInTheRequestedDirectoryAndRunsTheCommand() {
        let (useCases, _) = makeUseCases()

        let plan = useCases.openTabInFrontWindow(
            NewTab(directory: "/opt/other", command: ["htop", "-d", "5"])
        ).createSurfaces[0]

        #expect(plan.workingDirectory == "/opt/other")
        #expect(plan.runsLaunch == true)
        #expect(useCases.takeLaunch(monttyID: plan.monttyID) == ["htop", "-d", "5"])
    }

    @Test func withNoWindowOpenTheTabGetsOneAndKeepsItsCommand() {
        let useCases = WindowUseCases(registry: WindowRegistry())

        let outcome = useCases.openTabInFrontWindow(
            NewTab(directory: "/opt/other", name: "review", command: ["htop"])
        )

        let window = useCases.registry.windows.first
        let plan = outcome.createSurfaces.first
        #expect(useCases.registry.windows.count == 1)
        #expect(useCases.registry.keyWindowID == window?.id)
        #expect(outcome.createWindows.map(\.windowID) == [window?.id])
        #expect(window?.tabStore.tabs.map(\.name) == ["review"])
        #expect(window?.tabStore.activeTabID == window?.tabStore.tabs.first?.id)
        #expect(plan?.windowID == window?.id)
        #expect(plan?.workingDirectory == "/opt/other")
        #expect(plan.flatMap { useCases.takeLaunch(monttyID: $0.monttyID) } == ["htop"])
        #expect(outcome.activateApp == false)
    }
}
