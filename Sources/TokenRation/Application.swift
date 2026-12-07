import AppKit

/// Starts the AppKit menu-bar app as an accessory (no Dock icon, no main window). The one public entry into
/// this library, so the `TokenRation` executable stays a launcher and everything it runs can be tested here.
public enum Application {
  @MainActor public static func run() {
    // Written before the delegate is built: building it runs detection, whose decisions belong to this launch.
    Log.write("app launched (version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"))")
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
  }
}
