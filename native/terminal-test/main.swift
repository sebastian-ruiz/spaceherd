// Throwaway harness: herdr in a libghostty surface, driven over a localhost socket.
// Input handling adapted from Ghostty's macOS app (MIT).
import AppKit
import Carbon
import CoreImage
import IOSurface
import GhosttyKit

func gmods(_ f: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
  var m: UInt32 = 0
  if f.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }; if f.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
  if f.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }; if f.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
  if f.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
  return ghostty_input_mods_e(m) }
var kbd: String? { guard let s = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let p = TISGetInputSourceProperty(s, kTISPropertyInputSourceID) else { return nil }
  return unsafeBitCast(p, to: CFString.self) as String }
var logs: [String] = []
var ticks = 0

final class Term: NSView, NSTextInputClient {
  var surface: ghostty_surface_t!
  var marked = "", acc: [String]?
  override var acceptsFirstResponder: Bool { true }
  func start(_ app: ghostty_app_t, _ cmd: String) {
    var c = ghostty_surface_config_new()
    c.userdata = Unmanaged.passUnretained(self).toOpaque(); c.platform_tag = GHOSTTY_PLATFORM_MACOS
    c.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
    c.scale_factor = Double(window!.backingScaleFactor)
    surface = cmd.withCString { p in c.command = p; return ghostty_surface_new(app, &c) }
    precondition(surface != nil, "ghostty_surface_new failed"); resized() }
  func resized() { guard surface != nil, let w = window else { return }
    let s = w.backingScaleFactor; layer?.contentsScale = s; ghostty_surface_set_content_scale(surface, s, s)
    let b = convertToBacking(bounds).size; ghostty_surface_set_size(surface, UInt32(b.width), UInt32(b.height)) }
  override func setFrameSize(_ n: NSSize) { super.setFrameSize(n); resized() }
  override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resized() }

  func ev(_ e: NSEvent, _ a: ghostty_input_action_e, _ tm: NSEvent.ModifierFlags? = nil) -> ghostty_input_key_s {
    var k = ghostty_input_key_s(); k.action = a; k.keycode = UInt32(e.keyCode); k.mods = gmods(e.modifierFlags)
    k.consumed_mods = gmods((tm ?? e.modifierFlags).subtracting([.control, .command]))
    if e.type == .keyDown || e.type == .keyUp { k.unshifted_codepoint = e.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0 }
    return k }
  func chars(_ e: NSEvent) -> String? { guard let c = e.characters else { return nil }
    if c.count == 1, let s = c.unicodeScalars.first { if s.value < 0x20 { return e.characters(byApplyingModifiers: e.modifierFlags.subtracting(.control)) }; if (0xF700...0xF8FF).contains(s.value) { return nil } }
    return c }
  @discardableResult func send(_ k0: ghostty_input_key_s, _ t: String?) -> Bool { var k = k0
    if let t, let f = t.utf8.first, f >= 0x20 { return t.withCString { k.text = $0; return ghostty_surface_key(surface, k) } }
    return ghostty_surface_key(surface, k) }
  func commit(_ t: String) { var k = ghostty_input_key_s(); k.action = GHOSTTY_ACTION_PRESS; send(k, t) }
  override func keyDown(with e: NSEvent) {
    let g = ghostty_surface_key_translation_mods(surface, gmods(e.modifierFlags)).rawValue; var tm = e.modifierFlags
    for (f, m) in [(NSEvent.ModifierFlags.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL), (.option, GHOSTTY_MODS_ALT), (.command, GHOSTTY_MODS_SUPER)] { if g & m.rawValue != 0 { tm.insert(f) } else { tm.remove(f) } }
    let te = tm == e.modifierFlags ? e : (NSEvent.keyEvent(with: e.type, location: e.locationInWindow, modifierFlags: tm, timestamp: e.timestamp, windowNumber: e.windowNumber, context: nil, characters: e.characters(byApplyingModifiers: tm) ?? "", charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "", isARepeat: e.isARepeat, keyCode: e.keyCode) ?? e)
    let a = e.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
    acc = []; defer { acc = nil }
    let before = !marked.isEmpty, kb = before ? nil : kbd
    interpretKeyEvents([te])
    if !before && kb != kbd { return }
    preedit(before)
    let composing = !marked.isEmpty || before
    if before, let l = acc, !l.isEmpty { l.forEach(commit); return }
    if let l = acc, !l.isEmpty { for t in l { send(ev(e, a, tm), t) } }
    else { if composing, let s = e.characters?.unicodeScalars, s.count == 1, s.first!.value < 0x20 { return }
      var k = ev(e, a, tm); k.composing = composing; send(k, chars(te)) } }
  override func keyUp(with e: NSEvent) { send(ev(e, GHOSTTY_ACTION_RELEASE), nil) }
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    guard e.type == .keyDown else { return false }
    var k = ev(e, GHOSTTY_ACTION_PRESS); var fl = ghostty_binding_flags_e(0)
    let bound = (e.characters ?? "").withCString { p in k.text = p; return ghostty_surface_key_is_binding(surface, k, &fl) }
    if bound || (e.modifierFlags.contains(.control) && e.charactersIgnoringModifiers == "\r") { keyDown(with: e); return true }
    return false }
  override func doCommand(by s: Selector) {}
  func preedit(_ clear: Bool = true) { if !marked.isEmpty { ghostty_surface_preedit(surface, marked, UInt(marked.utf8.count)) } else if clear { ghostty_surface_preedit(surface, nil, 0) } }
  func insertText(_ s: Any, replacementRange: NSRange) { let t = (s as? NSAttributedString)?.string ?? s as! String; unmarkText(); if acc != nil { acc!.append(t) } else if !t.isEmpty { commit(t) } }
  func setMarkedText(_ s: Any, selectedRange: NSRange, replacementRange: NSRange) { marked = (s as? NSAttributedString)?.string ?? s as! String; if acc == nil { preedit() } }
  func unmarkText() { if !marked.isEmpty { marked = ""; preedit() } }
  func hasMarkedText() -> Bool { !marked.isEmpty }
  func markedRange() -> NSRange { marked.isEmpty ? NSRange() : NSRange(location: 0, length: marked.utf16.count) }
  func selectedRange() -> NSRange { NSRange() }
  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
  func attributedSubstring(forProposedRange r: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
  func characterIndex(for p: NSPoint) -> Int { 0 }
  func firstRect(forCharacterRange r: NSRange, actualRange: NSRangePointer?) -> NSRect {
    var x = 0.0, y = 0.0, w = 0.0, h = 0.0; ghostty_surface_ime_point(surface, &x, &y, &w, &h)
    return window!.convertToScreen(convert(NSRect(x: x, y: bounds.height - y, width: w, height: h), to: nil)) }

  func pos(_ e: NSEvent) { let p = convert(e.locationInWindow, from: nil); ghostty_surface_mouse_pos(surface, p.x, bounds.height - p.y, gmods(e.modifierFlags)) }
  override func mouseDown(with e: NSEvent) { pos(e); _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, gmods(e.modifierFlags)) }
  override func mouseUp(with e: NSEvent) { pos(e); _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, gmods(e.modifierFlags)) }
  override func rightMouseDown(with e: NSEvent) { pos(e); _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, gmods(e.modifierFlags)) }
  override func rightMouseUp(with e: NSEvent) { pos(e); _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, gmods(e.modifierFlags)) }
  override func mouseDragged(with e: NSEvent) { pos(e) }
  override func mouseMoved(with e: NSEvent) { pos(e) }
  override func scrollWheel(with e: NSEvent) { let p = e.hasPreciseScrollingDeltas; ghostty_surface_mouse_scroll(surface, e.scrollingDeltaX * (p ? 2 : 1), e.scrollingDeltaY * (p ? 2 : 1), p ? 1 : 0) }
  func text() -> String {
    var t = ghostty_text_s(); let sel = ghostty_selection_s(top_left: .init(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0), bottom_right: .init(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0), rectangle: false)
    guard ghostty_surface_read_text(surface, sel, &t) else { return "ERR" }; defer { ghostty_surface_free_text(surface, &t) }; return String(cString: t.text) }
}
final class KeyWindow: NSWindow { override var isKeyWindow: Bool { true }; override var isMainWindow: Bool { true }; override var canBecomeKey: Bool { true } }

precondition(ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == 0, "ghostty_init failed")
let env = ProcessInfo.processInfo.environment
let cfg = ghostty_config_new()!; ghostty_config_load_file(cfg, env["GTCONF"]!); ghostty_config_finalize(cfg)
for i in 0..<ghostty_config_diagnostics_count(cfg) { logs.append("config: " + String(cString: ghostty_config_get_diagnostic(cfg, i).message)) }
let nsapp = NSApplication.shared; nsapp.setActivationPolicy(.accessory)
var gapp: ghostty_app_t!
func term(_ u: UnsafeMutableRawPointer?) -> Term { Unmanaged<Term>.fromOpaque(u!).takeUnretainedValue() }
var clip = ""   // stand-in, so the user's real clipboard is never touched
var rt = ghostty_runtime_config_s(userdata: nil, supports_selection_clipboard: false,
  wakeup_cb: { _ in DispatchQueue.main.async { ticks += 1; if gapp != nil { ghostty_app_tick(gapp) } } },
  action_cb: { _, _, a in
    switch a.tag {
    case GHOSTTY_ACTION_SET_TITLE: logs.append("title " + String(cString: a.action.set_title.title))
    case GHOSTTY_ACTION_OPEN_URL: logs.append("open_url " + String(decoding: UnsafeRawBufferPointer(start: a.action.open_url.url, count: Int(a.action.open_url.len)), as: UTF8.self))
    case GHOSTTY_ACTION_DESKTOP_NOTIFICATION: logs.append("notify " + String(cString: a.action.desktop_notification.title) + " | " + String(cString: a.action.desktop_notification.body))
    case GHOSTTY_ACTION_MOUSE_SHAPE: logs.append("mouse_shape \(a.action.mouse_shape.rawValue)")
    case GHOSTTY_ACTION_RING_BELL: logs.append("bell")
    case GHOSTTY_ACTION_RENDERER_HEALTH: logs.append("renderer_health \(a.action.renderer_health.rawValue)")
    case GHOSTTY_ACTION_SHOW_CHILD_EXITED: logs.append("child_exited \(a.action.child_exited.exit_code)")
    default: return false }
    return true },
  read_clipboard_cb: { u, _, st, _, _, _ in let s = term(u).surface!
    clip.withCString { d in "text/plain".withCString { m in var c = ghostty_clipboard_content_s(mime: m, data: d, len: clip.utf8.count)
      withUnsafePointer(to: &c) { p in var r = ghostty_clipboard_complete_s(contents: p, contents_len: 1, available: nil, available_len: 0, confirmed: true, remember: false); ghostty_surface_complete_clipboard_request(s, &r, st) } } }
    return GHOSTTY_CLIPBOARD_READ_STARTED },
  confirm_read_clipboard_cb: { u, _, st, _ in ghostty_surface_deny_clipboard_request(term(u).surface, st) },
  write_clipboard_cb: { _, _, c, n, _ in if n > 0, let c { clip = String(decoding: UnsafeRawBufferPointer(start: c[0].data, count: c[0].len), as: UTF8.self); logs.append("clipboard \(clip.debugDescription)") } },
  close_surface_cb: { _, _ in logs.append("close_surface") })
gapp = ghostty_app_new(&rt, cfg); precondition(gapp != nil, "ghostty_app_new failed")
let win = KeyWindow(contentRect: NSRect(x: 80, y: 80, width: 1000, height: 640), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
win.title = "spaceherd terminal test"
let v = Term(frame: win.contentView!.bounds); v.autoresizingMask = [.width, .height]; win.contentView!.addSubview(v)
v.start(gapp, env["GTCMD"]!); win.makeFirstResponder(v); ghostty_app_set_focus(gapp, true); ghostty_surface_set_focus(v.surface, true)

func flags(_ m: [String]) -> NSEvent.ModifierFlags { var f: NSEvent.ModifierFlags = []; for x in m { switch x { case "cmd": f.insert(.command); case "shift": f.insert(.shift); case "alt": f.insert(.option); default: f.insert(.control) } }; return f }
func handle(_ r: [String: Any]) -> Any {
  let now = ProcessInfo.processInfo.systemUptime
  switch r["op"] as! String {
  case "text": return v.text()
  case "size": let s = ghostty_surface_size(v.surface); return "\(s.columns)x\(s.rows) cell \(s.cell_width_px)x\(s.cell_height_px)"
  case "snap": ghostty_surface_draw(v.surface)   // the drawn frame itself, so it works while the window is hidden
    guard let c = v.layer?.contents, CFGetTypeID(c as CFTypeRef) == IOSurfaceGetTypeID() else { return "ERR no surface \(String(describing: v.layer?.contents))" }
    let ci = CIImage(ioSurface: unsafeBitCast(c as AnyObject, to: IOSurfaceRef.self)); guard let i = CIContext().createCGImage(ci, from: ci.extent) else { return "ERR image" }
    try! NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: r["file"] as! String)); return "\(i.width)x\(i.height)"
  case "key": let f = flags(r["mods"] as? [String] ?? []); var h = false
    for t in [NSEvent.EventType.keyDown, .keyUp] { let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: f, timestamp: now, windowNumber: win.windowNumber, context: nil, characters: r["ch"] as! String, charactersIgnoringModifiers: r["raw"] as? String ?? r["ch"] as! String, isARepeat: false, keyCode: UInt16(r["code"] as! Int))!
      if t == .keyDown { h = v.performKeyEquivalent(with: e); if !h { v.keyDown(with: e) } } else { v.keyUp(with: e) } }
    return h
  case "commit": v.insertText(r["s"] as! String, replacementRange: NSRange()); return "ok"
  case "mark": v.setMarkedText(r["s"] as! String, selectedRange: NSRange(), replacementRange: NSRange()); return "ime \(v.firstRect(forCharacterRange: NSRange(), actualRange: nil))"
  case "mouse": let sz = ghostty_surface_size(v.surface), s = win.backingScaleFactor
    func at(_ k: String) -> NSPoint { let c = r[k] as! [Double]; let x: Double = (c[0] + 0.5) * Double(sz.cell_width_px) / Double(s) + 2; let dy: Double = (c[1] + 0.5) * Double(sz.cell_height_px) / Double(s) + 2; return NSPoint(x: x, y: Double(v.bounds.height) - dy) }
    let f = flags(r["mods"] as? [String] ?? []), right = r["right"] as? Bool ?? false
    func m(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: p, modifierFlags: f, timestamp: now, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
    v.mouseMoved(with: m(.mouseMoved, at("from")))
    if let y = r["scroll"] as? Double { ghostty_surface_mouse_scroll(v.surface, 0, y, 0); return "ok" }
    if r["hover"] != nil { return "ok" }
    if right { v.rightMouseDown(with: m(.rightMouseDown, at("from"))); v.rightMouseUp(with: m(.rightMouseUp, at("from"))) }
    else { v.mouseDown(with: m(.leftMouseDown, at("from"))); if r["to"] != nil { v.mouseDragged(with: m(.leftMouseDragged, at("to"))); v.mouseUp(with: m(.leftMouseUp, at("to"))) } else { v.mouseUp(with: m(.leftMouseUp, at("from"))) } }
    return "captured \(ghostty_surface_mouse_captured(v.surface))"
  case "action": let a = r["a"] as! String; return ghostty_surface_binding_action(v.surface, a, UInt(a.utf8.count))
  case "resize": win.setContentSize(NSSize(width: r["w"] as! Double, height: r["h"] as! Double)); return "ok"
  case "clip": if let s = r["s"] as? String { clip = s }; return clip
  case "ticks": return ticks
  case "log": let l = logs; logs = []; return l
  case "quit": DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { ghostty_surface_free(v.surface); exit(0) }; return "ok"
  default: return "?" }
}
Thread.detachNewThread {
  let s = socket(AF_INET, SOCK_STREAM, 0); var one: Int32 = 1; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, 4)
  var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(env["GTPORT"] ?? "47992")!.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
  withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in precondition(bind(s, p, 16) == 0) } }; listen(s, 8)
  while true { let c = accept(s, nil, nil); var d = Data(); var buf = [UInt8](repeating: 0, count: 65536)
    while true { let n = read(c, &buf, 65536); if n <= 0 { break }; d.append(buf, count: n) }
    guard let r = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { close(c); continue }
    DispatchQueue.main.async { let o = Array("\(handle(r))\n".utf8); _ = o.withUnsafeBytes { write(c, $0.baseAddress, o.count) }; close(c) } }
}
win.orderBack(nil)
nsapp.run()
