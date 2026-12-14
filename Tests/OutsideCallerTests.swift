// ABOUTME: Verifies what `montty tab new` works out for itself when it runs outside every
// ABOUTME: pane: the socket, where the tab starts, what a started montty gets, and old apps.

import Foundation
import Testing
@testable import montty_unit

@Suite struct OutsideCallerTests {
    // MARK: - Socket

    /// TMPDIR is whatever the caller's own environment says, and an app macOS
    /// started never saw that, so the default has to come from the system.
    @Test func theDefaultSocketIgnoresTheCallersTemporaryDirectory() {
        let path = OutsideCaller(environment: ["TMPDIR": "/elsewhere/"]).socketPath

        #expect(!path.hasPrefix("/elsewhere"))
        #expect(path.hasPrefix("/var/folders/"))
        #expect(path.hasSuffix("/montty-hook.sock"))
    }

    @Test func aSocketInTheEnvironmentWins() {
        #expect(OutsideCaller(environment: ["MONTTY_SOCKET": "/tmp/dev.sock"]).socketPath == "/tmp/dev.sock")
    }

    @Test func anEmptySocketVariableCountsAsUnset() {
        let path = OutsideCaller(environment: ["MONTTY_SOCKET": ""]).socketPath

        #expect(path.hasSuffix("/montty-hook.sock"))
    }

    // MARK: - Starting montty

    @Test func aStartedMonttyGetsOnlyTheVariablesThatSayWhichMonttyItIs() {
        let caller = OutsideCaller(environment: [
            "MONTTY_SOCKET": "/tmp/dev.sock", "MONTTY_SESSION_DIR": "/tmp/session",
            "PATH": "/usr/bin", "MONTTY_PORT": "9876"
        ])

        #expect(caller.launchEnvironment
            == ["MONTTY_SOCKET": "/tmp/dev.sock", "MONTTY_SESSION_DIR": "/tmp/session"])
    }

    @Test func aBareEnvironmentPassesNothingOn() {
        #expect(OutsideCaller(environment: ["PATH": "/usr/bin"]).launchEnvironment.isEmpty)
        #expect(OutsideCaller(environment: ["MONTTY_SESSION_DIR": ""]).launchEnvironment.isEmpty)
    }

    // MARK: - Directory

    /// A menu bar app runs in `/`, which nobody means as a place to work.
    @Test func withoutADirectoryTheTabStartsAtHome() {
        let spec = OutsideCaller.startingSomewhere(NewTab(name: "review"))

        #expect(spec.resolvingDirectory(cwd: "/", home: "/Users/dev").directory == "/Users/dev")
        #expect(spec.name == "review")
    }

    @Test func aRequestedDirectoryIsKept() {
        #expect(OutsideCaller.startingSomewhere(NewTab(directory: "work")).directory == "work")
    }

    // MARK: - Older apps

    /// An app from before this request existed needs a surface in every
    /// request, and calls one without it malformed.
    @Test func anOlderAppsAnswerIsExplained() {
        let message = OutsideCaller.explanation(ofRejection: "malformed request")

        #expect(message.contains("older"))
        #expect(message.contains("restart"))
    }

    @Test func anyOtherRejectionIsPassedOnAsItIs() {
        #expect(OutsideCaller.explanation(ofRejection: "montty did not respond") == "montty did not respond")
    }
}
