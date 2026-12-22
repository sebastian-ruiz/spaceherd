// Throwaway harness: WKWebView windows driven over a localhost socket.
import AppKit
import WebKit

final class KeyWindow: NSWindow {   // acts focused without taking the user's focus
  override var isKeyWindow: Bool { true }
  override var isMainWindow: Bool { true }
  override var canBecomeKey: Bool { true }
}
final class Delegate: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
  func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) { log.append("[\(m.frameInfo.securityOrigin.protocol)://\(m.frameInfo.securityOrigin.host.suffix(30))] \(m.body)") }
  var log: [String] = []
  func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    log.append("open \(a.request.url?.absoluteString ?? "")"); return nil }
  func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if let s = a.request.url?.scheme, !["http","https","about","blob","data"].contains(s) { log.append("scheme \(a.request.url!)"); return decisionHandler(.cancel) }
    decisionHandler(.allow) }
  func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { log.append("confirm \(m)"); completionHandler(true) }
  func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) { log.append("alert \(m)"); completionHandler() }
  func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { log.append("fail \(e)") }
  func webViewWebContentProcessDidTerminate(_ w: WKWebView) { log.append("content process died") }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let del = Delegate()
let win = KeyWindow(contentRect: NSRect(x: 80, y: 80, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
win.title = "spaceherd WebKit test"
var views: [String: WKWebView] = [:]
var cur: WKWebView!
func make(_ key: String) -> WKWebView {
  let c = WKWebViewConfiguration()
  // One persistent store per machine, as the app would have.
  c.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "5DCA0E2C-0000-4000-8000-0000000000AA")!)
  c.applicationNameForUserAgent = "Version/18.6 Safari/605.1.15"
  c.preferences.setValue(true, forKey: "developerExtrasEnabled")
  c.userContentController.add(del, name: "t")
  c.userContentController.addUserScript(WKUserScript(source: """
    if (window !== top) { const p = m => webkit.messageHandlers.t.postMessage(String(m).slice(0, 400));
      p('frame ' + location.pathname + ' sw=' + ('serviceWorker' in navigator) + ' secure=' + isSecureContext);
      addEventListener('error', e => p('error ' + e.message)); addEventListener('unhandledrejection', e => p('reject ' + e.reason));
      for (const k of ['error', 'warn']) { const o = console[k]; console[k] = (...a) => { p(k + ' ' + a.join(' ')); o.apply(console, a) } } }
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
  if let f = ProcessInfo.processInfo.environment["ANCHOR"] { c.userContentController.addUserScript(WKUserScript(source: try! String(contentsOfFile: f, encoding: .utf8), injectionTime: .atDocumentStart, forMainFrameOnly: true)) }
  let v = WKWebView(frame: win.contentView!.bounds, configuration: c)
  v.autoresizingMask = [.width, .height]; if ProcessInfo.processInfo.environment["NOOCC"] != nil { let s = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:"); typealias F = @convention(c) (AnyObject, Selector, Bool) -> Void; unsafeBitCast(v.method(for: s), to: F.self)(v, s, false) }; v.uiDelegate = del; v.navigationDelegate = del
  win.contentView!.addSubview(v); views[key] = v; return v
}
func show(_ key: String) { cur = views[key] ?? make(key); for v in views.values { v.isHidden = v !== cur }; win.makeFirstResponder(cur) }
func flags(_ m: [String]) -> NSEvent.ModifierFlags {
  var f: NSEvent.ModifierFlags = []
  for x in m { switch x { case "cmd": f.insert(.command); case "shift": f.insert(.shift); case "alt": f.insert(.option); default: f.insert(.control) } }
  return f }
func handle(_ r: [String: Any], _ done: @escaping (Any) -> Void) {
  let now = ProcessInfo.processInfo.systemUptime
  switch r["op"] as! String {
  case "show": show(r["key"] as! String); if let u = r["url"] as? String { cur.load(URLRequest(url: URL(string: u)!)) }; done("ok")
  case "js": cur.callAsyncJavaScript(r["code"] as! String, arguments: [:], in: nil, in: .page) { res in
      switch res { case .success(let v): done(v is NSNull ? "null" : "\(v)"); case .failure(let e): done("ERR \((e as NSError).userInfo)") } }
  case "snap": cur.takeSnapshot(with: nil) { img, e in
      guard let t = img?.tiffRepresentation, let b = NSBitmapImageRep(data: t), let p = b.representation(using: .png, properties: [:]) else { return done("ERR \(String(describing: e))") }
      try! p.write(to: URL(fileURLWithPath: r["file"] as! String)); done("ok") }
  case "key":
    let ch = r["ch"] as! String, code = UInt16(r["code"] as! Int), f = flags(r["mods"] as? [String] ?? [])
    var handled = false
    for t in [NSEvent.EventType.keyDown, .keyUp] {
      let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: f, timestamp: now, windowNumber: win.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!
      if t == .keyDown && f.contains(.command) { handled = win.performKeyEquivalent(with: e); if !handled { win.sendEvent(e) } } else { win.sendEvent(e) }
    }
    done("equivalent handled=\(handled)")
  case "click":
    let p = NSPoint(x: r["x"] as! Double, y: Double(cur.bounds.height) - (r["y"] as! Double)), right = r["right"] as? Bool ?? false
    let n = r["count"] as? Int ?? 1
    for i in 1...n { for t in (right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]) {
      win.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: now, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: i, pressure: 1)!) } }
    done("ok")
  case "action": done("\(NSApp.sendAction(Selector(r["sel"] as! String), to: cur, from: nil))")
  case "close": let k = r["key"] as! String; if let v = views.removeValue(forKey: k) {
      if r["unload"] as? Bool ?? false { v.load(URLRequest(url: URL(string: "about:blank")!)); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { v.removeFromSuperview() } } else { v.removeFromSuperview() } }
    done("ok")
  case "log": let l = del.log; del.log = []; done(l)
  case "quit": done("ok"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
  default: done("?")
  }
}
Thread.detachNewThread {
  let s = socket(AF_INET, SOCK_STREAM, 0); var one: Int32 = 1
  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, 4)
  var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(47991).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
  withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in precondition(bind(s, p, 16) == 0) } }
  listen(s, 8)
  while true {
    let c = accept(s, nil, nil); var d = Data(); var buf = [UInt8](repeating: 0, count: 65536)
    while true { let n = read(c, &buf, 65536); if n <= 0 { break }; d.append(buf, count: n) }
    guard let r = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { close(c); continue }
    DispatchQueue.main.async { handle(r) { v in let o = Array("\(v)\n".utf8); _ = write(c, o, o.count); close(c) } }
  }
}
if ProcessInfo.processInfo.environment["FRONT"] != nil { win.level = .floating; win.orderFrontRegardless() } else { win.orderBack(nil) }
app.run()
