// herdr in a Ghostty surface. The key, mouse and input method handling is
// adapted from Ghostty's macOS app: MIT, Copyright (c) 2024 Mitchell
// Hashimoto, Ghostty contributors (see THIRD-PARTY.md).
import AppKit
import Carbon
import GhosttyKit
import IOSurface

private func terminalView(_ userdata: UnsafeMutableRawPointer?) -> TerminalView? {
  userdata.map { Unmanaged<TerminalView>.fromOpaque($0).takeUnretainedValue() }
}

private func tick() {
  if let g = app.ghostty?.app { ghostty_app_tick(g) }
}

/// Ghostty's app object and its settings: the user's Ghostty config, then what
/// spaceherd's config or herdr needs.
final class Ghostty {
  private(set) var app: ghostty_app_t!
  private let config: ghostty_config_t

  init?(core: Core) {
    guard ghostty_init(1, CommandLine.unsafeArgv) == 0, let c = ghostty_config_new() else { return nil }
    config = c
    #if TESTING
    if let file = environment["TEST_GHOSTTY_CONFIG"] { ghostty_config_load_file(c, file) }
    #else
    ghostty_config_load_default_files(c)
    ghostty_config_load_recursive_files(c)
    #endif
    let file = NSTemporaryDirectory() + "spaceherd-\(getpid()).ghostty"
    do {
      try Ghostty.settings(core).write(toFile: file, atomically: true, encoding: .utf8)
      ghostty_config_load_file(c, file)
      try FileManager.default.removeItem(atPath: file)
    } catch { log("Ghostty settings: \(error)") }
    ghostty_config_finalize(c)
    for i in 0..<ghostty_config_diagnostics_count(c) {
      log("Ghostty config: " + String(cString: ghostty_config_get_diagnostic(c, i).message))
    }
    var runtime = ghostty_runtime_config_s(
      userdata: nil,
      supports_selection_clipboard: false,
      wakeup_cb: { _ in DispatchQueue.main.async(execute: tick) },
      action_cb: { _, target, action in
        guard target.tag == GHOSTTY_TARGET_SURFACE else { return false }
        return terminalView(ghostty_surface_userdata(target.target.surface))?.perform(action) ?? false
      },
      read_clipboard_cb: { userdata, _, state, _, _, _ in
        guard let surface = terminalView(userdata)?.surface, let text = clipboard.string(forType: .string) else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
        Ghostty.complete(surface, state, text, confirmed: false)
        return GHOSTTY_CLIPBOARD_READ_STARTED
      },
      // Pastes only: programs may not read the clipboard (clipboard-read).
      confirm_read_clipboard_cb: { userdata, confirm, state, request in
        guard let surface = terminalView(userdata)?.surface else { return }
        guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let c = confirm?.pointee, c.contents_len > 0, let item = c.contents?.pointee, item.len > 0 else {
          return ghostty_surface_deny_clipboard_request(surface, state)
        }
        Ghostty.complete(surface, state, String(decoding: UnsafeRawBufferPointer(start: item.data, count: item.len), as: UTF8.self), confirmed: true)
      },
      write_clipboard_cb: { _, _, items, count, _ in
        for i in 0..<count {
          guard let item = items?[i], String(cString: item.mime).hasPrefix("text/plain") else { continue }
          clipboard.clearContents()
          clipboard.setString(String(decoding: UnsafeRawBufferPointer(start: item.data, count: item.len), as: UTF8.self), forType: .string)
          return
        }
      },
      // Also asked for by key bindings such as Cmd+W, while herdr runs.
      close_surface_cb: { userdata, alive in
        guard !alive, let view = terminalView(userdata) else { return }
        DispatchQueue.main.async { view.onRestart() }
      })
    app = ghostty_app_new(&runtime, config)
    if app == nil { return nil }
  }

  private static func complete(_ surface: ghostty_surface_t, _ state: UnsafeMutableRawPointer?, _ text: String, confirmed: Bool) {
    text.withCString { data in
      "text/plain".withCString { mime in
        var item = ghostty_clipboard_content_s(mime: mime, data: data, len: text.utf8.count)
        withUnsafePointer(to: &item) { p in
          var done = ghostty_clipboard_complete_s(contents: p, contents_len: 1, available: nil, available_len: 0, confirmed: confirmed, remember: false)
          ghostty_surface_complete_clipboard_request(surface, &done, state)
        }
      }
    }
  }

  private static func settings(_ core: Core) -> String {
    // herdr is the only program: no other command, title or typed input.
    var lines = ["initial-command =", "input =", "title =", "shell-integration = none", "term = xterm-256color", "clipboard-read = deny", "clipboard-write = allow"]
    // As in VS Code's terminal: Cmd+K clears, Cmd+F searches (in herdr).
    lines += ["keybind = super+k=text:\\x0c", "keybind = super+a=ignore", "keybind = super+w=ignore"]
    if let find = core.findSequence { lines.append("keybind = super+f=text:" + find.utf8.map { String(format: "\\x%02x", $0) }.joined()) }
    // Only what the user set: otherwise Ghostty's own config counts.
    let terminal = core.userConfig["terminal"] as? Core.Object ?? [:]
    if let family = terminal["fontFamily"] as? String, !family.isEmpty {
      lines.append("font-family =")
      lines += family.split(separator: ",").map { "font-family = " + $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
    }
    if let size = terminal["fontSize"] as? NSNumber { lines.append("font-size = \(size)") }
    if let option = terminal["macOptionIsMeta"] as? Bool { lines.append("macos-option-as-alt = \(option)") }
    return lines.joined(separator: "\n") + "\n"
  }
}

/// Mouse button numbers beyond left and right, as Ghostty names them.
private func otherButton(_ e: NSEvent) -> ghostty_input_mouse_button_e {
  switch e.buttonNumber {
  case 2: GHOSTTY_MOUSE_MIDDLE
  case 3: GHOSTTY_MOUSE_EIGHT // back
  case 4: GHOSTTY_MOUSE_NINE // forward
  default: GHOSTTY_MOUSE_UNKNOWN
  }
}

private let modifierPairs: [(NSEvent.ModifierFlags, ghostty_input_mods_e)] = [
  (.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL), (.option, GHOSTTY_MODS_ALT), (.command, GHOSTTY_MODS_SUPER),
]

private func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
  var m: UInt32 = flags.contains(.capsLock) ? GHOSTTY_MODS_CAPS.rawValue : 0
  for (flag, mod) in modifierPairs where flags.contains(flag) { m |= mod.rawValue }
  // Which side, for macos-option-as-alt = left or right.
  let raw = Int32(truncatingIfNeeded: flags.rawValue)
  if raw & NX_DEVICERSHIFTKEYMASK != 0 { m |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
  if raw & NX_DEVICERCTLKEYMASK != 0 { m |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
  if raw & NX_DEVICERALTKEYMASK != 0 { m |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
  if raw & NX_DEVICERCMDKEYMASK != 0 { m |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
  return ghostty_input_mods_e(m)
}

private var keyboardLayout: String? {
  guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
  return unsafeBitCast(id, to: CFString.self) as String
}

final class TerminalView: NSView, NSTextInputClient {
  private(set) var surface: ghostty_surface_t?
  /// A key was pressed after herdr ended.
  var onRestart: () -> Void = {}
  private let core: Core
  private var marked = ""
  /// Text the input method gave during a key press; nil outside of one.
  private var typed: [String]?
  private var lastCommandKey: TimeInterval?
  private var cursor = NSCursor.iBeam
  private var overLink = false
  private var focused = false

  init?(ghostty: Ghostty, core: Core, frame: NSRect, scale: CGFloat) {
    self.core = core
    super.init(frame: frame)
    let herdr = core.section("herdr")
    let command = ([herdr["command"] as? String ?? "herdr"] + (herdr["args"] as? [String] ?? []))
      .map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    var c = ghostty_surface_config_new()
    let me = Unmanaged.passUnretained(self).toOpaque()
    c.userdata = me
    c.platform_tag = GHOSTTY_PLATFORM_MACOS
    c.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: me))
    c.scale_factor = scale
    surface = command.withCString { cmd in
      home.withCString { folder in
        c.command = cmd
        c.working_directory = folder
        return ghostty_surface_new(ghostty.app, &c)
      }
    }
    guard surface != nil else { return nil }
    registerForDraggedTypes([.fileURL, .string, .URL])
    let steps = UserDefaults.standard.integer(forKey: "fontSteps")
    if steps != 0 { action("\(steps > 0 ? "increase" : "decrease")_font_size:\(abs(steps))") }
  }
  required init?(coder: NSCoder) { fatalError() }

  func free() {
    if let s = surface { surface = nil; ghostty_surface_free(s) }
  }
  deinit { free() }

  @discardableResult func action(_ name: String) -> Bool {
    guard let surface else { return false }
    return ghostty_surface_binding_action(surface, name, UInt(name.utf8.count))
  }

  func perform(_ a: ghostty_action_s) -> Bool {
    switch a.tag {
    case GHOSTTY_ACTION_SET_TITLE: core.title(String(cString: a.action.set_title.title))
    case GHOSTTY_ACTION_RING_BELL: core.bell()
    case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
      let n = a.action.desktop_notification
      core.notification(title: String(cString: n.title), body: String(cString: n.body))
    case GHOSTTY_ACTION_OPEN_URL:
      let u = a.action.open_url
      openExternal(String(decoding: UnsafeRawBufferPointer(start: u.url, count: Int(u.len)), as: UTF8.self))
    case GHOSTTY_ACTION_MOUSE_SHAPE: setCursor(a.action.mouse_shape)
    case GHOSTTY_ACTION_MOUSE_VISIBILITY: NSCursor.setHiddenUntilMouseMoves(a.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN)
    case GHOSTTY_ACTION_SHOW_CHILD_EXITED: showExited()
    case GHOSTTY_ACTION_RENDERER_HEALTH: if a.action.renderer_health == GHOSTTY_RENDERER_HEALTH_UNHEALTHY { log("the terminal's renderer is unhealthy") }
    default: return false
    }
    return true
  }

  private func showExited() {
    let label = NSTextField(labelWithString: " herdr exited. Press any key to reattach. ")
    label.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    label.textColor = .white
    label.drawsBackground = true
    label.backgroundColor = NSColor(white: 0.2, alpha: 1)
    label.sizeToFit()
    label.setFrameOrigin(NSPoint(x: 12, y: 12))
    addSubview(label)
  }

  // MARK: size and focus

  func resized() {
    guard let surface, let window else { return }
    let scale = window.backingScaleFactor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.contentsScale = scale
    CATransaction.commit()
    ghostty_surface_set_content_scale(surface, scale, scale)
    let size = convertToBacking(bounds).size
    if size.width >= 1, size.height >= 1 { ghostty_surface_set_size(surface, UInt32(size.width), UInt32(size.height)) }
  }
  override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); resized() }
  override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resized() }
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); resized(); screenChanged() }

  /// Ghostty draws in step with the screen.
  func screenChanged() {
    let id = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    if let surface, let id { ghostty_surface_set_display_id(surface, id.uint32Value) }
  }

  override var acceptsFirstResponder: Bool { true }
  /// The first click after switching apps acts too.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func becomeFirstResponder() -> Bool { focused = true; updateFocus(); return true }
  override func resignFirstResponder() -> Bool { focused = false; updateFocus(); return true }
  func updateFocus() {
    if let surface { ghostty_surface_set_focus(surface, focused && window?.isKeyWindow == true) }
  }

  // MARK: keys

  private func key(_ e: NSEvent, _ action: ghostty_input_action_e, _ translated: NSEvent.ModifierFlags? = nil) -> ghostty_input_key_s {
    var k = ghostty_input_key_s()
    k.action = action
    k.keycode = UInt32(e.keyCode)
    k.mods = mods(e.modifierFlags)
    k.consumed_mods = mods((translated ?? e.modifierFlags).subtracting([.control, .command]))
    if e.type == .keyDown || e.type == .keyUp { k.unshifted_codepoint = e.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0 }
    return k
  }

  /// Text without control characters and AppKit's function key codes: Ghostty
  /// encodes those itself.
  private func text(_ e: NSEvent) -> String? {
    guard let c = e.characters else { return nil }
    if c.unicodeScalars.count == 1, let s = c.unicodeScalars.first {
      if s.value < 0x20 { return e.characters(byApplyingModifiers: e.modifierFlags.subtracting(.control)) }
      if (0xF700...0xF8FF).contains(s.value) { return nil }
    }
    return c
  }

  @discardableResult private func send(_ key: ghostty_input_key_s, _ text: String? = nil) -> Bool {
    guard let surface else { return false }
    guard let text, let first = text.utf8.first, first >= 0x20 else { return ghostty_surface_key(surface, key) }
    var k = key
    return text.withCString { k.text = $0; return ghostty_surface_key(surface, k) }
  }

  private func commit(_ text: String) {
    var k = ghostty_input_key_s()
    k.action = GHOSTTY_ACTION_PRESS
    send(k, text)
  }

  private func isControl(_ text: String?) -> Bool {
    guard let s = text?.unicodeScalars, s.count == 1 else { return false }
    return s.first!.value < 0x20
  }

  override func keyDown(with e: NSEvent) {
    guard let surface else { return }
    // Option may be Alt for Ghostty, and then must not compose characters.
    let translation = ghostty_surface_key_translation_mods(surface, mods(e.modifierFlags)).rawValue
    var flags = e.modifierFlags
    for (flag, mod) in modifierPairs { if translation & mod.rawValue != 0 { flags.insert(flag) } else { flags.remove(flag) } }
    // The same event object when nothing changed: Korean input depends on it.
    let event = flags == e.modifierFlags ? e : NSEvent.keyEvent(
      with: e.type, location: e.locationInWindow, modifierFlags: flags, timestamp: e.timestamp, windowNumber: e.windowNumber, context: nil,
      characters: e.characters(byApplyingModifiers: flags) ?? "", charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "",
      isARepeat: e.isARepeat, keyCode: e.keyCode) ?? e
    let action = e.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

    typed = []
    defer { typed = nil }
    let wasMarked = !marked.isEmpty
    let layout = wasMarked ? nil : keyboardLayout
    lastCommandKey = nil
    interpretKeyEvents([event])
    // The key switched the input method.
    if !wasMarked && layout != keyboardLayout { return }
    syncMarked(clear: wasMarked)

    let composing = !marked.isEmpty || wasMarked
    let given = (typed ?? []).filter { !(composing && isControl($0)) }
    if wasMarked, typed?.isEmpty == false {
      given.forEach(commit)
      // Arrows that ended the composition still move the cursor.
      let moves = [124, 125, 126].contains(e.keyCode) || e.keyCode == 123 && !e.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])
      if moves { send(key(e, action, flags)) }
    } else if typed?.isEmpty == false {
      for t in given { send(key(e, action, flags), t) }
    } else if !(composing && isControl(e.characters)) {
      var k = key(e, action, flags)
      k.composing = composing
      send(k, text(event))
    }
  }

  override func keyUp(with e: NSEvent) { send(key(e, GHOSTTY_ACTION_RELEASE)) }

  override func flagsChanged(with e: NSEvent) {
    updateLink(e.modifierFlags)
    let sides: [UInt16: (NSEvent.ModifierFlags, Int32)] = [
      0x39: (.capsLock, 0), 0x38: (.shift, 0), 0x3C: (.shift, NX_DEVICERSHIFTKEYMASK), 0x3B: (.control, 0), 0x3E: (.control, NX_DEVICERCTLKEYMASK),
      0x3A: (.option, 0), 0x3D: (.option, NX_DEVICERALTKEYMASK), 0x37: (.command, 0), 0x36: (.command, NX_DEVICERCMDKEYMASK),
    ]
    guard marked.isEmpty, let (flag, side) = sides[e.keyCode] else { return }
    // The other side may still be held when this one is let go.
    let down = e.modifierFlags.contains(flag) && (side == 0 || Int32(truncatingIfNeeded: e.modifierFlags.rawValue) & side != 0)
    send(key(e, down ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE))
  }

  /// Keys with Cmd or Ctrl come here first. The window passes on the ones for
  /// the menu and VS Code before.
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    guard e.type == .keyDown, focused, let surface else { return false }
    let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
    if flags == .command || flags == [.command, .shift] && e.keyCode == 24 {
      switch e.keyCode {
      case 24: zoom(1); return true
      case 27: zoom(-1); return true
      case 29: zoom(0); return true
      default: break
      }
    }
    var k = key(e, GHOSTTY_ACTION_PRESS)
    var bindingFlags = ghostty_binding_flags_e(0)
    let bound = (e.characters ?? "").withCString { k.text = $0; return ghostty_surface_key_is_binding(surface, k, &bindingFlags) }
    if bound { keyDown(with: e); return true }

    var characters = e.characters ?? ""
    switch e.charactersIgnoringModifiers {
    case "\r": // otherwise opens a context menu
      if !flags.contains(.control) { return false }
      characters = "\r"
    case "/": // otherwise beeps; terminals send Ctrl+/ as Ctrl+_
      if flags != .control { return false }
      characters = "_"
    default:
      if e.timestamp == 0 || flags.isDisjoint(with: [.command, .control]) { lastCommandKey = nil; return false }
      // The second time round nobody else wanted it (see doCommand).
      if lastCommandKey != e.timestamp { lastCommandKey = e.timestamp; return false }
      lastCommandKey = nil
    }
    if let event = NSEvent.keyEvent(with: .keyDown, location: e.locationInWindow, modifierFlags: e.modifierFlags, timestamp: e.timestamp, windowNumber: e.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: e.isARepeat, keyCode: e.keyCode) {
      keyDown(with: event)
    }
    return true
  }

  /// AppKit's name for a key such as Cmd+Period: send the key itself instead.
  override func doCommand(by selector: Selector) {
    if let last = lastCommandKey, let event = NSApp.currentEvent, last == event.timestamp { NSApp.sendEvent(event) }
  }

  /// Steps from the configured font size are remembered.
  private func zoom(_ step: Int) {
    let old = UserDefaults.standard.integer(forKey: "fontSteps")
    let new = step == 0 ? 0 : max(-7, min(27, old + step))
    UserDefaults.standard.set(new, forKey: "fontSteps")
    if step == 0 { action("reset_font_size") } else if new != old { action("\(step > 0 ? "increase" : "decrease")_font_size:1") }
  }

  // MARK: input methods

  private func string(_ s: Any) -> String { (s as? NSAttributedString)?.string ?? s as? String ?? "" }
  private func syncMarked(clear: Bool = true) {
    guard let surface else { return }
    if !marked.isEmpty { ghostty_surface_preedit(surface, marked, UInt(marked.utf8.count)) } else if clear { ghostty_surface_preedit(surface, nil, 0) }
  }
  func insertText(_ s: Any, replacementRange: NSRange) {
    let text = string(s)
    unmarkText()
    if typed != nil { typed!.append(text) } else if !text.isEmpty { commit(text) }
  }
  func setMarkedText(_ s: Any, selectedRange: NSRange, replacementRange: NSRange) {
    marked = string(s)
    if typed == nil { syncMarked() }
  }
  func unmarkText() { if !marked.isEmpty { marked = ""; syncMarked() } }
  func hasMarkedText() -> Bool { !marked.isEmpty }
  func markedRange() -> NSRange { marked.isEmpty ? NSRange() : NSRange(location: 0, length: marked.utf16.count) }
  func selectedRange() -> NSRange { NSRange() }
  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
  func characterIndex(for point: NSPoint) -> Int { 0 }
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let surface, let window else { return .zero }
    var x = 0.0, y = 0.0, width = 0.0, height = 0.0
    ghostty_surface_ime_point(surface, &x, &y, &width, &height)
    return window.convertToScreen(convert(NSRect(x: x, y: bounds.height - y, width: range.length == 0 ? 0 : width, height: height), to: nil))
  }

  // MARK: mouse

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .inVisibleRect, .activeAlways], owner: self))
  }

  private func position(_ e: NSEvent) {
    guard let surface else { return }
    let p = convert(e.locationInWindow, from: nil)
    ghostty_surface_mouse_pos(surface, p.x, bounds.height - p.y, mods(e.modifierFlags))
  }
  @discardableResult private func button(_ e: NSEvent, _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e) -> Bool {
    guard let surface else { return false }
    position(e)
    return ghostty_surface_mouse_button(surface, state, button, mods(e.modifierFlags))
  }

  /// The press opened a link, so the program gets no release either.
  private var linkClicked = false
  override func mouseDown(with e: NSEvent) {
    // herdr takes the mouse, so Ghostty never looks for links itself.
    if e.modifierFlags.contains(.command), let link = link(at: convert(e.locationInWindow, from: nil)) {
      linkClicked = true
      core.openLink(link)
      return
    }
    button(e, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
  }
  override func mouseUp(with e: NSEvent) {
    if linkClicked { linkClicked = false; return }
    button(e, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT)
  }
  override func rightMouseDown(with e: NSEvent) { if !button(e, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT) { super.rightMouseDown(with: e) } }
  override func rightMouseUp(with e: NSEvent) { if !button(e, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT) { super.rightMouseUp(with: e) } }
  override func otherMouseDown(with e: NSEvent) { button(e, GHOSTTY_MOUSE_PRESS, otherButton(e)) }
  override func otherMouseUp(with e: NSEvent) { button(e, GHOSTTY_MOUSE_RELEASE, otherButton(e)) }
  override func mouseEntered(with e: NSEvent) { position(e) }
  override func mouseMoved(with e: NSEvent) { position(e); updateLink(e.modifierFlags) }
  override func mouseDragged(with e: NSEvent) { if !linkClicked { position(e) } }
  override func rightMouseDragged(with e: NSEvent) { position(e) }
  override func otherMouseDragged(with e: NSEvent) { position(e) }
  override func mouseExited(with e: NSEvent) {
    if let surface, NSEvent.pressedMouseButtons == 0 { ghostty_surface_mouse_pos(surface, -1, -1, mods(e.modifierFlags)) }
  }
  override func scrollWheel(with e: NSEvent) {
    guard let surface else { return }
    let precise = e.hasPreciseScrollingDeltas, speed = precise ? 2.0 : 1.0
    let momentum: Int32 = switch e.momentumPhase {
    case .began: 1
    case .stationary: 2
    case .changed: 3
    case .ended: 4
    case .cancelled: 5
    case .mayBegin: 6
    default: 0
    }
    ghostty_surface_mouse_scroll(surface, e.scrollingDeltaX * speed, e.scrollingDeltaY * speed, (precise ? 1 : 0) | momentum << 1)
  }

  override func cursorUpdate(with e: NSEvent) { (overLink ? .pointingHand : cursor).set() }
  private func setCursor(_ shape: ghostty_action_mouse_shape_e) {
    cursor = switch shape {
    case GHOSTTY_MOUSE_SHAPE_TEXT: .iBeam
    case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
    case GHOSTTY_MOUSE_SHAPE_GRAB: .openHand
    case GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand
    case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
    case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: .operationNotAllowed
    case GHOSTTY_MOUSE_SHAPE_COL_RESIZE, GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_E_RESIZE, GHOSTTY_MOUSE_SHAPE_W_RESIZE: .resizeLeftRight
    case GHOSTTY_MOUSE_SHAPE_ROW_RESIZE, GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_N_RESIZE, GHOSTTY_MOUSE_SHAPE_S_RESIZE: .resizeUpDown
    default: .arrow
    }
    if mouseInside { (overLink ? .pointingHand : cursor).set() }
  }
  private var mouseInside: Bool {
    guard let window, window.isKeyWindow else { return false }
    return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
  }

  // MARK: links

  /// With Cmd held, the hand cursor shows over a link.
  private func updateLink(_ flags: NSEvent.ModifierFlags) {
    let over = flags.contains(.command) && mouseInside && link(at: convert(window!.mouseLocationOutsideOfEventStream, from: nil)) != nil
    if over != overLink { overLink = over; (over ? .pointingHand : cursor).set() }
  }

  /// The column and row at a point, from the size of a cell and Ghostty's
  /// padding around the text.
  private func cell(at p: NSPoint) -> (x: Int, y: Int, size: ghostty_surface_size_s)? {
    guard let surface, let window else { return nil }
    let s = ghostty_surface_size(surface)
    guard s.cell_width_px > 0, s.cell_height_px > 0 else { return nil }
    let scale = window.backingScaleFactor
    let x = Int(((p.x - padding.x) * scale / Double(s.cell_width_px)).rounded(.down))
    let y = Int(((bounds.height - p.y - padding.y) * scale / Double(s.cell_height_px)).rounded(.down))
    return (x, y, s)
  }
  var padding = NSPoint(x: 2, y: 2)

  func link(at p: NSPoint) -> String? {
    guard let c = cell(at: p) else { return nil }
    let columns = Int(c.size.columns)
    return Core.link(columns: columns, rows: Int(c.size.rows), x: c.x, y: c.y) { self.row($0, columns) }
  }

  func read(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> String {
    func point(_ x: Int, _ y: Int) -> ghostty_point_s {
      ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: UInt32(x), y: UInt32(y))
    }
    var t = ghostty_text_s()
    guard let surface, ghostty_surface_read_text(surface, ghostty_selection_s(top_left: point(x0, y0), bottom_right: point(x1, y1), rectangle: false), &t) else { return "" }
    defer { ghostty_surface_free_text(surface, &t) }
    return String(cString: t.text)
  }

  /// The first character of each cell. Ghostty gives a row's text, which has
  /// one character per cell unless some are wide or combined.
  private func row(_ y: Int, _ columns: Int) -> [UInt32] {
    let line = read(0, y, columns - 1, y).unicodeScalars.map(\.value)
    if line.count <= columns, line.allSatisfy({ $0 < 0x300 || (0x2500...0x259f).contains($0) }) { return line }
    return (0..<columns).map { read($0, y, $0, y).unicodeScalars.first?.value ?? 32 }
  }

  // MARK: clipboard and drops

  @objc func copy(_ sender: Any?) { action("copy_to_clipboard") }
  @objc func paste(_ sender: Any?) { action("paste_from_clipboard") }
  @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.action != #selector(copy(_:)) || surface.map { ghostty_surface_has_selection($0) } == true
  }

  func paste(text: String) {
    if let surface { ghostty_surface_paste_text(surface, text, UInt(text.utf8.count)) }
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    drop(sender.draggingPasteboard, fromVSCode: sender.draggingSource != nil)
  }

  /// Files become paths for the focused pane.
  func drop(_ pasteboard: NSPasteboard, fromVSCode: Bool) -> Bool {
    let files = fromVSCode ? [] : (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
    let pastes = core.drop(resources: fromVSCode ? app.codeViews.dragged : nil, text: pasteboard.string(forType: .string), files: files)
    if pastes.isEmpty { return false }
    window?.makeFirstResponder(self)
    pastes.forEach(paste(text:))
    return true
  }

  // MARK: appearance

  /// Whether what herdr drew is mostly dark, from a grid of the last frame's
  /// pixels; nil when there is no new frame.
  private var lastSeed: UInt32 = 0
  func looksDark() -> Bool? {
    guard let contents = layer?.contents, CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID() else { return nil }
    let frame = unsafeBitCast(contents as AnyObject, to: IOSurfaceRef.self)
    let seed = IOSurfaceGetSeed(frame) &+ UInt32(truncatingIfNeeded: IOSurfaceGetID(frame) &* 7919)
    if seed == lastSeed { return nil }
    guard IOSurfaceGetBytesPerElement(frame) == 4, IOSurfaceLock(frame, .readOnly, nil) == 0 else { return nil }
    defer { IOSurfaceUnlock(frame, .readOnly, nil) }
    lastSeed = seed
    let base = IOSurfaceGetBaseAddress(frame), stride = IOSurfaceGetBytesPerRow(frame)
    let width = IOSurfaceGetWidth(frame), height = IOSurfaceGetHeight(frame)
    var dark = 0
    for j in 0..<32 {
      for i in 0..<32 {
        let p = base.advanced(by: (height * (2 * j + 1) / 64) * stride + (width * (2 * i + 1) / 64) * 4).assumingMemoryBound(to: UInt8.self)
        if 0.114 * Double(p[0]) + 0.587 * Double(p[1]) + 0.299 * Double(p[2]) < 128 { dark += 1 }
      }
    }
    return dark >= 512
  }
}
