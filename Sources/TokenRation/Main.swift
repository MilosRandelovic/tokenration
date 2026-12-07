import TokenRationApp

/// Process entry point. The app lives in `TokenRationApp`; this launcher only starts it.
@main enum EntryPoint { static func main() { MainActor.assumeIsolated { Application.run() } } }
