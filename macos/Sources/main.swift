import AppKit

let app = AppDelegate()
NSApplication.shared.delegate = app
#if TESTING
NSApp.setActivationPolicy(.accessory)
#else
NSApp.setActivationPolicy(.regular)
#endif
NSApp.run()
