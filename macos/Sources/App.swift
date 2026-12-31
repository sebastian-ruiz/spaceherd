// The window: herdr on the left, VS Code on the right, the menu, and what the
// core asks for.
import AppKit
import GhosttyKit
import UserNotifications
import WebKit

final class MainWindow: NSWindow {
  #if TESTING
  // Acts focused without taking the user's focus.
  override var isKeyWindow: Bool { true }
  override var isMainWindow: Bool { true }
  #endif

  /// Keys with modifiers, before any view sees them. spaceherd's own Ctrl+Cmd
  /// keys always work. From herdr, the menu's come first, then VS Code's, as
  /// from VS Code's own terminal; the rest is the terminal's.
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    let flags = e.modifierFlags.intersection([.command, .control, .option, .shift])
    if flags == [.command, .control], NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return true }
    guard e.type == .keyDown, let terminal = firstResponder as? TerminalView else { return super.performKeyEquivalent(with: e) }
    // Not the clipboard's: Ghostty has its own, and Copy without a selection
    // would only beep.
    if flags.contains(.command), !(flags == .command && [7, 8, 9].contains(e.keyCode)), NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return true }
    if let page = app.codeViews.active, Core.forwardsToVSCode(e) {
      focus(page)
      if !page.performKeyEquivalent(with: e) { page.keyDown(with: e) }
      return true
    }
    return terminal.performKeyEquivalent(with: e)
  }

  /// AppKit sends no key release while Cmd is held.
  override func sendEvent(_ e: NSEvent) {
    if e.type == .keyUp, e.modifierFlags.contains(.command), let terminal = firstResponder as? TerminalView { return terminal.keyUp(with: e) }
    clicking = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(e.type)
    defer { clicking = false }
    super.sendEvent(e)
  }

  private var clicking = false
  /// Focus follows what the user clicks or asks for. VS Code focuses itself
  /// when it loads, which must not take the keyboard from herdr.
  override func makeFirstResponder(_ new: NSResponder?) -> Bool {
    if !clicking, !moving, firstResponder is TerminalView, let view = new as? NSView, let pages = app.codeViews, view.isDescendant(of: pages) { return false }
    return super.makeFirstResponder(new)
  }
  private var moving = false
  func focus(_ view: NSView) {
    moving = true
    defer { moving = false }
    makeFirstResponder(view)
  }
}

/// Lays out both sides, with a divider to drag between them.
final class SplitView: NSView {
  static let dividerWidth = 6.0
  var left: NSView? { didSet { swap(oldValue, left) } }
  var right: NSView? { didSet { swap(oldValue, right) } }
  let divider = Divider()
  var ratio = 0.42 { didSet { needsLayout = true } }
  var showsRight = false { didSet { needsLayout = true } }

  private func swap(_ old: NSView?, _ new: NSView?) {
    old?.removeFromSuperview()
    if let new { addSubview(new, positioned: .below, relativeTo: divider) }
    needsLayout = true
  }
  init() {
    super.init(frame: .zero)
    addSubview(divider)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let x = showsRight ? (bounds.width * ratio).rounded() : bounds.width
    left?.frame = NSRect(x: 0, y: 0, width: showsRight ? x - SplitView.dividerWidth : x, height: bounds.height)
    divider.isHidden = !showsRight
    divider.frame = NSRect(x: x - SplitView.dividerWidth, y: 0, width: SplitView.dividerWidth, height: bounds.height)
    right?.isHidden = !showsRight
    if showsRight { right?.frame = NSRect(x: x, y: 0, width: bounds.width - x, height: bounds.height) }
  }

  final class Divider: NSView {
    var onDrag: (Double) -> Void = { _ in }
    var onDone: () -> Void = {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var hot = false { didSet { needsDisplay = true } }
    override func draw(_ rect: NSRect) {
      (hot ? NSColor(red: 0, green: 0x78 / 255, blue: 0xd4 / 255, alpha: 1) : NSColor(white: effectiveAppearance.name == .aqua ? 0.85 : 0.17, alpha: 1)).setFill()
      bounds.fill()
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self))
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseEntered(with e: NSEvent) { hot = true }
    override func mouseExited(with e: NSEvent) { if NSEvent.pressedMouseButtons == 0 { hot = false } }
    override func mouseDown(with e: NSEvent) { hot = true }
    override func mouseDragged(with e: NSEvent) { onDrag(superview!.convert(e.locationInWindow, from: nil).x) }
    override func mouseUp(with e: NSEvent) { hot = false; onDone() }
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, UNUserNotificationCenterDelegate {
  private(set) var core: Core?
  private(set) var ghostty: Ghostty?
  private(set) var terminal: TerminalView?
  private(set) var codeViews: CodeViews!
  let split = SplitView()
  private(set) var window: MainWindow!

  func applicationDidFinishLaunching(_ notification: Notification) {
    buildMenu()
    window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1680, height: 1000), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = "spaceherd"
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 480, height: 300)
    window.collectionBehavior = .fullScreenPrimary
    // Dark until herdr has drawn.
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(white: 0x18 / 255, alpha: 1)
    window.contentView = split
    window.delegate = self
    #if TESTING
    window.setContentSize(NSSize(width: 1400, height: 800))
    window.orderBack(nil)
    #else
    window.center()
    window.setFrameAutosaveName("main")
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    #endif
    DispatchQueue.global(qos: .userInitiated).async {
      let core = Core()
      DispatchQueue.main.async { self.start(core) }
    }
  }

  private func start(_ new: Core?) {
    guard let new else { return fail("Its folder is \(Core.folder).") }
    core = new
    // Children get the login shell's PATH, and Ghostty passes on our own
    // environment.
    let env = new.env
    for key in environment.keys where env[key] == nil { unsetenv(key) }
    for (key, value) in env { setenv(key, value, 1) }

    codeViews = CodeViews(core: new)
    split.right = codeViews
    split.ratio = clamp((new.state("terminalWidth") as? Double) ?? (new.config["terminalWidth"] as? Double) ?? 0.42)
    split.divider.onDrag = { [split] x in split.ratio = clamp(x / split.bounds.width) }
    split.divider.onDone = { [split] in new.setState("terminalWidth", split.ratio) }

    guard let g = Ghostty(core: new) else { return fail("Ghostty's terminal didn't start.") }
    ghostty = g
    updateColorScheme()
    colorScheme = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in DispatchQueue.main.async { self?.updateColorScheme() } }
    new.onEvent = { [weak self] name, e in self?.handle(name, e) }
    if new.section("notifications")["system"] as? String ?? "never" != "never" || new.config["updates"] as? String == "auto" { askForNotifications() }
    attach()
    guard new.start() else { return fail("The core didn't start.") }
    new.focus(NSApp.isActive)
    #if TESTING
    if let url = environment["TEST_UPDATE_URL"] { new.startUpdates(url: url, key: environment["TEST_UPDATE_KEY"]) }
    #elseif UPDATES
    new.startUpdates()
    #endif
    let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.matchAppearance() }
    timer.tolerance = 1
    RunLoop.main.add(timer, forMode: .common)
    #if TESTING
    startTestServer()
    #endif
  }

  private func fail(_ detail: String) {
    log("couldn't start: \(detail)")
    alert("spaceherd couldn't start", detail) { _ in exit(1) }
  }

  /// Starts herdr, at first and after it ended.
  private func attach() {
    guard let core, let ghostty else { return }
    let old = terminal
    guard let new = TerminalView(ghostty: ghostty, core: core, frame: split.bounds, scale: window.backingScaleFactor) else { return fail("The terminal didn't start.") }
    new.onRestart = { [weak self] in self?.attach() }
    let hadFocus = old == nil || window.firstResponder === old
    terminal = new
    split.left = new
    old?.free()
    if hadFocus { window.makeFirstResponder(new) }
  }

  // MARK: events

  private func handle(_ name: String, _ e: Core.Object) {
    func s(_ key: String) -> String { e[key] as? String ?? "" }
    switch name {
    case "layout":
      let open = e["open"] as? Bool ?? false
      if !open, codeViews.hasFocus { focusTerminal(nil) }
      split.showsRight = open
    case "title": window.title = s("title")
    case "hide": codeViews.hide()
    case "message":
      let b = e["button"] as? Core.Object
      codeViews.show(message: s("text"), detail: e["detail"] as? String, button: b.map { ($0["label"] as? String ?? "", $0["link"] as? String ?? "") })
    case "show": codeViews.show(key: s("key"), machine: s("machine"), url: s("url"))
    case "view_url": codeViews.setURL(s("url"), of: s("key"))
    case "close": codeViews.close(s("key"))
    case "open_file":
      let key = s("key")
      codeViews.open(s("target"), in: key) { [weak self] _ in
        if let view = self?.codeViews.active, view === self?.codeViews.view(key) { self?.window.focus(view) }
      }
      focusVSCode(nil)
    case "open_url": openExternal(s("url"))
    case "notify": notify(title: s("title"), body: s("body"), machine: e["machine"] as? String, workspace: e["workspace"] as? String)
    case "badge":
      let count = e["count"] as? Int ?? 0
      NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
    case "bounce": NSApp.requestUserAttention(.informationalRequest)
    case "code_command":
      let installed = e["installed"] as? Bool ?? false
      alert(installed ? "Installed the ‘code’ command" : "Uninstalled the ‘code’ command",
            s("result") + (installed ? "\n\nNew shells have it. In shells that are already open, run: source ~/.zshrc (or ~/.bashrc)." : "\n\nShells that are already open keep it until they're restarted."))
    case "update": showUpdate(s("status"), s("version"))
    case "update_message":
      let restart = e["restart"] as? Bool ?? false
      alert(s("text"), s("detail"), buttons: restart ? ["Restart", "Later"] : ["OK"]) { if restart, $0 { self.core?.restartToUpdate() } }
    // Not from this dispatch block: quitting waits for others.
    case "quit": RunLoop.main.perform { NSApp.terminate(nil) }
    default: log("unknown event \(name)")
    }
  }

  // MARK: updates

  private let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(update), keyEquivalent: "")
  private var updateStatus = "idle"
  private func showUpdate(_ status: String, _ version: String) {
    updateStatus = status
    switch status {
    case "ready": updateItem.title = "Restart to Update to \(version)"
    case "downloading": updateItem.title = "Downloading \(version)…"
    case "checking": updateItem.title = "Checking for Updates…"
    case "available": updateItem.title = "Update to Spaceherd \(version)…"
    default: updateItem.title = "Check for Updates…"
    }
  }
  @objc private func update() { if updateStatus == "ready" { core?.restartToUpdate() } else { core?.checkForUpdates() } }

  // MARK: notifications

  private func askForNotifications() {
    #if !TESTING
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    center.requestAuthorization(options: [.alert, .sound]) { ok, error in if !ok { log("notifications are off: \(error?.localizedDescription ?? "not allowed in System Settings")") } }
    #endif
  }
  private func notify(title: String, body: String, machine: String?, workspace: String?) {
    #if TESTING
    testLog.append("notify \(title) | \(body) | \(machine ?? "") \(workspace ?? "")")
    #else
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    if let machine, let workspace { content.userInfo = ["machine": machine, "workspace": workspace] }
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { if let e = $0 { log("notification: \(e.localizedDescription)") } }
    #endif
  }
  /// The core decides whether to notify while spaceherd is in front.
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    done([.banner, .sound])
  }
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
    let info = response.notification.request.content.userInfo
    DispatchQueue.main.async {
      self.clickedNotification(machine: info["machine"] as? String, workspace: info["workspace"] as? String)
      done()
    }
  }
  func clickedNotification(machine: String?, workspace: String?) {
    #if !TESTING
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    #endif
    if let machine, let workspace { core?.activate(machine: machine, workspace: workspace) }
    focusTerminal(nil)
  }

  // MARK: appearance

  private var colorScheme: NSKeyValueObservation?
  /// For Ghostty themes that differ in light and dark mode.
  private func updateColorScheme() {
    guard let g = ghostty?.app else { return }
    let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    ghostty_app_set_color_scheme(g, dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
  }
  /// The title bar follows herdr's theme rather than the system's.
  private func matchAppearance() {
    guard let dark = terminal?.looksDark() else { return }
    let name: NSAppearance.Name = dark ? .darkAqua : .aqua
    if window.appearance?.name != name { window.appearance = NSAppearance(named: name) }
  }

  // MARK: focus, window and quitting

  @objc func focusTerminal(_ sender: Any?) { window.makeFirstResponder(terminal) }
  @objc func focusVSCode(_ sender: Any?) { if let page = codeViews?.active { window.focus(page) } }

  func windowDidBecomeKey(_ n: Notification) { terminal?.updateFocus() }
  func windowDidResignKey(_ n: Notification) { terminal?.updateFocus() }
  func windowDidChangeScreen(_ n: Notification) { terminal?.screenChanged(); terminal?.resized() }
  func windowDidChangeOcclusionState(_ n: Notification) {
    #if !TESTING
    if let s = terminal?.surface { ghostty_surface_set_occlusion(s, window.occlusionState.contains(.visible)) }
    #endif
  }
  func applicationDidBecomeActive(_ n: Notification) {
    core?.focus(true)
    if let g = ghostty?.app { ghostty_app_set_focus(g, true) }
  }
  func applicationDidResignActive(_ n: Notification) {
    core?.focus(false)
    if let g = ghostty?.app { ghostty_app_set_focus(g, false) }
  }
  func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { window?.makeKeyAndOrderFront(nil); return false }
  func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

  func windowShouldClose(_ sender: NSWindow) -> Bool { NSApp.terminate(nil); return false }
  private var quitting = false
  func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
    guard let codeViews, !quitting else { return .terminateNow }
    quitting = true
    codeViews.closeAll { a.reply(toApplicationShouldTerminate: true) }
    return .terminateLater
  }
  func applicationWillTerminate(_ n: Notification) {
    terminal?.free() // herdr's client ends; its spaces keep running
    core?.free()
    core = nil
  }

  // MARK: menu

  private func buildMenu() {
    let main = NSMenu()
    func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
      let m = NSMenu(title: title)
      items.forEach(m.addItem)
      let item = NSMenuItem()
      item.submenu = m
      main.addItem(item)
      return m
    }
    func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
      let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
      i.keyEquivalentModifierMask = mods
      i.target = target
      return i
    }
    func own(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem { item(title, action, key, [.control, .command], target: self) }
    let services = item("Services", nil)
    services.submenu = NSMenu()
    NSApp.servicesMenu = services.submenu
    let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "Spaceherd"
    updateItem.target = self
    #if UPDATES || TESTING
    let updates = [updateItem]
    #else
    let updates: [NSMenuItem] = []
    #endif
    _ = menu(name, [item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))] + updates + [
      .separator(),
      own("Install ‘code’ Command in herdr Panes…", #selector(installCode)), own("Uninstall ‘code’ Command", #selector(uninstallCode)), .separator(),
      services, .separator(),
      item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
      item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
      item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
    ])
    // Only the clipboard: undo and select all would take VS Code's keys.
    _ = menu("Edit", [item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v")])
    _ = menu("View", [
      own("Focus Terminal", #selector(focusTerminal), "\u{F702}"), own("Focus VS Code", #selector(focusVSCode), "\u{F703}"), .separator(),
      own("VS Code for This Space", #selector(toggleVSCode), "e"), own("Pin VS Code Folder to Focused Pane", #selector(repin)), own("Reload VS Code View", #selector(reloadVSCode)), .separator(),
      own("Open Config File", #selector(openConfig)), own("VS Code Developer Tools", #selector(openInspector)), .separator(),
      item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.control, .command]),
    ])
    NSApp.windowsMenu = menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), .separator(), item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))])
    NSApp.mainMenu = main
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(toggleVSCode): item.state = split.showsRight ? .on : .off
    case #selector(focusVSCode), #selector(reloadVSCode), #selector(openInspector): return codeViews?.active != nil
    case #selector(update): return core != nil && !["checking", "downloading"].contains(updateStatus)
    default: break
    }
    return core != nil
  }
  @objc private func toggleVSCode() { core?.toggleVSCode() }
  @objc private func repin() { core?.repin() }
  @objc private func reloadVSCode() { codeViews.reload() }
  @objc private func openInspector() { codeViews.openInspector() }
  @objc private func openConfig() { NSWorkspace.shared.open(URL(fileURLWithPath: Core.folder + "/config.json")) }
  @objc private func installCode() {
    alert("Make ‘code’ in herdr panes open files in spaceherd?",
          "Adds a marked ‘code’ function to ~/.zshrc and ~/.bashrc on this Mac and your SSH machines.\n\nIn a herdr pane, ‘code file.ts’ then opens the file in that space's VS Code; elsewhere ‘code’ works as before. Uninstall removes the block again.",
          buttons: ["Install", "Cancel"]) { if $0 { self.core?.codeCommand(install: true) } }
  }
  @objc private func uninstallCode() { core?.codeCommand(install: false) }
}

func clamp(_ ratio: Double) -> Double { min(0.85, max(0.15, ratio)) }

/// A dialog on the window; `done` gets whether the first button was chosen.
func alert(_ message: String, _ detail: String, buttons: [String] = ["OK"], done: @escaping (Bool) -> Void = { _ in }) {
  #if TESTING
  testLog.append("alert \(message) | \(detail)")
  done(true)
  #else
  let a = NSAlert()
  a.messageText = message
  a.informativeText = detail
  buttons.forEach { a.addButton(withTitle: $0) }
  a.beginSheetModal(for: app.window) { done($0 == .alertFirstButtonReturn) }
  #endif
}

func openExternal(_ link: String) {
  #if TESTING
  testLog.append("open \(link)")
  #else
  if let url = URL(string: link) { NSWorkspace.shared.open(url) }
  #endif
}

func reveal(_ path: String) {
  #if TESTING
  testLog.append("reveal \(path)")
  #else
  NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
  #endif
}

#if TESTING
let clipboard = NSPasteboard(name: .init("spaceherd-test"))
#else
let clipboard = NSPasteboard.general
#endif
