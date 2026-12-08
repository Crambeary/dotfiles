// Controlled test app for the shortcut-delivery QA: a regular app with one window that
// records every key event it receives, plus its own activation changes, to a log file.
// It never sends anything. Build: swiftc -O keyrecorder.swift -o keyrecorder
//   keyrecorder NAME LOGFILE [--poke-on-first-event PID]
// SIGUSR1 activates this app (lets a test move focus on demand). With --poke-on-first-event
// the app signals PID (SIGUSR1) the moment it receives its first key event, which moves
// focus to that process in the middle of a chord.
import AppKit

let args = CommandLine.arguments
let invalidArgumentsExitCode: Int32 = 2
guard args.count >= 3 else { FileHandle.standardError.write(Data("usage: keyrecorder NAME LOG\n".utf8)); exit(invalidArgumentsExitCode) }
let name = args[1]
let logPath = args[2]
var pokePid: pid_t? = nil
if let i = args.firstIndex(of: "--poke-on-first-event"), i + 1 < args.count { pokePid = pid_t(args[i + 1]) }

FileManager.default.createFile(atPath: logPath, contents: nil)
let log = FileHandle(forWritingAtPath: logPath)!
let t0 = Date()
let millisecondsPerSecond = 1000.0
func emit(_ s: String) {
    let ms = Int(Date().timeIntervalSince(t0) * millisecondsPerSecond)
    log.write(Data("\(ms) \(name) \(s)\n".utf8))
    try? log.synchronize()
}
func flags(_ f: NSEvent.ModifierFlags) -> String {
    var o: [String] = []
    if f.contains(.command) { o.append("cmd") }
    if f.contains(.option) { o.append("alt") }
    if f.contains(.shift) { o.append("shift") }
    if f.contains(.control) { o.append("ctrl") }
    return o.isEmpty ? "-" : o.joined(separator: "+")
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let recorderWindowRect = NSRect(x: 80, y: 500, width: 360, height: 160)
let statusLabelFrame = NSRect(x: 20, y: 60, width: 320, height: 24)
let win = NSWindow(contentRect: recorderWindowRect,
                   styleMask: [.titled], backing: .buffered, defer: false)
win.title = "keyrecorder \(name)"
let label = NSTextField(labelWithString: "keyrecorder \(name) pid \(getpid())")
label.frame = statusLabelFrame
win.contentView?.addSubview(label)

var poked = false
NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { e in
    let kind = e.type == .keyDown ? "keyDown" : e.type == .keyUp ? "keyUp" : "flags"
    emit("\(kind) code=\(e.keyCode) flags=\(flags(e.modifierFlags)) repeat=\(e.type == .flagsChanged ? false : e.isARepeat)")
    if !poked, let p = pokePid { poked = true; kill(p, SIGUSR1) }
    return nil // swallow: no beep
}
NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in emit("active") }
NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in emit("resign") }

signal(SIGUSR1, SIG_IGN)
let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
src.setEventHandler { app.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil) }
src.resume()

win.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
emit("started pid=\(getpid())")
app.run()
