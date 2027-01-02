// Dock loses the payload with every reboot, and getting it back takes root: task_for_pid on Dock. So the first load
// puts the loader and the payload where only root can change them, with a sudoers rule for exactly that command, and
// later loads run it without a password (loadPayload, App.swift). Copies, because a rule on the bundle's own files,
// which the user can write, would give root to any process of theirs. A build that changes them asks once more.
// See "Loading the payload without a password" in docs/WINDOWSERVER.md.

import Foundation

let installFolder = "/usr/local/libexec/nori"
let installedLoader = installFolder + "/loader"
let installedPayload = installFolder + "/payload.dylib"
let sudoersFile = "/etc/sudoers.d/nori-\(getuid())"  // one per user, so a second account doesn't replace the first's rule
let updatedFlag = "--updated"  // the relaunch after an update (Update.swift): load the new payload into Dock

// What `nori …` asks of the running nori; nil when this process is nori itself.
func clientArgs(_ argv: [String]) -> [String]? {
    let args = Array(argv.dropFirst())
    return args.isEmpty || args == [updatedFlag] ? nil : args
}

// What watchPayload makes of its look at the payload every 2 s. Gone: two refused connects in a row, as one can be a full
// backlog. Hung: it takes connections, but its animation queue, which answers every "P", said nothing for five looks.
// Looks and not seconds: a main thread that was busy, or a Mac that slept, missed the answers itself.
struct PayloadWatch {
    var misses = 0, silence = 0
    var hung: Bool { silence > 5 }
    var lost: Bool { misses >= 2 || hung }

    mutating func look(connects: Bool, answers: Bool) {  // answers: whether it is asked at all
        misses = connects ? 0 : misses + 1
        silence = connects && answers ? silence + 1 : 0
    }
}

func sudoersRule(uid: uid_t) -> String { "#\(uid) ALL=(root) NOPASSWD: \(installedLoader) \(installedPayload)" }

// Root's part of `nori uninstall`. The folder stays while another account's rule uses it. Accessibility's row can only go
// with Filesystem Protections off, so a failure there is no failure.
func uninstallScript(bundleID: String) -> String {
    "/usr/bin/sqlite3 '/Library/Application Support/com.apple.TCC/TCC.db' "
        + "\"DELETE FROM access WHERE service='kTCCServiceAccessibility' AND client='\(bundleID)'\" 2>/dev/null; "
        + "rm -f \(sudoersFile); "
        + "set -- /etc/sudoers.d/nori-*; [ -e \"$1\" ] || rm -rf \(installFolder)"
}

// Root's part of a first load; the paths come shell-quoted. visudo checks the rule before it goes in place, as a bad file
// in /etc/sudoers.d stops sudo for the whole machine. sudo skips a file with a dot in its name until then.
func installLoaderScript(loader: String, payload: String) -> String {
    let staged = "/etc/sudoers.d/.nori-\(getuid())"
    return "mkdir -p \(installFolder) && install -o root -g wheel -m 755 \(loader) \(payload) \(installFolder)/"
        + " && echo '\(sudoersRule(uid: getuid()))' > \(staged) && chmod 440 \(staged)"
        + " && visudo -cqf \(staged) && mv -f \(staged) \(sudoersFile)"
}
