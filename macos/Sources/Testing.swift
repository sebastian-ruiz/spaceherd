// Only in test builds (./build.sh test): takes commands as JSON on localhost,
// so test/ can drive the app without taking the focus or the clipboard.
#if TESTING
import AppKit
import CoreImage
import GhosttyKit
import WebKit

var testLog: [String] = []

private func flags(_ names: Any?) -> NSEvent.ModifierFlags {
  let all: [String: NSEvent.ModifierFlags] = ["cmd": .command, "shift": .shift, "alt": .option, "ctrl": .control]
  return NSEvent.ModifierFlags((names as? [String] ?? []).compactMap { all[$0] })
}

private func handle(_ r: [String: Any], _ done: @escaping (Any) -> Void) {
  let window = app.window!, now = ProcessInfo.processInfo.systemUptime
  guard let terminal = app.terminal, let surface = terminal.surface else { return done("no terminal") }
  switch r["op"] as? String {
  case "text":
    let s = ghostty_surface_size(surface)
    done((0..<Int(s.rows)).map { terminal.read(0, $0, Int(s.columns) - 1, $0) }.joined(separator: "\n"))
  case "size":
    let s = ghostty_surface_size(surface)
    done("\(s.columns)x\(s.rows) cell \(s.cell_width_px)x\(s.cell_height_px)")
  case "state":
    done([
      "title": window.title, "open": app.split.showsRight, "ratio": app.split.ratio, "width": app.split.bounds.width, "views": app.codeViews.keys, "message": app.codeViews.shownMessage ?? "",
      "active": app.codeViews.active?.url?.absoluteString ?? "", "focus": window.firstResponder is TerminalView ? "herdr" : app.codeViews.hasFocus ? "vscode" : "\(String(describing: window.firstResponder))",
      "exited": terminal.subviews.contains { $0 is NSTextField }, "badge": NSApp.dockTile.badgeLabel ?? "", "appearance": window.appearance?.name.rawValue ?? "", "dragged": app.codeViews.dragged ?? "",
    ] as [String: Any])
  case "key":
    let f = flags(r["mods"]), ch = r["ch"] as! String
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: f, timestamp: now, windowNumber: window.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: r["raw"] as? String ?? ch, isARepeat: false, keyCode: UInt16(r["code"] as! Int))!
      // As NSApplication does.
      if type == .keyUp || f.isDisjoint(with: [.command, .control]) || !window.performKeyEquivalent(with: e) { window.sendEvent(e) }
    }
    done("ok")
  case "commit": terminal.insertText(r["s"] as! String, replacementRange: NSRange()); done("ok")
  case "mouse":
    // At a cell of the terminal, or a point of the window from its top left.
    let s = ghostty_surface_size(surface), scale = window.backingScaleFactor
    func at(_ c: [Double]) -> NSPoint {
      if r["window"] != nil { return NSPoint(x: c[0], y: app.split.bounds.height - c[1]) }
      let x: Double = (c[0] + 0.5) * Double(s.cell_width_px) / scale + terminal.padding.x
      let y: Double = (c[1] + 0.5) * Double(s.cell_height_px) / scale + terminal.padding.y
      return NSPoint(x: x, y: terminal.bounds.height - y)
    }
    func send(_ type: NSEvent.EventType, _ p: NSPoint) {
      window.sendEvent(NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags(r["mods"]), timestamp: now, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }
    let from = at(r["from"] as! [Double]), to = (r["to"] as? [Double]).map(at) ?? from
    let right = r["right"] as? Bool ?? false
    send(right ? .rightMouseDown : .leftMouseDown, from)
    if to != from { for i in 1...4 { send(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * Double(i) / 4, y: from.y + (to.y - from.y) * Double(i) / 4)) } }
    send(right ? .rightMouseUp : .leftMouseUp, to)
    done("ok")
  case "scroll": ghostty_surface_mouse_scroll(surface, 0, r["y"] as! Double, 0); done("ok")
  case "link":
    let start = DispatchTime.now(), s = ghostty_surface_size(surface), scale = window.backingScaleFactor
    let x: Double = (Double(r["x"] as! Int) + 0.5) * Double(s.cell_width_px) / scale + terminal.padding.x
    let y: Double = (Double(r["y"] as! Int) + 0.5) * Double(s.cell_height_px) / scale + terminal.padding.y
    let link = terminal.link(at: NSPoint(x: x, y: terminal.bounds.height - y)) ?? ""
    done([link, "\((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1000) us"])
  case "drop":
    let board = NSPasteboard(name: .init("spaceherd-test-drop"))
    board.clearContents()
    if let files = r["files"] as? [String] { board.writeObjects(files.map { URL(fileURLWithPath: $0) as NSURL }) }
    if let text = r["text"] as? String { board.setString(text, forType: .string) }
    done(terminal.drop(board, fromVSCode: r["vscode"] as? Bool ?? false))
  case "drag_target": // what AppKit would give a file dragged to this part of the window's width
    let types: NSSet = [NSPasteboard.PasteboardType.fileURL.rawValue], root = window.contentView!.superview!
    var point = NSPoint(x: root.bounds.width * (r["x"] as! Double), y: root.bounds.height / 2)
    let find = NSSelectorFromString("_hitTest:dragTypes:")
    typealias Find = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSPoint>, NSSet) -> NSView?
    let view = unsafeBitCast(root.method(for: find), to: Find.self)(root, find, &point, types)
    done(view === terminal ? "herdr" : app.codeViews.keys.first { app.codeViews.view($0) === view } ?? "\(view.map { "\($0)" } ?? "nothing")")
  case "menu":
    for m in NSApp.mainMenu!.items.compactMap(\.submenu) {
      m.update()
      let i = m.indexOfItem(withTitle: r["title"] as! String)
      if i >= 0 { let on = m.items[i].state == .on, enabled = m.items[i].isEnabled; if r["look"] == nil { m.performActionForItem(at: i) }; return done("on=\(on) enabled=\(enabled)") }
    }
    done("no such item")
  case "js":
    guard let page = (r["key"] as? String).map({ app.codeViews.view($0) }) ?? app.codeViews.active else { return done("no view") }
    page.callAsyncJavaScript(r["code"] as! String, arguments: [:], in: nil, in: .page) { result in
      switch result {
      case .success(let v): done(v is NSNull ? "null" : v)
      case .failure(let e): done("ERR \((e as NSError).userInfo)")
      }
    }
  case "snap": // the terminal's own frame, or VS Code's page: works behind other windows
    let file = URL(fileURLWithPath: r["file"] as! String)
    func save(_ image: CGImage?) { try? image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }?.write(to: file); done(image != nil) }
    if r["what"] as? String == "vscode" { app.codeViews.active?.takeSnapshot(with: nil) { i, _ in save(i?.cgImage(forProposedRect: nil, context: nil, hints: nil)) }; return }
    ghostty_surface_draw(surface)
    guard let c = terminal.layer?.contents, CFGetTypeID(c as CFTypeRef) == IOSurfaceGetTypeID() else { return done("no frame") }
    let image = CIImage(ioSurface: unsafeBitCast(c as AnyObject, to: IOSurfaceRef.self))
    save(CIContext().createCGImage(image, from: image.extent))
  case "dark": ghostty_surface_draw(surface); done(terminal.looksDark().map { $0 ? "dark" : "light" } ?? "no new frame")
  case "resize": window.setContentSize(NSSize(width: r["w"] as! Double, height: r["h"] as! Double)); done("ok")
  case "clip": if let s = r["s"] as? String { clipboard.clearContents(); clipboard.setString(s, forType: .string) }; done(clipboard.string(forType: .string) ?? "")
  case "idle": app.codeViews.closeIdle(before: Date().addingTimeInterval(1)); done("ok")
  case "clicked": app.clickedNotification(machine: r["machine"] as? String, workspace: r["workspace"] as? String); done("ok")
  case "log": let l = testLog; testLog = []; done(l)
  case "quit": done("ok"); RunLoop.main.perform { NSApp.terminate(nil) } // not in a dispatch block: quitting waits for others
  default: done("unknown op")
  }
}

func startTestServer() {
  Thread.detachNewThread {
    let s = socket(AF_INET, SOCK_STREAM, 0)
    var one: Int32 = 1
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, 4)
    var a = sockaddr_in()
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = UInt16(environment["TEST_PORT"] ?? "47993")!.bigEndian
    a.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, 16) } }
    precondition(bound == 0, "the test port is taken")
    _ = fcntl(s, F_SETFD, FD_CLOEXEC)
    listen(s, 8)
    while true {
      let c = accept(s, nil, nil)
      _ = fcntl(c, F_SETFD, FD_CLOEXEC)
      var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
      while true { let n = read(c, &buffer, buffer.count); if n < 0, errno == EINTR { continue }; if n <= 0 { break }; data.append(buffer, count: n) }
      let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
      DispatchQueue.main.async {
        handle(request) { value in
          let out = (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)) ?? Data("\"\(value)\"".utf8)
          _ = out.withUnsafeBytes { write(c, $0.baseAddress, out.count) }
          // A program started just before the flag was set holds a copy.
          shutdown(c, SHUT_WR)
          close(c)
        }
      }
    }
  }
}
#endif
