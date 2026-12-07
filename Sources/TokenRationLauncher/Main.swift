import TokenRation

/// Process entry point. The app lives in the `TokenRation` library; this launcher only starts it.
@main enum EntryPoint { static func main() { MainActor.assumeIsolated { Application.run() } } }
