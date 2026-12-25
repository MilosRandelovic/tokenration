# TokenRation

A native macOS menu-bar app that shows your **Claude**, **Codex** and **Grok** usage at a glance — session and weekly windows, per-model limits (e.g. Fable, Codex-Spark), and spend/credits.

Pin one metric for a single icon, or several to stack them. Each kind of limit has the same icon whichever app it comes from, and when you pin metrics from more than one app, each names its app ahead of its countdown, with its icon moving up beside the value to make room. All icons are template images, so they look right on light and dark menu bars. When more than one provider is set up, the panel gets a tab each.

<img src="docs/panel-claude.png" alt="Panel on the Claude tab: session, weekly, per-model and spend meters, with a metric from each app pinned to the menu bar above" width="32%"> <img src="docs/panel-codex.png" alt="Panel on the Codex tab: session and weekly windows" width="32%"> <img src="docs/panel-grok.png" alt="Panel on the Grok tab: the weekly allowance and on-demand spend" width="32%">

## Install

TokenRation needs macOS 14 or later, and is installed with Homebrew:

```sh
brew tap MilosRandelovic/tokenration
brew trust MilosRandelovic/tokenration
brew install tokenration
```

It reads the usage of the coding CLIs you already have, so you also need at least one of Claude Code, Codex or Grok Build installed and signed in. There is no separate sign-in for TokenRation.

Open TokenRation, and it shows whichever of the three it finds. If you use Claude Code, click **Always Allow** on the one-time Keychain prompt, which lets TokenRation read the access token Claude Code saved there.

If one of them is missing from the panel, or its panel says the CLI is missing, see [How the CLIs are found](#how-the-clis-are-found).

## Agent access (MCP)

TokenRation bundles an MCP server so coding agents can check your remaining quota — e.g. before starting expensive work — without anyone hitting a usage API a second time. Register it once:

```sh
claude mcp add tokenration -- tokenration-mcp     # Claude Code
codex mcp add tokenration -- tokenration-mcp      # Codex
grok mcp add tokenration tokenration-mcp          # Grok Build
```

One tool, **`get_usage`** — takes no arguments and returns every limit, kept separate per provider (`claude`, `codex` and `grok` each with their own status, metrics and reset times), plus how old the reading is. Poll it as often as you like: it reads a local file, so calling it costs nothing upstream.

It **only reads** the app's published reading (`~/Library/Application Support/TokenRation/usage.json`) and never calls a usage API itself — MCP servers are spawned per session, so a fetching server would multiply request load across every concurrent agent. Results carry `ageSeconds` and `stale` so a caller can judge freshness; if the app isn't running, the data is simply old.

## How the CLIs are found

TokenRation checks which of the three are set up when it launches, so one you set up later appears after a relaunch.

| CLI | Counts as set up when |
| --- | --- |
| Claude Code | `~/.claude` exists |
| Codex | you have signed in, which by default leaves `~/.codex/auth.json`, and `codex` is found |
| Grok Build | `grok login` has left `~/.grok/auth.json`, and `grok` is found |

**Signed in but not found:** the Codex or Grok tab is hidden, unless nothing else is set up. Then Codex's panel says the CLI is missing, and Grok's shows your usage until its token expires and only then says so. With both signed in, neither found and no Claude Code, only Codex keeps its panel.

**Where `codex` is looked for:** the ChatGPT app in `/Applications`, the VS Code extension, Homebrew, and then the `PATH` your login profile sets. That `PATH` is read through your login shell, zsh or bash but not tcsh or csh, and only if the profile answers within a few seconds. If only `.zshrc` or `.bashrc` puts `codex` on your `PATH`, as nvm usually arranges, add its directory in a file your login shell reads too, such as `~/.zprofile` or `~/.bash_profile`. A `codex` installed with npm also needs its `node` beside it or in Homebrew's directories.

**Where `grok` is looked for:** `~/.grok/bin`, where Grok Build's installer puts it, and `/opt/homebrew/bin` and `/usr/local/bin`, where Homebrew's `grok-build` cask links it.

**After you uninstall one:** the Codex or Grok tab goes at the next launch, Codex's a few seconds in, once the search for it has ended, unless nothing else is set up.

**While the Codex tab is shown**, a `codex` that turns up in the ChatGPT app, the VS Code extension or Homebrew, after an update or a new install, is found without a relaunch.

## Build from source

macOS 14+, Swift 6 (Xcode 16+):

```sh
make build                      # compile
make test                       # run the test suite
make coverage                   # run it with coverage, failing below its floors
make format                     # format the sources (CI fails on unformatted code)
make shellcheck                 # check the scripts with shellcheck (CI fails on a finding)
make app                        # TokenRation.app, ad-hoc signed (local use)
make release                    # distributable build, notarized with a Developer ID cert; prints the cask it would write
swift run TokenRation           # run from source (dies with the shell — fine for a quick check)
```

Launch the built app with `open TokenRation.app`, or copy it to `/Applications` and start it from Finder/Spotlight. **Don't run `TokenRation.app/Contents/MacOS/TokenRation &` from a terminal** — that makes the app a child of the shell, so it is killed the moment the shell exits (silently, with no crash report). `open` detaches it properly. For a menu-bar app you want running all the time, add it to **System Settings ▸ General ▸ Login Items**.

## How it works

- **Claude data:** `GET https://api.anthropic.com/api/oauth/usage` — the same endpoint Claude Code's `/usage` uses. Polled every ~5 minutes, paused while the Mac sleeps or is offline, with exponential backoff and a long hold-off after a rate limit (all persisted, so restarts and wakes can't bypass it).
- **Codex data:** JSON-RPC `account/rateLimits/read` against a local `codex app-server` subprocess. The ChatGPT HTTP backend rejects non-client callers (403 bot protection), and going through the local CLI means no credential handling of our own and no model quota consumed.
- **Grok data:** the billing summary behind Grok Build's `/usage` screen, asked over HTTP with Grok Build's token while it is current. Grok's token lasts six hours, and Grok renews it whenever it runs; once it has expired, TokenRation starts `grok agent` with its update check off and asks it instead, which renews the token, so the next requests go over HTTP again. The numbers are your Grok allowance for the current week or month, which on a SuperGrok plan is shared by everything you use Grok for, plus any on-demand spend or prepaid credit.
- **Auth:** the Claude Code CLI stores an OAuth access token in your login Keychain (`Claude Code-credentials`); TokenRation reads that token via `/usr/bin/security` to authenticate the Claude request. Codex needs nothing — its own CLI is already signed in. Grok's token is read from `~/.grok/auth.json`. Credentials are **never written or refreshed** by TokenRation; the CLIs stay the only things that manage them.
- **Independence:** each provider polls on its own schedule with its own persisted backoff, so one being throttled or signed out never stalls the others.
- **Diagnostics:** every attempt and its outcome is logged to `~/Library/Logs/TokenRation.log` (rotated at 512 KB) for troubleshooting.

## Architecture

```
Sources/TokenRationLauncher/         the launcher: starts the TokenRation library
Sources/TokenRation/
├── Application.swift                starts the menu-bar app
├── AppDependencies.swift            what the app reaches on this Mac, given to it whole
├── AppDelegate.swift                builds providers + prefs + status bar from them
├── Provider.swift                   the providers: detection, and each kind of metric's icon
├── ProvidersModel.swift             one UsageModel per provider shown; tab selection
├── UsageModel.swift                 polling loop + state (per-provider, persisted backoff)
├── ClaudeUsageProvider.swift        /api/oauth/usage → DisplayMetrics
├── CodexUsageProvider.swift         codex app-server JSON-RPC → DisplayMetrics
├── CodexBinary.swift                locates the codex executable
├── GrokUsageProvider.swift          Grok billing over HTTP, or through grok agent → DisplayMetrics
├── RPCExchange.swift                one JSON-RPC exchange with a CLI over stdio
├── UsageProviding.swift             the provider protocol and UsageError
├── KeychainToken.swift              reads the Claude token via /usr/bin/security
├── LogFile.swift                    the diagnostics log's file and rotation rules
├── Preferences.swift                which metrics are pinned
├── MenuBarLayout.swift              the menu bar's naming and placement rules
├── StatusBarController.swift        menu-bar item + the custom dropdown panel
├── UsagePanelView.swift             SwiftUI panel: tabs, meters, pins, states, About
├── UpdateChecker.swift              the update check: the version the Homebrew cask offers
├── RestoredSnapshot.swift           the last published reading, shown at a cold start
└── UsageSnapshot.swift              value types the UI renders

Sources/UsageState/                  shared state file format (app writes, MCP server reads)
Sources/TokenRationMCP/              the bundled stdio MCP server
Sources/TokenRationMCPLauncher/      its launcher
Sources/TokenRationLive/             builds the real dependencies, the log included, and starts either
```

## Releasing

Bump `SHORT_VERSION` in `scripts/common.sh`, add that version's section to `CHANGELOG.md`, and merge to `main`. The release workflow takes the release notes from that section, builds, tags, publishes the GitHub release with `TokenRation.zip`, and opens a pull request against the [tap](https://github.com/MilosRandelovic/homebrew-tokenration) updating the cask's version and checksum. Merging that PR makes the release installable, and it is the cask on the tap's `main` that the app's update check reads, so installed apps from 1.2.2 on announce the version only from then on (earlier builds announce it when its GitHub release is created).

The job **fails if the version is already tagged**, so every push to `main` either publishes a release or goes red — a green run always means something shipped.

Distributed as a Homebrew cask via the [homebrew-tokenration](https://github.com/MilosRandelovic/homebrew-tokenration) tap.

## License

MIT — see [LICENSE](LICENSE).
