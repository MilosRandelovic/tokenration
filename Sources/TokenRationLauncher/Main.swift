import TokenRationLive

/// Process entry point. The app lives in the `TokenRation` library and what it reaches in `TokenRationLive`; this
/// launcher only starts it.
@main enum EntryPoint { static func main() { MainActor.assumeIsolated { LiveDependencies.runApp() } } }
