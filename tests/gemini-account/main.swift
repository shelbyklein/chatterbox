@testable import ChatterboxTestEngine
import Foundation
// Settings → Gemini → Switch Google Account (GeminiAccount): sets agy's Keychain sign-in aside,
// starts agy's sign-in (in Terminal for real; a stand-in launcher here), waits for the new
// sign-in, and puts the old one back when none arrives or it's cancelled. Runs against a throwaway Keychain entry and stand-in agy scripts, never the real one.
func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { exit(1) } }
let dir = CommandLine.arguments[1]
let service = "chatterbox-test-gemini-\(UUID().uuidString)"
GeminiAccount.item = .init(service: service, account: "antigravity")
GeminiAccount.signInTimeout = 3
func sh(_ args: [String]) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/security"); p.arguments = args
    let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
    try! p.run(); let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self).trimmingCharacters(in: .newlines))
}
func stored() -> String? { let r = sh(["find-generic-password", "-s", service, "-a", "antigravity", "-w"]); return r.0 == 0 ? r.1 : nil }
func agy(_ name: String, _ body: String) -> String {
    let path = dir + "/" + name
    try! ("#!/bin/sh\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
}
defer { _ = sh(["delete-generic-password", "-s", service, "-a", "antigravity"]) }
let old = "go-keyring-base64:b2xkIn\"quoted\\token"
_ = sh(["add-generic-password", "-s", service, "-a", "antigravity", "-w", old])
check(stored() == old, "starts signed in to the old account")

let semaphore = DispatchSemaphore(value: 0)
/// The stand-in launcher: starts the script and returns at once, as Terminal does.
func launcher(_ path: String) -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path)
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    return (try? p.run()) != nil
}
func run(_ path: String, cancelAfter: Double? = nil) -> GeminiAccount.Outcome {
    var result: GeminiAccount.Outcome = .failed("unset")
    let task = Task { result = await GeminiAccount.switchAccount(agy: path, launch: launcher); semaphore.signal() }
    if let cancelAfter { DispatchQueue.global().asyncAfter(deadline: .now() + cancelAfter) { task.cancel() } }
    semaphore.wait(); return result
}
// The sign-in sees no account (it was set aside) and the new one is saved a moment later.
let signIn = agy("agy-signin", """
/usr/bin/security find-generic-password -s "\(service)" -a antigravity >/dev/null 2>&1 && exit 9
sleep 1
/usr/bin/security add-generic-password -U -s "\(service)" -a antigravity -w newtoken
""")
check(run(signIn) == .switched && stored() == "newtoken", "a finished sign-in switches the account")

// Nothing arrives (tab closed, Terminal quit): the old sign-in comes back exactly after the wait.
_ = sh(["add-generic-password", "-U", "-s", service, "-a", "antigravity", "-w", old])
let timedOut = run(agy("agy-quit", "exit 1"))
if case .kept(let why) = timedOut { check(why.contains("timed out"), "timeout says so") } else { check(false, "timeout keeps the old account (\(timedOut))") }
check(stored() == old, "a sign-in that never finishes restores the old sign-in exactly, quotes and all")

// Cancel in Settings: the old sign-in is back right away.
let cancelled = run(agy("agy-wait", "sleep 30"), cancelAfter: 1.2)
if case .kept(let why) = cancelled { check(why.contains("Cancelled"), "cancel says so") } else { check(false, "cancel keeps the old account (\(cancelled))") }
check(stored() == old, "a cancelled switch restores the old sign-in")

// Terminal's script: agy's path quoted, so a path with spaces or quotes runs as itself.
print("PASS Switch Google Account: switches, and keeps the old account when cancelled or unfinished")
exit(0)
