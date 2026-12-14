// ABOUTME: Every window lifecycle and session decision, as functions that return
// ABOUTME: a WindowOutcome instead of touching AppKit, so they can be tested.

import Foundation

/// Owns the window registry and decides what should happen to it. It mutates
/// its own state and returns the AppKit work for the shell to run, but
/// performs no I/O and touches no AppKit.
final class WindowUseCases {
    let registry: WindowRegistry

    /// Latched once a quit is underway. `applicationShouldTerminate` saves the
    /// complete pre-close state, and AppKit then closes each window in turn --
    /// saving again on those would persist a mid-quit partial state over it.
    private(set) var isTerminating = false

    /// Latched once the shell reports the restored session fully assembled.
    /// Nothing may be saved before that: the shell finishes a restore in
    /// several steps, and a save taken partway through would write a session
    /// missing whatever the remaining steps put in place.
    private(set) var isRestored = false

    /// The command each surface opened by `openTab` is to run, keyed by its
    /// montty surface id, until that surface's `montty launch` takes it.
    private var pendingLaunches: [String: [String]] = [:]

    /// Where the last window to close stood, held for the save that follows it.
    /// Only ever set with nothing left open, which is the only session it is
    /// ever written into.
    private var lastClosedWindow: ClosedWindow?

    init(registry: WindowRegistry = WindowRegistry()) {
        self.registry = registry
    }

    /// AppKit is telling us a window closed. Closing a window is deliberate, so
    /// whatever remains afterward is what belongs on the next launch -- not what
    /// just closed. Nothing remaining is the one case that needs more than that:
    /// the tabs are gone by the user's choice, but where the window stood is
    /// not something they chose to throw away, so it outlives the close.
    ///
    /// `frame` is the window's on-screen frame, which only the shell can read.
    func windowDidClose(id: UUID, frame: WindowFrame) -> WindowOutcome {
        guard let window = registry.window(id: id) else { return WindowOutcome() }

        var outcome = WindowOutcome()
        outcome.destroySurfaces = window.tabStore.tabs.flatMap(\.allSurfaceIDs)
        registry.remove(id: id)

        guard !isTerminating else { return outcome }
        if registry.windows.isEmpty {
            lastClosedWindow = ClosedWindow(
                frame: frame,
                sidebarWidth: window.sidebarWidth,
                directory: window.directory
            )
        }
        outcome.save = true
        outcome.quit = registry.windows.isEmpty
        return outcome
    }

    /// A quit is starting. Must be called from
    /// `AppDelegate.applicationShouldTerminate(_:)`, before AppKit begins closing
    /// windows one at a time -- never from `applicationWillTerminate(_:)`, which
    /// runs after windows are already closing and would latch `isTerminating`
    /// too late to protect the pre-close save.
    func applicationShouldTerminate() -> WindowOutcome {
        isTerminating = true
        var outcome = WindowOutcome()
        outcome.save = !registry.windows.isEmpty
        return outcome
    }

    /// Open a window with one tab, inheriting the working directory of the
    /// surface it was opened from. The model joins the registry now; the
    /// outcome describes only the AppKit work.
    func newWindow(from surfaceID: UUID?) -> WindowOutcome {
        openWindow(
            model: WindowModel(),
            frame: nil,
            cascadeFrom: registry.keyWindow?.id,
            directory: surfaceID.flatMap(directory(ofSurface:))
        )
    }

    /// The window a launch with nothing to restore opens: where the last window
    /// to close stood, in the directory it was showing. A launch that has never
    /// had one opens wherever the shell puts it.
    private func newWindow(standingInFor closed: ClosedWindow?) -> WindowOutcome {
        guard let closed else { return newWindow(from: nil) }
        return openWindow(
            model: WindowModel(sidebarWidth: closed.sidebarWidth, frame: closed.frame),
            frame: closed.frame.isEmpty ? nil : closed.frame,
            cascadeFrom: nil,
            directory: closed.directory
        )
    }

    /// Registers a window holding one tab and names the AppKit work to build
    /// it. The one place a window is born outside a restore.
    private func openWindow(
        model: WindowModel,
        frame: WindowFrame?,
        cascadeFrom: UUID?,
        directory: String?
    ) -> WindowOutcome {
        let tab = Tab(position: 0)

        // `Tab.init` seeds one leaf with a placeholder surface id. Take that
        // leaf's id: `surfacesCreated` remaps it to the id Ghostty mints.
        guard let leaf = SplitTree.allLeaves(node: tab.splitRoot).first else {
            return WindowOutcome()
        }

        let window = registry.add(model)
        window.tabStore.append(tab: tab)
        window.tabStore.activeTabID = tab.id
        registry.keyWindowID = window.id

        var outcome = WindowOutcome()
        outcome.createWindows = [
            WindowPlan(windowID: window.id, frame: frame, cascadeFrom: cascadeFrom)
        ]
        outcome.createSurfaces = [
            SurfacePlan(
                leafID: leaf.id,
                windowID: window.id,
                tabID: tab.id,
                monttyID: UUID().uuidString,
                workingDirectory: directory,
                resumeCommand: nil
            )
        ]
        outcome.raiseWindow = window.id
        return outcome
    }

    /// Move a tab to `index` in `window`, which may be the window it is already
    /// in (a reorder) or another one. `index` is the tab's position once it
    /// lands, so a drop on a row takes that row's place.
    ///
    /// The tab moves whole, surfaces and all: nothing is destroyed or created,
    /// so the shells in its panes keep running. A window left with no tabs is
    /// closed through the usual path, and the tab lands focused in the window
    /// it moved to.
    func moveTab(id tabID: UUID, toWindow windowID: UUID, at index: Int) -> WindowOutcome {
        guard let source = registry.locate(tabID: tabID),
              let destination = registry.window(id: windowID) else { return WindowOutcome() }

        var outcome = WindowOutcome()
        if source.id == destination.id {
            let store = source.tabStore
            guard let from = store.tabs.firstIndex(where: { $0.id == tabID }) else {
                return outcome
            }
            let landing = min(max(index, 0), store.tabs.count - 1)
            guard from != landing else { return outcome }
            store.move(fromIndex: from, toIndex: landing)
            outcome.save = true
            return outcome
        }

        guard let tab = source.tabStore.detach(id: tabID) else { return outcome }
        destination.tabStore.insert(tab: tab, at: index)
        destination.tabStore.activeTabID = tab.id
        registry.keyWindowID = destination.id

        if source.tabStore.tabs.isEmpty {
            outcome.closeWindows = [source.id]
        }
        outcome.raiseWindow = destination.id
        outcome.save = true
        return outcome
    }

    /// Open a tab in the window of the pane `monttyID` names, on that pane's
    /// behalf: at the end of the window's tabs, in the background unless
    /// `spec.focus`, starting in `spec.directory` or else wherever that pane is.
    /// The tab joins the model now; the outcome names the surface to create.
    ///
    /// A pane the registry does not know changes nothing, so a request from a
    /// pane that has since closed opens no tab in whichever window is in front.
    func openTab(_ spec: NewTab, fromMonttyID monttyID: String) -> WindowOutcome {
        guard let origin = registry.locate(monttyID: monttyID) else { return WindowOutcome() }
        return openTab(
            spec, in: origin.window, directory: origin.tab.surfaceDirectories[origin.surfaceID]
        )
    }

    /// Open a tab for a caller outside montty, which has no pane to place it
    /// by: at the end of the tabs of the window in front. The caller is in some
    /// other app, so `spec.focus` also raises the window and brings montty
    /// forward, and without it the user stays where they are. With no window
    /// open the tab gets one.
    func openTabInFrontWindow(_ spec: NewTab) -> WindowOutcome {
        let front = registry.keyWindow
        let window = front ?? registry.add()

        var outcome = openTab(spec, in: window, directory: nil)
        if front == nil {
            outcome.createWindows = [
                WindowPlan(windowID: window.id, frame: nil, cascadeFrom: nil)
            ]
        }
        if spec.focus {
            outcome.raiseWindow = window.id
            outcome.activateApp = true
        }
        return outcome
    }

    /// Adds the tab `spec` describes to `window`. It starts in `directory`
    /// unless `spec` names one.
    private func openTab(
        _ spec: NewTab, in window: WindowModel, directory: String?
    ) -> WindowOutcome {
        let tab = Tab(name: spec.name ?? "", position: window.tabStore.tabs.count)
        // `Tab.init` seeds one leaf with a placeholder surface id. Take that
        // leaf's id: `surfacesCreated` remaps it to the id Ghostty mints.
        guard let leaf = SplitTree.allLeaves(node: tab.splitRoot).first else {
            return WindowOutcome()
        }
        window.tabStore.append(tab: tab)
        if spec.focus { window.tabStore.activeTabID = tab.id }

        let monttyID = UUID().uuidString
        if !spec.command.isEmpty { pendingLaunches[monttyID] = spec.command }

        var outcome = WindowOutcome()
        outcome.createSurfaces = [
            SurfacePlan(
                leafID: leaf.id,
                windowID: window.id,
                tabID: tab.id,
                monttyID: monttyID,
                workingDirectory: spec.directory ?? directory,
                resumeCommand: nil,
                runsLaunch: !spec.command.isEmpty
            )
        ]
        return outcome
    }

    /// Hands over the command kept for the surface `monttyID` names, once. A
    /// second ask, or one from a surface opened without a command, gets nil.
    func takeLaunch(monttyID: String) -> [String]? {
        pendingLaunches.removeValue(forKey: monttyID)
    }

    /// A tab drag was released at `point`, in screen coordinates. Released over
    /// empty space it tears the tab off into a window of its own, sized like the
    /// one it left and opened with its title bar under the cursor. Released over
    /// another window it moves there, after that window's active tab, wherever
    /// in the window it was released. Released over its own window it stays.
    ///
    /// A sidebar the tab is dropped on places it too, through `moveTab`, and
    /// the two may arrive in either order. Both name the same window, and the
    /// sidebar's index is the more specific, so it is right for it to win when
    /// it comes second and harmless when it came first.
    ///
    /// `windowFrames` is every open window's on-screen frame, `screens` the
    /// visible area of each display, and `windowUnderCursor` the frontmost
    /// window at the point, which only the shell can read. The new window is
    /// kept on the display the cursor is on. A window's only tab is never torn
    /// off, since the new window would just replace the one it left.
    func tabDragEnded(
        id tabID: UUID,
        releasedAt point: CGPoint,
        windowFrames: [UUID: WindowFrame],
        screens: [CGRect],
        windowUnderCursor: UUID? = nil
    ) -> WindowOutcome {
        if let target = windowUnderCursor.flatMap(registry.window(id:)),
           let home = registry.locate(tabID: tabID), home.id != target.id {
            let store = target.tabStore
            let active = store.tabs.firstIndex { $0.id == store.activeTabID }
            return moveTab(
                id: tabID, toWindow: target.id, at: active.map { $0 + 1 } ?? store.tabs.count
            )
        }
        guard !windowFrames.values.contains(where: { $0.rect.contains(point) }),
              let source = registry.locate(tabID: tabID),
              source.tabStore.tabs.count > 1,
              let tab = source.tabStore.detach(id: tabID) else { return WindowOutcome() }

        let size = windowFrames[source.id] ?? source.frame
        // Clamped to the display under the cursor, not to whichever display the
        // frame overlaps most: dropped near the bottom of one display, a window
        // that overhangs would otherwise open on the one beneath it.
        let display = screens.first { $0.contains(point) } ?? screens.first
        let frame = size.isEmpty ? nil : WindowFrame(
            x: point.x - 40, y: point.y + 12 - size.height,
            width: size.width, height: size.height
        ).clamped(toVisible: display.map { [$0] } ?? [])

        return openWindow(holding: tab, from: source, frame: frame, cascadeFrom: nil)
    }

    /// Move a tab into a window of its own without a drag. The new window is
    /// placed as a new window is, offset from the one the tab left. A window's
    /// only tab stays where it is, as it does for a tear-off.
    func moveTabToNewWindow(id tabID: UUID) -> WindowOutcome {
        guard let source = registry.locate(tabID: tabID),
              source.tabStore.tabs.count > 1,
              let tab = source.tabStore.detach(id: tabID) else { return WindowOutcome() }
        return openWindow(holding: tab, from: source, frame: nil, cascadeFrom: source.id)
    }

    /// Registers a window whose one tab is `tab`, already detached from
    /// `source`, and names the AppKit work to show it. The tab brings its
    /// surfaces, so none are created.
    private func openWindow(
        holding tab: Tab,
        from source: WindowModel,
        frame: WindowFrame?,
        cascadeFrom: UUID?
    ) -> WindowOutcome {
        let window = registry.add(WindowModel(
            sidebarWidth: source.sidebarWidth,
            frame: frame ?? WindowFrame(x: 0, y: 0, width: 0, height: 0)
        ))
        window.tabStore.insert(tab: tab, at: 0)
        window.tabStore.activeTabID = tab.id
        registry.keyWindowID = window.id

        var outcome = WindowOutcome()
        outcome.createWindows = [
            WindowPlan(windowID: window.id, frame: frame, cascadeFrom: cascadeFrom)
        ]
        outcome.raiseWindow = window.id
        outcome.save = true
        return outcome
    }

    /// Close the window owning `surfaceID`. `nil` means the caller has no
    /// surface to give, and the window in front closes. A surface id that was
    /// given but does not resolve to a window returns an inert outcome rather
    /// than closing whichever window happens to be in front. This only asks:
    /// the teardown happens when AppKit reports the close through
    /// `windowDidClose`.
    func closeWindow(containing surfaceID: UUID?) -> WindowOutcome {
        let target: WindowModel?
        if let surfaceID {
            target = registry.locate(surfaceID: surfaceID)?.window
        } else {
            target = registry.keyWindow
        }
        guard let target else { return WindowOutcome() }

        var outcome = WindowOutcome()
        outcome.closeWindows = [target.id]
        return outcome
    }

    /// Bind the surface ids Ghostty minted to the leaves that asked for them.
    ///
    /// Saves, so a surface opened after launch reaches disk without waiting for
    /// the next scheduled autosave -- but not while a restore is still in
    /// flight, where this runs before the shell has re-keyed the saved color
    /// overrides onto the ids Ghostty just minted.
    func surfacesCreated(_ bindings: [UUID: UUID]) -> WindowOutcome {
        for window in registry.windows {
            for tab in window.tabStore.tabs {
                tab.bindSurfaces(bindings)
            }
        }
        var outcome = WindowOutcome()
        outcome.save = isRestored
        return outcome
    }

    /// The shell has finished assembling the restored session. Opens saving for
    /// the rest of the process and takes the launch's first save, which is the
    /// earliest point where a written session is complete.
    func restoreCompleted() -> WindowOutcome {
        isRestored = true
        var outcome = WindowOutcome()
        outcome.save = true
        return outcome
    }

    /// The working directory recorded for a surface, used so a new window opens
    /// where you were.
    private func directory(ofSurface surfaceID: UUID) -> String? {
        registry.locate(surfaceID: surfaceID)?.tab.surfaceDirectories[surfaceID]
    }

    /// Rebuild the registry from a saved session. Windows join the registry
    /// now; the outcome names the AppKit work and the surfaces to create.
    func restore(_ snapshot: SessionSnapshot?) -> WindowOutcome {
        var outcome = WindowOutcome()
        if let snapshot {
            outcome.applySettings = SettingsUpdate(
                surfaceTintEnabled: snapshot.surfaceTintEnabled,
                surfaceTintStrength: snapshot.surfaceTintStrength,
                repoColorOverrides: snapshot.repoColorOverrides,
                minimap: MinimapSettings(
                    visibility: snapshot.minimapVisibility, height: snapshot.minimapHeight
                ),
                tabTintStrength: snapshot.tabTintStrength,
                repoSettingOverrides: snapshot.repoSettingOverrides
            )
        }

        let restorable = (snapshot?.windows ?? []).filter { !$0.tabs.isEmpty }
        guard !restorable.isEmpty else {
            var fresh = newWindow(standingInFor: snapshot?.lastClosedWindow)
            fresh.applySettings = outcome.applySettings
            return fresh
        }

        for saved in restorable {
            let window = registry.add(WindowModel(
                id: saved.windowID,
                sidebarWidth: saved.sidebarWidth,
                frame: saved.frame
            ))
            for savedTab in saved.tabs.sorted(by: { $0.position < $1.position }) {
                outcome.createSurfaces += restoreTab(savedTab, into: window)
            }
            window.tabStore.activeTabID = saved.activeTabID ?? window.tabStore.tabs.first?.id
            outcome.createWindows.append(WindowPlan(
                windowID: window.id,
                frame: saved.frame.isEmpty ? nil : saved.frame,
                cascadeFrom: nil
            ))
        }

        let savedKey = snapshot?.keyWindowID
        registry.keyWindowID = savedKey.flatMap { registry.window(id: $0)?.id }
            ?? registry.windows.first?.id
        outcome.raiseWindow = registry.keyWindowID
        return outcome
    }

    /// Rebuild one saved tab in `window`, returning the surfaces it needs.
    private func restoreTab(_ savedTab: TabSnapshot, into window: WindowModel) -> [SurfacePlan] {
        let tab = Tab(id: savedTab.tabID, name: savedTab.name, position: savedTab.position)
        tab.splitRoot = savedTab.splitLayout
        tab.focusedLeafID = savedTab.focusedLeafID
        tab.colorOverride = savedTab.colorOverride
        tab.minimapVisibility = savedTab.minimapVisibility
        tab.minimapHeight = savedTab.minimapHeight
        tab.settings = savedTab.settingOverrides
        window.tabStore.append(tab: tab)

        return SplitTree.allLeaves(node: tab.splitRoot).map { leaf in
            let resumeCommand = savedTab.leafResumeCommands[leaf.id]
            // Kept on the tab so the next save writes it again; binding
            // moves it onto the surface Ghostty creates for this leaf.
            tab.resumeCommands[leaf.surfaceID] = resumeCommand
            tab.surfaceSettings[leaf.surfaceID] = savedTab.leafSettingOverrides[leaf.id]
            tab.surfaceNames[leaf.surfaceID] = savedTab.leafNames[leaf.id]
            return SurfacePlan(
                leafID: leaf.id,
                windowID: window.id,
                tabID: tab.id,
                monttyID: UUID().uuidString,
                workingDirectory: savedTab.leafDirectories[leaf.id],
                resumeCommand: resumeCommand
            )
        }
    }

    /// The session montty would write right now. Takes the values only the
    /// shell can answer -- a window's on-screen frame and a surface's live
    /// working directory -- and the settings that live there.
    func snapshot(
        surfaceTintEnabled: Bool,
        surfaceTintStrength: Double,
        repoColorOverrides: [String: PaneTint],
        frames: [UUID: WindowFrame],
        directories: [UUID: String],
        minimap: MinimapSettings = MinimapSettings(),
        tabTintStrength: Double = TabTintStrength.default,
        repoSettingOverrides: [String: SettingOverrides] = [:]
    ) -> SessionSnapshot {
        var snapshot = SessionSnapshotBuilder.snapshot(
            windows: registry.windows,
            keyWindowID: registry.keyWindowID,
            surfaceTint: SurfaceTintSettings(
                enabled: surfaceTintEnabled, strength: surfaceTintStrength
            ),
            repoColorOverrides: repoColorOverrides,
            environment: SessionEnvironment(
                frame: { frames[$0.id] ?? $0.frame },
                directory: { directories[$0] }
            ),
            minimap: minimap,
            tabTintStrength: tabTintStrength,
            repoSettingOverrides: repoSettingOverrides
        )
        snapshot.lastClosedWindow = lastClosedWindow
        return snapshot
    }
}
