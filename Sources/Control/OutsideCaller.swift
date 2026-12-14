// ABOUTME: What `montty tab new` works out for itself when it runs outside every montty
// ABOUTME: pane, where no MONTTY_* variable says which montty to talk to or where it is.

import Foundation

/// A program outside montty, such as a menu bar app or an SSH login, asking
/// for a tab. A pane's environment names its montty's socket; this one's may
/// be empty.
struct OutsideCaller {
    let environment: [String: String]

    /// Where the montty this caller means listens: `MONTTY_SOCKET`, or else
    /// where a montty macOS started puts it. The caller's own TMPDIR says
    /// nothing about that, so the default is asked of the system.
    var socketPath: String {
        launchEnvironment["MONTTY_SOCKET"] ?? Self.systemTemporaryDirectory + "montty-hook.sock"
    }

    /// What a montty started for this caller is given: which socket to serve
    /// and which session to open. Everything else in the caller's environment
    /// is its own business and stays out of the shells montty opens.
    var launchEnvironment: [String: String] {
        environment.filter { key, value in
            ["MONTTY_SOCKET", "MONTTY_SESSION_DIR"].contains(key) && !value.isEmpty
        }
    }

    /// The per-user temporary directory of an app macOS starts.
    private static var systemTemporaryDirectory: String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else {
            return NSTemporaryDirectory()
        }
        return String(cString: buffer)
    }

    /// A pane's tab starts where the pane is. Out here there is no pane, and
    /// an app's own working directory is `/`, so a request that names no
    /// directory starts at home.
    static func startingSomewhere(_ spec: NewTab) -> NewTab {
        var spec = spec
        spec.directory = spec.directory ?? "~"
        return spec
    }

    /// The message for a request montty turned down. A montty from before
    /// requests could come from outside calls this one malformed, which would
    /// send the user looking for a mistake in what they typed.
    static func explanation(ofRejection error: String) -> String {
        guard error == ControlError.malformedRequest.rawValue else { return error }
        return "the running montty is older than this command and only opens tabs from "
            + "inside its panes; restart montty to update it"
    }
}
