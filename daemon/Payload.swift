// Talks to payload.dylib in Dock over its unix socket. Line protocol: see payload/payload.m.

import Cocoa

let user = ProcessInfo.processInfo.environment["USER"] ?? "user"
let socketPath = "/tmp/nori_\(user).socket"

// Calls body with the sockaddr of a unix socket path, for connect and bind.
func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    _ = path.withCString { strncpy(&addr.sun_path.0, $0, 103) }
    return withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

// One connection per call: pass all lines of a layout at once. False if no payload is listening, or if it is hung:
// its queue would keep the lines for good, and a Space switch sent there wouldn't fall back to the shortcut.
// evenHung: for tellPayload, whose answer is how a payload that was only slow comes back.
@discardableResult
func send(_ lines: [String], evenHung: Bool = false) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    guard evenHung || !payloadWatch.hung, withAddress(socketPath, { connect(fd, $0, $1) }) == 0 else {
        withoutPayload(lines)
        return false
    }
    _ = (lines.joined(separator: "\n") + "\n").withCString { write(fd, $0, strlen($0)) }
    return true
}

// Dock restarting (a crash, `killall Dock`) takes the payload with it, and from then on `send` drops every command.
// A payload whose animation queue hangs is as good as gone, though it still takes connections. Checked every 2 s, see
// PayloadWatch (Loader.swift). nori's own Dock restarts don't get here: loadPayload blocks the main thread through its
// restart, and restartDockSoon runs on the way out.
var payloadLost = false
var payloadWatch = PayloadWatch()

func watchPayload() {
    payloadWatch.look(connects: payloadAlive(), answers: separateSpaces)  // "P" goes out only then
    if payloadLost, payloadWatch.misses == 0, !payloadWatch.hung { return payloadBack() }
    guard payloadWatch.lost, !payloadLost else { return }  // lost already: running without it, see runWithoutPayload
    payloadLost = true
    let why = payloadWatch.hung ? "nori's helper in Dock stopped answering." : "Dock restarted, and nori's helper went with it."
    resetOverview()             // nothing would close it, and an open overview keeps every click
    spaceLayoutDone(layoutSeq)  // nothing would report the end of a running layout
    report(Problem(key: "payload", title: "nori is not running in Dock", help: "\(why) Windows and Spaces stay put until you choose this to reload nori.",
                   fix: #selector(MenuActions.reloadPayload)))
    if alert("nori stopped working",
             "\(why) Windows and Spaces stay put until it is back. Reloading restarts Dock and may ask for your password. You can also do it later from nori's menu.",
             ["Reload", "Later"]) == .alertFirstButtonReturn {
        reloadDockPayload()
    }
}

// The one call that gets the payload back while nori runs. Cancelled or failed, nori goes on without it.
func reloadDockPayload() {
    loadPayload()
    if payloadAlive() { payloadBack() }
}

func payloadBack() {
    payloadLost = false
    payloadWatch = PayloadWatch()
    clearProblem("payload")
    bordersSent = [:]  // they went with the old payload
    dropBasicBorders()
    send(["P \(getpid())"])  // vertical Spaces from now on, not from the next repeat
    layout(immediate: false)
}

// What each hook in payload.m gives the user, so what is lost when it doesn't go in. Read from the payload, see
// "What a missing hook costs" in docs/WINDOWSERVER.md.
let hookLosses = [
    "SLSTransactionSetSpaceTransform": "Space switches mix in Dock's horizontal slide, --instant still slides, and windows on every Space (a status bar, PiP) move and scale with the Spaces.",
    "SLSTransactionSetSpaceShape": "Space switches can show a black band.",
    "SLSTransactionSetManagedDisplayCurrentSpace": "In the overview, from the second switch on, windows on every Space jump during the switch.",
    "SLSTransactionHideSpace": "In the overview, Spaces blink for a frame when a switch ends.",
]

// The payload's word after each "P": the hooks that didn't go in, comma-separated.
func hooksReported(_ failed: String) {
    payloadWatch.silence = 0
    let names = failed.split(separator: ",").map(String.init)
    for (name, loss) in hookLosses {
        if names.contains(name) {
            report(Problem(key: "hook-\(name)", title: "\(name) is not hooked on \(macOSBuild)", help: loss + " Choose this to copy a report.",
                           fix: #selector(MenuActions.copyReport)))
        } else {
            clearProblem("hook-\(name)")
        }
    }
}
