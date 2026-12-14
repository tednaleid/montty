// ABOUTME: Runs `montty tab new` for a caller outside every montty pane, starting
// ABOUTME: montty first when none is running.

import AppKit
import Foundation

extension ControlCLI {
    /// How long to wait for a montty that was started, in the two stretches
    /// `startMontty` describes. A start takes a second or so, most of it the
    /// session restore.
    private static let startWaits: [TimeInterval] = [2, 13]

    /// Opens the tab in the window in front. The request goes out before
    /// anything is started, so only a socket nobody listens on starts montty:
    /// one that is busy or too old to know the request still takes the
    /// connection and answers for itself.
    static func runTabFromOutside(_ spec: NewTab, caller: OutsideCaller) -> Never {
        let command = resolvingDirectory(of: .newTab(OutsideCaller.startingSomewhere(spec)))
        let payload = encoded(ControlRequest(surface: nil, command: command))
        func send() -> Result<Data, ControlTransportError> {
            ControlTransport.roundTrip(payload, socketPath: caller.socketPath, expectReply: true)
        }

        var outcome = send()
        if outcome == .failure(.notRunning) || outcome == .failure(.busy) {
            startMontty(for: caller, inFront: spec.focus)
            outcome = send()
        }

        let parsed = (try? JSONSerialization.jsonObject(with: answer(to: outcome))) as? [String: Any]
        guard parsed?["ok"] as? Bool == true else {
            let error = parsed?["error"] as? String ?? "request rejected"
            fail(OutsideCaller.explanation(ofRejection: error), .rejected)
        }
        exit(ExitCode.ok.rawValue)
    }

    /// Starts the app this binary belongs to and returns once it answers.
    ///
    /// Callers racing to do this each start one, and the instance lock leaves
    /// a single montty that answers them all. The same lock turns a start away
    /// from a montty that is still on its way out, which then never answers, so
    /// a start that has ended without one answering is tried once more. A
    /// start macOS refuses has nothing to wait for or try again.
    private static func startMontty(for caller: OutsideCaller, inFront: Bool) {
        var started: Result<pid_t, Error>?
        for wait in startWaits {
            if !isRunning(started) {
                started = launchApp(environment: caller.launchEnvironment, inFront: inFront)
            }
            if case .failure(let error) = started {
                fail("could not start montty: \(error.localizedDescription)", .notRunning)
            }
            if ControlProbe.waitUntilLive(socketPath: caller.socketPath, timeout: wait) { return }
        }
        let seconds = Int(startWaits.reduce(0, +))
        fail("started montty, but it did not answer on \(caller.socketPath) within \(seconds) seconds", .notRunning)
    }

    private static func isRunning(_ started: Result<pid_t, Error>?) -> Bool {
        guard case .success(let pid) = started, pid > 0 else { return false }
        return kill(pid, 0) == 0
    }

    /// The app bundle this binary sits in. A link to the binary from a
    /// directory on PATH is followed, since `Bundle.main` only looks beside it.
    private static var appURL: URL {
        let binary = Bundle.main.executableURL ?? Bundle.main.bundleURL
        return binary.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Goes through Launch Services, so montty is an app of its own: it is not
    /// a child of the caller, and asks for permissions under its own name. A
    /// new instance is asked for because a montty serving another socket may be
    /// running from the same bundle.
    private static func launchApp(
        environment: [String: String], inFront: Bool
    ) -> Result<pid_t, Error> {
        // An app started this way inherits the environment of the process that
        // asked, and would hand it on to the shell in every pane. Nothing else
        // in this process reads its environment from here on.
        for name in ProcessInfo.processInfo.environment.keys { unsetenv(name) }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = inFront
        configuration.environment = environment

        let done = DispatchSemaphore(value: 0)
        var started: Result<pid_t, Error> = .success(-1)
        NSWorkspace.shared.openApplication(
            at: appURL, configuration: configuration
        ) { app, error in
            started = error.map { .failure($0) } ?? .success(app?.processIdentifier ?? -1)
            done.signal()
        }
        done.wait()
        return started
    }
}
