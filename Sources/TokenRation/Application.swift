import AppKit

/// Starts the AppKit menu-bar app as an accessory (no Dock icon, no main window), on what `dependencies` reaches.
/// `TokenRationLive` calls it with the real ones.
package enum Application {
  @MainActor package static func run(dependencies: AppDependencies) {
    // Written before the delegate is built: building it runs detection, whose decisions belong to this launch.
    dependencies.log("app launched (version \(dependencies.version ?? "dev"))")
    let app = NSApplication.shared
    let delegate = AppDelegate(dependencies: dependencies)
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
  }
}
