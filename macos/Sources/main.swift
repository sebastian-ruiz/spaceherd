import AppKit

// Opened from a herdr pane, the app inherits what herdr sets there. herdr would
// refuse to start ("nested"), or attach to that pane's session.
if getenv("HERDR_ENV") != nil {
  for name in ["ENV", "PANE_ID", "TAB_ID", "WORKSPACE_ID", "SOCKET_PATH", "CLIENT_SOCKET_PATH", "SESSION", "BIN_PATH", "STARTUP_CWD"] { unsetenv("HERDR_" + name) }
}

let app = AppDelegate()
NSApplication.shared.delegate = app
#if TESTING
NSApp.setActivationPolicy(.accessory)
#else
NSApp.setActivationPolicy(.regular)
#endif
NSApp.run()
