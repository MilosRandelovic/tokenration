import TokenRationLive

/// Process entry point. The server lives in the `TokenRationMCP` library and what it reads in `TokenRationLive`;
/// this launcher only starts it.
@main enum EntryPoint { static func main() { LiveDependencies.runMCP() } }
