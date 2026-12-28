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

It reads the usage of the coding CLIs you already have, so you also need at least one of Claude Code, Codex or Grok Build. The Claude app counts as Claude Code, since it keeps a copy for its Code tab. If that app is all you use, use its Code tab once before you open TokenRation: the Claude tab needs that copy and `~/.claude`, and using the Code tab leaves both. TokenRation has no sign-in of its own.

Open TokenRation, and it shows whichever of the three it finds. If the Claude tab says you are not signed in, click **Sign in…**: Terminal opens, and Claude Code signs you in through your browser. The Claude app's own sign-in is a different one, so you do this once even if you only use the app. It lasts about a month, and TokenRation offers a new one a few days before it ends.

Keep Claude Code at 2.1.318 or later. Older versions do not say when the sign-in ends, so TokenRation can neither offer a new one in time nor tell that it has ended, and before 2.1.317 Claude Code could sign you out while renewing the eight-hour login it works with. If your Claude usage stays unavailable and no button appears, sign in again yourself by running `claude auth login` in Terminal. If the Claude app is all you have, [install Claude Code](https://code.claude.com/docs/en/setup) first, since the app's copy cannot be run by that name. Every copy of Claude Code uses the same sign-in.

If one of the three is missing from the panel, or its tab says the CLI is missing, see [How the CLIs are found](#how-the-clis-are-found).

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
| Claude Code | `~/.claude` exists, which using Claude Code or the Claude app's Code tab leaves, and `claude` is found |
| Codex | you have signed in, which by default leaves `~/.codex/auth.json`, and `codex` is found |
| Grok Build | `grok login` has left `~/.grok/auth.json`, and `grok` is found |

**Set up but not found:** the tab is hidden, unless nothing else is set up. Then Claude's and Codex's panels say the CLI is missing, and Grok's shows your usage until its token expires and only then says so. With none of them found, only one keeps its panel: Codex if you have signed in to it, else Claude, unless Grok is the only one set up.

**Where `claude` is looked for:** `~/.local/bin`, where Anthropic's installer puts it, `/opt/homebrew/bin` and `/usr/local/bin`, where Homebrew and npm link it, the versions of Node.js nvm keeps, the Claude app's copy in `~/Library/Application Support/Claude/claude-code`, the VS Code extension, and `~/.claude/local`, where older versions of Claude Code installed themselves. They are tried in that order, and one is passed over only when it will not start, quits without answering or does not know how to report usage, so an old one does not get in the way of a newer copy in another of these places. If none of these has it, the `PATH` your login profile sets is searched too, as for `codex` below.

**Where `codex` is looked for:** the ChatGPT app in `/Applications`, the VS Code extension, Homebrew, and then the `PATH` your login profile sets. That `PATH` is read through your login shell, zsh or bash but not tcsh or csh, and only if the profile answers within a few seconds. If only `.zshrc` or `.bashrc` puts `codex` on your `PATH`, as nvm usually arranges, add its directory in a file your login shell reads too, such as `~/.zprofile` or `~/.bash_profile`. A `codex` installed with npm also needs its `node` beside it or in Homebrew's directories.

**Where `grok` is looked for:** `~/.grok/bin`, where Grok Build's installer puts it, and `/opt/homebrew/bin` and `/usr/local/bin`, where Homebrew's `grok-build` cask links it.

**After you uninstall one:** its tab goes at the next launch, Claude's and Codex's a few seconds in, once the search for the CLI has ended, unless nothing else is set up.

**While the Codex tab is shown**, a `codex` that turns up in the ChatGPT app, the VS Code extension or Homebrew, after an update or a new install, is found without a relaunch. So is a `claude` that turns up in one of the folders it is looked for in while the Claude tab is shown.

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

- **Polling:** each provider is asked every ~5 minutes, paused while the Mac sleeps or is offline, with exponential backoff after a failure and, for Grok, a long hold-off after a rate limit (all persisted, so restarts and wakes can't bypass it).
- **Claude data:** what Claude Code's `/usage` screen shows, asked of Claude Code itself: TokenRation starts `claude` in the background for about a second, with none of your settings, hooks, plugins or MCP servers, and asks it over the JSON stream it offers to programs. No model is called and no quota is used. The request is one Anthropic does not document, so a future Claude Code could drop it; the panel then says that this Claude Code can't report usage.
- **Codex data:** JSON-RPC `account/rateLimits/read` against a local `codex app-server` subprocess. The ChatGPT HTTP backend rejects non-client callers (403 bot protection), and going through the local CLI means no credential handling of our own and no model quota consumed.
- **Grok data:** the billing summary behind Grok Build's `/usage` screen, asked over HTTP with Grok Build's token while it is current. Grok's token lasts six hours, and Grok renews it whenever it runs; once it has expired, TokenRation starts `grok agent` with its update check off and asks it instead, which renews the token, so the next requests go over HTTP again. The numbers are your Grok allowance for the current week or month, which on a SuperGrok plan is shared by everything you use Grok for, plus any on-demand spend or prepaid credit.
- **Auth:** TokenRation never sees your Claude or Codex login: their own CLIs hold it, use it and renew it. A Claude login lasts eight hours at a time, and Claude Code renews it when TokenRation asks after that, until the sign-in itself ends after about a month. **Sign in…** only opens Terminal with Claude Code's own `claude auth login`. Grok's token is read from `~/.grok/auth.json`. Credentials are **never written or refreshed** by TokenRation; the CLIs stay the only things that manage them.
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
├── ClaudeCode.swift                 finds claude, what it is asked, and its sign-in
├── ClaudeUsageProvider.swift        claude's usage answer → DisplayMetrics
├── CodexUsageProvider.swift         codex app-server JSON-RPC → DisplayMetrics
├── CodexBinary.swift                locates codex, with the parts the search for claude shares
├── LaunchSearch.swift               a CLI search started at launch, which fetches wait for
├── GrokUsageProvider.swift          Grok billing over HTTP, or through grok agent → DisplayMetrics
├── RPCExchange.swift                one exchange with a CLI over stdio
├── UsageProviding.swift             the provider protocol and UsageError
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

Give the pull request the label for what it changes, `semver:major`, `semver:minor` or `semver:patch`, add its lines to `CHANGELOG.md` under the day it was opened, and merge to `main`. One that changes nothing a user would notice, such as tests or documentation, gets `semver:none` and no line; one with no semver label counts as minor. The release workflow raises the last version by the highest label merged since it, builds, tags, publishes the GitHub release with `TokenRation.zip` and the new changelog lines as its notes, and opens a pull request against the [tap](https://github.com/MilosRandelovic/homebrew-tokenration) updating the cask's version and checksum. Merging that PR makes the release installable, and it is the cask on the tap's `main` that the app's update check reads, so installed apps from 1.2.2 on announce the version only from then on (earlier builds announce it when its GitHub release is created).

A merge labelled `semver:none` releases nothing by itself: its run stops after working out that there is nothing to release, and its changes go out with the next release.

Distributed as a Homebrew cask via the [homebrew-tokenration](https://github.com/MilosRandelovic/homebrew-tokenration) tap.

## License

MIT — see [LICENSE](LICENSE).
