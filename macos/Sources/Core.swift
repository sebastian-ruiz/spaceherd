// The shared core (core/include/spaceherd.h), and helpers used everywhere.
import AppKit
import SpaceherdCore

let environment = ProcessInfo.processInfo.environment
let home = environment["HOME"] ?? NSHomeDirectory()

func log(_ message: String) {
  FileHandle.standardError.write(Data("spaceherd: \(message)\n".utf8))
}

func json(_ text: String?) -> Any? {
  text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) }
}

final class Core: @unchecked Sendable {
  typealias Object = [String: Any]
  private let handle: OpaquePointer
  /// Called on the main thread for each event.
  var onEvent: (String, Object) -> Void = { _, _ in }
  let config: Object

  /// Reads PATH from a login shell, which can take seconds: not for the main
  /// thread.
  init?() {
    guard let h = spaceherd_new({ _ in DispatchQueue.main.async { app.core?.drain() } }, nil) else { return nil }
    handle = h
    config = json(Core.take(spaceherd_config(h))) as? Object ?? [:]
  }

  private static func take(_ s: UnsafeMutablePointer<CChar>?) -> String? {
    guard let s else { return nil }
    defer { spaceherd_string_free(s) }
    return String(cString: s)
  }

  static let folder = environment["SPACEHERD_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config/spaceherd"

  func start() -> Bool { spaceherd_start(handle) }
  func free() { spaceherd_free(handle) }

  func drain() {
    while let text = Core.take(spaceherd_next_event(handle)) {
      guard let e = json(text) as? Object, let name = e["event"] as? String else { continue }
      onEvent(name, e)
    }
  }

  func section(_ name: String) -> Object { config[name] as? Object ?? [:] }
  func int(_ name: String, _ fallback: Int) -> Int { (config[name] as? NSNumber)?.intValue ?? fallback }
  var env: [String: String] { json(Core.take(spaceherd_env(handle))) as? [String: String] ?? [:] }
  /// The user's own config.json, without defaults.
  let userConfig = json(try? String(contentsOfFile: Core.folder + "/config.json", encoding: .utf8)) as? Object ?? [:]

  func state(_ key: String) -> Any? { json(Core.take(spaceherd_state(handle, key))) }
  func setState(_ key: String, _ number: Double) { spaceherd_set_state(handle, key, String(number)) }

  func title(_ t: String) { spaceherd_title(handle, t) }
  func notification(title: String, body: String) {
    if title.isEmpty { spaceherd_osc(handle, 9, body) } else { spaceherd_osc(handle, 777, "notify;\(title);\(body)") }
  }
  func bell() { spaceherd_bell(handle) }
  func focus(_ active: Bool) { spaceherd_focus(handle, active) }
  func toggleVSCode() { spaceherd_toggle_vscode(handle) }
  func repin() { spaceherd_repin(handle) }
  func openLink(_ text: String) { spaceherd_open_link(handle, text) }
  func messageLink(_ link: String) { spaceherd_message_link(handle, link) }
  func viewClosed(_ key: String) { spaceherd_view_closed(handle, key) }
  func viewMoved(_ key: String, from: String, to: String) { spaceherd_view_moved(handle, key, from, to) }
  func activate(machine: String, workspace: String) { spaceherd_activate(handle, machine, workspace) }
  func codeCommand(install: Bool) { spaceherd_code_command(handle, install) }
  func startUpdates(url: String? = nil, key: String? = nil) {
    spaceherd_start_updates(handle, Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0", Bundle.main.bundlePath, url, key)
  }
  func checkForUpdates() { spaceherd_check_updates(handle) }
  func restartToUpdate() { spaceherd_restart_to_update(handle) }
  var findSequence: String? { Core.take(spaceherd_find_sequence(handle)) }

  func drop(resources: String?, text: String?, files: [String]) -> [String] {
    let c = files.map { strdup($0) }
    defer { c.forEach { Darwin.free($0) } }
    let list = c.map { UnsafePointer($0) }
    let pastes = Core.take(spaceherd_drop(handle, resources, text, list, list.count)) ?? "[]"
    return (try? JSONDecoder().decode([String].self, from: Data(pastes.utf8))) ?? []
  }

  static func forwardsToVSCode(_ e: NSEvent) -> Bool {
    guard !e.isARepeat, let code = domCodes[e.keyCode] else { return false }
    let m = e.modifierFlags
    return spaceherd_forwards_to_vscode(code, m.contains(.control), m.contains(.option), m.contains(.shift), m.contains(.command))
  }

  /// `row` gives the first character of each cell of a row.
  static func link(columns: Int, rows: Int, x: Int, y: Int, row: @escaping (Int) -> [UInt32]) -> String? {
    guard x >= 0, y >= 0, x < columns, y < rows else { return nil }
    final class Reader {
      let row: (Int) -> [UInt32], columns: Int
      init(_ row: @escaping (Int) -> [UInt32], _ columns: Int) { self.row = row; self.columns = columns }
    }
    let reader = Reader(row, columns)
    return withExtendedLifetime(reader) {
      take(spaceherd_link_at({ context, y, cells in
        let r = Unmanaged<Reader>.fromOpaque(context!).takeUnretainedValue()
        let line = r.row(Int(y))
        for i in 0..<r.columns { cells![i] = i < line.count ? line[i] : 32 }
        return true
      }, Unmanaged.passUnretained(reader).toOpaque(), UInt32(columns), UInt32(rows), UInt32(x), UInt32(y)))
    }
  }
}

/// Mac key codes as KeyboardEvent.code, which names physical keys.
let domCodes: [UInt16: String] = {
  var codes: [UInt16: String] = [
    50: "Backquote", 27: "Minus", 24: "Equal", 33: "BracketLeft", 30: "BracketRight", 42: "Backslash", 41: "Semicolon",
    39: "Quote", 43: "Comma", 47: "Period", 44: "Slash", 10: "IntlBackslash", 49: "Space", 36: "Enter", 48: "Tab",
    51: "Backspace", 53: "Escape", 117: "Delete", 115: "Home", 119: "End", 116: "PageUp", 121: "PageDown",
    123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown", 126: "ArrowUp", 76: "NumpadEnter",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
  ]
  let letters: [Character: UInt16] = [
    "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9, "B": 11, "Q": 12, "W": 13, "E": 14, "R": 15,
    "Y": 16, "T": 17, "O": 31, "U": 32, "I": 34, "P": 35, "L": 37, "J": 38, "K": 40, "N": 45, "M": 46,
  ]
  for (l, c) in letters { codes[c] = "Key\(l)" }
  for (n, c) in [29, 18, 19, 20, 21, 23, 22, 26, 28, 25].enumerated() { codes[UInt16(c)] = "Digit\(n)" }
  return codes
}()
