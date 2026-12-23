import AppKit
import Carbon.HIToolbox
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let c = Controller.shared; var window: NSWindow?, item: NSStatusItem!, hot: EventHotKeyRef?, term: DispatchSourceSignal?
    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength); let m = NSMenu(); m.delegate = self; item.menu = m
        c.statusChanged = { [weak self] in self?.icon() }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)) // ⌃⌥J
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in DispatchQueue.main.async { Controller.shared.toggle() }; return noErr }, 1, &spec, nil, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_J), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x484A_5055, id: 1), GetApplicationEventTarget(), 0, &hot)
        signal(SIGTERM, SIG_IGN); term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); term?.setEventHandler { NSApp.terminate(nil) }; term?.resume()
        c.begin(); icon(); mainMenu(); if !CommandLine.arguments.contains("--background") { show() } else if !c.present { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if !self.c.present && self.window == nil { NSApp.terminate(nil) } } }
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { show(); return true }
    func applicationWillTerminate(_ n: Notification) { c.end() }
    func icon() { let i = NSImage(systemSymbolName: c.active ? "hifispeaker.2.fill" : "hifispeaker.2", accessibilityDescription: c.title); i?.isTemplate = true; item.button?.image = i; item.button?.toolTip = c.title }
    @objc func show() {
        if window == nil {
            let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 1120, height: 660), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.title = "Hapju"; w.isReleasedWhenClosed = false; w.backgroundColor = NSColor(T.bg); w.appearance = NSAppearance(named: .darkAqua); w.minSize = .init(width: 1040, height: 620)
            w.contentView = NSHostingView(rootView: RootView(c: c).ignoresSafeArea()); w.delegate = self; w.center(); w.setFrameAutosaveName("main"); window = w }
        NSApp.setActivationPolicy(.regular); c.windowVisible = true; window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func windowWillClose(_ n: Notification) { c.windowVisible = false; NSApp.setActivationPolicy(.accessory) }
    func windowDidChangeOcclusionState(_ n: Notification) { if let w = window, w.isVisible { let v = w.occlusionState.contains(.visible); if v != c.windowVisible { c.windowVisible = v } } }
    func mainMenu() {
        let bar = NSMenu(), a = NSMenuItem(), am = NSMenu(); a.submenu = am; bar.addItem(a)
        am.addItem(withTitle: L("창 닫기", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"); am.addItem(withTitle: L("Hapju 종료", "Quit Hapju"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); NSApp.mainMenu = bar
    }
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ s: Selector?, _ k: String = "", _ on: Bool = false, _ r: Any? = nil) { let i = NSMenuItem(title: t, action: s, keyEquivalent: k); i.target = self; i.state = on ? .on : .off; i.representedObject = r; if k == "j" { i.keyEquivalentModifierMask = [.control, .option] }; m.addItem(i) }
        if c.present { add(c.active ? L("\(c.macName)만 듣기", "Use the \(c.macName) only") : L("함께 듣기", "Play together"), #selector(toggle), "j") }
        add(L("Hapju 열기", "Open Hapju"), #selector(show)); m.addItem(.separator())
        for x in Scene.all { add(x.title, #selector(scene(_:)), "", c.s.scene == x.id, x.id) }
        m.addItem(.separator()); if c.isBluetooth { add(c.present ? L("\(c.s.label) 연결 끊기", "Disconnect \(c.s.label)") : L("\(c.s.label) 연결", "Connect \(c.s.label)"), #selector(link)) }
        add(L("종료", "Quit"), #selector(quit))
    }
    @objc func toggle() { c.toggle() }
    @objc func link() { if c.present { c.disconnect() } else { c.connect() } }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func scene(_ i: NSMenuItem) { if let x = Scene.all.first(where: { $0.id == i.representedObject as? String }) { var n = c.s; n.scene = x.id; n.sound = x.sound; c.s = n } }
}
@main enum Main {
    static func main() {
        if let mine = Bundle.main.bundleIdentifier, let other = NSRunningApplication.runningApplications(withBundleIdentifier: mine).first(where: { $0.processIdentifier != getpid() }) { other.activate(); return }
        let app = NSApplication.shared, d = AppDelegate(); app.delegate = d; app.setActivationPolicy(.accessory); withExtendedLifetime(d) { app.run() }
    }
}
