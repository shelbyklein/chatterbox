@testable import ChatterboxTestEngine
import Foundation
// Settings → Gemini → Switch Google Account (GeminiAccount): sets agy's Keychain sign-in aside,
// runs agy so it opens Google's account chooser, and puts the old sign-in back when no new one
// arrives. Runs against a throwaway Keychain entry and stand-in agy scripts, never the real one.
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
func run(_ path: String) -> GeminiAccount.Outcome {
    var result: GeminiAccount.Outcome = .failed("unset")
    Task { result = await GeminiAccount.switchAccount(agy: path); semaphore.signal() }
    semaphore.wait(); return result
}
// The sign-in sees no account (it was set aside) and the new one is saved.
let signIn = agy("agy-signin", """
/usr/bin/security find-generic-password -s "\(service)" -a antigravity >/dev/null 2>&1 && exit 9
/usr/bin/security add-generic-password -U -s "\(service)" -a antigravity -w newtoken
""")
check(run(signIn) == .switched && stored() == "newtoken", "a finished sign-in switches the account")

// Cancelled: agy gives up without a sign-in; the previous one comes back exactly.
_ = sh(["add-generic-password", "-U", "-s", service, "-a", "antigravity", "-w", old])
let cancelled = run(agy("agy-cancel", "exit 1"))
if case .kept = cancelled {} else { check(false, "cancel keeps the old account (\(cancelled))") }
check(stored() == old, "a cancelled sign-in restores the old sign-in exactly, quotes and all")

// Timed out: the browser tab left open; agy is stopped and the old sign-in is back.
let timedOut = run(agy("agy-hang", "sleep 30"))
if case .kept(let why) = timedOut { check(why.contains("timed out"), "timeout says so") } else { check(false, "timeout keeps the old account (\(timedOut))") }
check(stored() == old, "a timed-out sign-in restores the old sign-in")
print("PASS Switch Google Account: switches, and keeps the old account when cancelled or timed out")
exit(0)
