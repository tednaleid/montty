// ABOUTME: What `montty tab new` works out for itself when it runs outside every montty
// ABOUTME: pane, where no MONTTY_* variable says which montty to talk to or where it is.

import Foundation

/// A program outside montty, such as a menu bar app or an SSH login, asking
/// for a tab. A pane's environment names its montty's socket; this one's may
/// be empty.
struct OutsideCaller {
    let environment: [String: String]

    var socketPath: String {
        ControlTransport.socketPath(in: environment)
    }

    /// What a montty started for this caller is given: which socket to serve
    /// and which session to open. Everything else in the caller's environment
    /// is its own business and stays out of the shells montty opens.
    var launchEnvironment: [String: String] {
        environment.filter { key, value in
            ["MONTTY_SOCKET", "MONTTY_SESSION_DIR"].contains(key) && !value.isEmpty
        }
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
