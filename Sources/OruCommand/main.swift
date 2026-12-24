import AppKit

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
// No Dock icon and no menu bar: the panel is the whole interface.
application.setActivationPolicy(.accessory)
application.run()
