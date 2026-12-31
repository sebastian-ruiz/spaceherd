// VS Code: one web view per space, kept alive while hidden so switching back
// is instant. The least recently used ones are closed beyond maxLiveViews, and
// ones not shown for idleViewMinutes.
//
// A view's extension host runs on the machine's VS Code server, which keeps it
// for a while after an abrupt disconnect. Leaving the page, as closing a
// browser tab does, lets VS Code end it right away.
import AppKit
import CryptoKit
import WebKit

private func resource(_ name: String) -> String {
  guard let url = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "web"), let s = try? String(contentsOf: url, encoding: .utf8) else {
    log("missing \(name).js")
    return ""
  }
  return s
}

private let background = NSColor(red: 0x1f / 255, green: 0x1f / 255, blue: 0x1f / 255, alpha: 1)

/// The first click after switching apps acts too.
private final class Page: WKWebView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class CodeViews: NSView, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler, WKDownloadDelegate {
  private final class Entry {
    let key: String, machine: String, view: WKWebView
    /// Loaded again when the page fails or ends.
    var url: String
    var lastUsed = Date()
    var closing: [() -> Void]?
    var force = false
    /// On an empty page of VS Code's origin, to write the user settings.
    var preparing = false
    init(key: String, machine: String, url: String, view: WKWebView) { self.key = key; self.machine = machine; self.url = url; self.view = view }
  }

  private let core: Core
  private let maxLive: Int
  private var entries: [String: Entry] = [:]
  private var leaving: [Entry] = []
  private var activeKey: String?
  private let message = MessageView()
  /// The files VS Code put in the last drag (web/drag.js).
  private(set) var dragged: String?
  private let anchorScript = resource("anchor"), dragScript = resource("drag")
  private let settingsScript = resource("user-settings"), quickOpenScript = resource("quick-open"), closeScript = resource("close")

  init(core: Core) {
    self.core = core
    maxLive = core.int("maxLiveViews", 4)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = background.cgColor
    message.onLink = { core.messageLink($0) }
    add(message)
    message.show("Waiting for herdr…", nil, nil)
    let idle = core.config["idleViewMinutes"] as? Double ?? 30
    if idle > 0 {
      let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.closeIdle(before: Date().addingTimeInterval(-idle * 60)) }
      timer.tolerance = 30
      RunLoop.main.add(timer, forMode: .common)
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  private func add(_ view: NSView) {
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    addSubview(view)
  }

  var active: WKWebView? { activeKey.flatMap { entries[$0]?.view } }
  func view(_ key: String) -> WKWebView? { entries[key]?.view }
  var keys: [String] { entries.keys.sorted() }
  private func entry(_ view: WKWebView) -> Entry? { (Array(entries.values) + leaving).first { $0.view === view } }

  // MARK: views

  /// Cookies and VS Code's own state, kept per machine.
  private func store(_ machine: String) -> WKWebsiteDataStore {
    let name = "spaceherd\n\(environment["SPACEHERD_DIR"] ?? "")\n\(machine)"
    let b = Array(SHA256.hash(data: Data(name.utf8)))
    return WKWebsiteDataStore(forIdentifier: UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])))
  }

  private func create(_ machine: String) -> WKWebView {
    let c = WKWebViewConfiguration()
    c.websiteDataStore = store(machine)
    // VS Code looks for Safari in the user agent, to work around its quirks.
    c.applicationNameForUserAgent = "Version/18.6 Safari/605.1.15"
    // A page kept for going back can hold on to VS Code's storage, and then the
    // next one, for another folder, stays blank. There is no public setting.
    let pageCache = NSSelectorFromString("_setUsesPageCache:")
    if c.preferences.responds(to: pageCache) {
      unsafeBitCast(c.preferences.method(for: pageCache), to: (@convention(c) (AnyObject, Selector, Bool) -> Void).self)(c.preferences, pageCache, false)
    } else {
      log("WebKit has no page cache setting")
    }
    c.userContentController.add(self, name: "spaceherd")
    for script in [anchorScript, dragScript] {
      c.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    let view = Page(frame: bounds, configuration: c)
    view.uiDelegate = self
    view.navigationDelegate = self
    view.underPageBackgroundColor = background
    view.isInspectable = true
    #if TESTING
    // Keep drawing while the test's window is behind others.
    let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    unsafeBitCast(view.method(for: occlusion), to: (@convention(c) (AnyObject, Selector, Bool) -> Void).self)(view, occlusion, false)
    #endif
    add(view)
    return view
  }

  func show(key: String, machine: String, url: String) {
    guard let target = URL(string: url) else { return }
    if let e = entries[key], e.closing != nil || e.url != url { close(key, force: true) }
    let e = entries[key] ?? {
      let e = Entry(key: key, machine: machine, url: url, view: create(machine))
      entries[key] = e
      if core.section("vscodeUserSettings").isEmpty {
        e.view.load(URLRequest(url: target))
      } else {
        e.preparing = true
        e.view.loadHTMLString("", baseURL: target)
      }
      return e
    }()
    leaveActive()
    activeKey = key
    e.lastUsed = Date()
    bringForward(e.view)
    let others = entries.values.filter { $0.key != key && $0.closing == nil }.sorted { $0.lastUsed < $1.lastUsed }
    for old in others.prefix(max(0, others.count + 1 - maxLive)) { close(old.key) }
  }

  /// The space's folder changed in the view itself.
  func setURL(_ url: String, of key: String) { entries[key]?.url = url }

  func show(message text: String, detail: String?, button: (label: String, link: String)?) {
    message.show(text, detail, button)
    leaveActive()
    activeKey = nil
    bringForward(message)
  }

  /// No VS Code for this space: herdr has the window to itself.
  func hide() {
    leaveActive()
    activeKey = nil
    subviews.forEach(putAway)
  }

  private func bringForward(_ view: NSView) {
    let hadFocus = hasFocus
    view.frame = bounds
    view.isHidden = false
    for v in subviews where v !== view { putAway(v) }
    if hadFocus { window?.makeFirstResponder(view) }
  }

  /// Out of the window too: WebKit takes files dragged over a view even when
  /// it's hidden, so they went to the newest view instead of the one on screen.
  private func putAway(_ view: NSView) {
    view.isHidden = true
    view.frame.origin.x = 100_000
  }

  var hasFocus: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }

  /// Idle time counts from when a view was last on screen.
  private func leaveActive() { activeKey.flatMap { entries[$0] }?.lastUsed = Date() }

  func closeIdle(before: Date) {
    for e in entries.values where e.key != activeKey && e.lastUsed < before { close(e.key) }
  }

  /// Leaves the page, then drops the view. If VS Code objects (unsaved changes
  /// it can't back up) the view stays, unless forced.
  func close(_ key: String, force: Bool = false, done: @escaping () -> Void = {}) {
    guard let e = entries[key] else { return done() }
    e.force = e.force || force
    if force {
      // The key is free for a new view at once.
      entries[key] = nil
      leaving.append(e)
    }
    if e.closing != nil { e.closing!.append(done); return }
    e.closing = [done]
    e.view.callAsyncJavaScript(closeScript + "\nreturn prepareToClose();", arguments: [:], in: nil, in: .page) { [weak self] result in
      if case .success(let value) = result, value as? Bool == false, !e.force { self?.keep(e) } else { e.view.load(URLRequest(url: URL(string: "about:blank")!)) }
    }
    // Longer than close.js waits for unsaved text to be backed up.
    if force { DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.closed(e) } }
  }

  private func keep(_ e: Entry) {
    log("[\(e.key)] kept open: VS Code has unsaved changes")
    let done = e.closing
    e.closing = nil
    done?.forEach { $0() }
  }

  private func closed(_ e: Entry) {
    guard let done = e.closing else { return }
    e.closing = nil
    e.view.configuration.userContentController.removeAllScriptMessageHandlers()
    e.view.removeFromSuperview()
    leaving.removeAll { $0 === e }
    if entries[e.key] === e { entries[e.key] = nil; core.viewClosed(e.key) }
    done.forEach { $0() }
  }

  func closeAll(_ done: @escaping () -> Void) {
    let group = DispatchGroup()
    for key in keys { group.enter(); close(key, force: true) { group.leave() } }
    group.notify(queue: .main, execute: done)
  }

  func reload() { active?.reload() }

  func openInspector() {
    guard let inspector = active?.value(forKey: "_inspector") as? NSObject else { return }
    inspector.perform(NSSelectorFromString("show"))
  }

  // MARK: pages

  /// Opens "/path:line:column" once the space's VS Code is up. The first load
  /// can reload once for its settings, which ends the script: try again.
  func open(_ target: String, in key: String, until deadline: Date = Date().addingTimeInterval(30), done: @escaping (Bool) -> Void = { _ in }) {
    func again() {
      if Date() > deadline { return done(false) }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.open(target, in: key, until: deadline, done: done) }
    }
    guard let view = entries[key]?.view, !view.isLoading else { return again() }
    view.callAsyncJavaScript(quickOpenScript + "\nreturn quickOpen(target);", arguments: ["target": target], in: nil, in: .page) { result in
      switch result {
      case .success(let value): done(value as? Bool ?? false)
      case .failure: again()
      }
    }
  }

  func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
    guard let e = entry(view) else { return }
    if e.closing != nil {
      if view.url?.absoluteString == "about:blank" { closed(e) }
      return
    }
    if !e.preparing, let url = view.url?.absoluteString { core.viewMoved(e.key, from: e.url, to: url) }
    let settings = core.section("vscodeUserSettings")
    if settings.isEmpty { return }
    if e.preparing {
      e.preparing = false
      return view.callAsyncJavaScript(settingsScript + "\nreturn applySettings(settings, true);", arguments: ["settings": settings], in: nil, in: .page) { result in
        if case .failure(let error) = result { log("VS Code user settings: \(error)") }
        if e.closing == nil, let url = URL(string: e.url) { view.load(URLRequest(url: url)) }
      }
    }
    view.callAsyncJavaScript(settingsScript + "\nreturn applySettings(settings, false);", arguments: ["settings": settings], in: nil, in: .page) { [weak self] result in
      switch result {
      case .success(let value):
        guard value as? Bool == true, let self else { return }
        // Left properly, so that its extension host doesn't stay behind.
        view.callAsyncJavaScript(self.closeScript + "\nreturn prepareToClose();", arguments: [:], in: nil, in: .page) { [weak e] _ in
          if e?.closing == nil { view.reload() }
        }
      // It moved on, e.g. from the page shown while the server downloads.
      case .failure(let error): if !view.isLoading, !"\(error)".contains("no longer reachable") { log("VS Code user settings: \(error)") }
      }
    }
  }

  func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    guard (error as NSError).code != NSURLErrorCancelled, let e = entry(view), e.closing == nil else { return }
    log("[\(e.key)] VS Code didn't load: \(error.localizedDescription). Trying again.")
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak view] in
      guard let view, self?.entries[e.key] === e, let url = URL(string: e.url) else { return }
      view.load(URLRequest(url: url))
    }
  }

  func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
    guard let e = entry(view) else { return }
    log("[\(e.key)] VS Code's page ended; loading it again")
    if e.closing != nil { closed(e) } else if let url = URL(string: e.url) { view.load(URLRequest(url: url)) }
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    dragged = (message.body as? String).flatMap { $0.isEmpty ? nil : $0 }
  }

  // MARK: links and dialogs

  func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url { follow(url, from: view) }
    return nil
  }

  func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if action.shouldPerformDownload { return decisionHandler(.download) }
    guard let url = action.request.url, let scheme = url.scheme, !["http", "https", "about", "blob", "data"].contains(scheme) else { return decisionHandler(.allow) }
    decisionHandler(.cancel)
    follow(url, from: view)
  }

  private func follow(_ url: URL, from view: WKWebView) {
    guard url.scheme == "spaceherd" else {
      if ["http", "https", "mailto"].contains(url.scheme) { openExternal(url.absoluteString) }
      return
    }
    // From spaceherd's VS Code extension (src/vscode-extension): Reveal in Finder.
    guard let e = entry(view), url.host == "reveal", let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value, path.hasPrefix("/") else { return }
    let machines = core.config["machines"] as? [Core.Object] ?? []
    if machines.contains(where: { $0["id"] as? String == e.machine && $0["type"] as? String != "ssh" }) { return reveal(path) }
    alert("That file is on another computer", "\(path) is on \(e.machine). This computer's Finder can only show its own files.")
  }

  func webView(_ view: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
    alert(message, "") { _ in completionHandler() }
  }
  func webView(_ view: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
    alert(message, "", buttons: ["OK", "Cancel"], done: completionHandler)
  }
  func webView(_ view: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
    guard let window else { return completionHandler(nil) }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
  }

  func webView(_ view: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
    guard let window else { return completionHandler(nil) }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = suggestedFilename
    panel.beginSheetModal(for: window) { answer in
      guard answer == .OK, let url = panel.url else { return completionHandler(nil) }
      // The panel asked about replacing; WebKit refuses to.
      try? FileManager.default.removeItem(at: url)
      completionHandler(url)
    }
  }
  func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) { alert("The download failed", error.localizedDescription) }
}

/// Shown instead of VS Code: what is happening or what went wrong.
private final class MessageView: NSView {
  var onLink: (String) -> Void = { _ in }
  private let text = NSTextField(wrappingLabelWithString: ""), detail = NSTextField(wrappingLabelWithString: "")
  private let button = NSButton(title: "", target: nil, action: nil)
  private var link = ""

  init() {
    super.init(frame: .zero)
    text.textColor = NSColor(white: 0.62, alpha: 1)
    text.font = .systemFont(ofSize: 13)
    detail.textColor = NSColor(white: 0.48, alpha: 1)
    detail.font = .systemFont(ofSize: 12)
    detail.isSelectable = true
    for field in [text, detail] { field.alignment = .center }
    button.bezelStyle = .rounded
    button.keyEquivalent = "\r"
    button.target = self
    button.action = #selector(clicked)
    let stack = NSStackView(views: [text, button, detail])
    stack.orientation = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let width = stack.widthAnchor.constraint(equalToConstant: 460)
    width.priority = .defaultHigh
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16).with(.defaultHigh), width,
    ])
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ t: String, _ d: String?, _ b: (label: String, link: String)?) {
    text.stringValue = t
    detail.stringValue = d ?? ""
    detail.isHidden = d == nil
    button.title = b?.label ?? ""
    button.isHidden = b == nil
    link = b?.link ?? ""
  }
  var shown: String { [text.stringValue, detail.stringValue].filter { !$0.isEmpty }.joined(separator: "\n") }
  @objc private func clicked() { onLink(link) }
}

extension CodeViews {
  var shownMessage: String? { message.isHidden ? nil : message.shown }
}

private extension NSLayoutConstraint {
  func with(_ p: NSLayoutConstraint.Priority) -> NSLayoutConstraint { priority = p; return self }
}
