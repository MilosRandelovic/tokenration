# Cask contract

TokenRation is installed only through the cask `Casks/tokenration.rb` in the [homebrew-tokenration](https://github.com/MilosRandelovic/homebrew-tokenration) tap. This repository writes two of that cask's lines on every release and reads one of them from every build from 1.2.2 on, so it defines their shape.

## The lines

- **Version.** Exactly one line of the cask starts with `  version ` (two spaces, then `version` and a space), and that line is `  version "<version>"` and nothing else: one or more parts of ASCII digits separated by dots, with nothing after the closing quote.
- **Checksum.** Exactly one line starts with `  sha256 `, and that line is `  sha256 "<checksum>"`, the SHA-256 of the release's `TokenRation.zip` as 64 lowercase hex digits.

A line indented deeper than two spaces, as one inside a block would be, is neither of these lines.

## Who relies on it

- **The release writes it.** `scripts/update-cask.sh`, which `scripts/release.sh` runs on every release through `update_tap_cask` in `scripts/common.sh`, whose comment gives each case, rewrites both lines in GitHub Actions. It refuses a cask whose `version` or `sha256` line is missing, repeated or anything but the key and one quoted value, a version argument that is not numeric parts separated by dots and a checksum argument that is not 64 lowercase hex digits, and leaves the cask as it was; the release then stops before it is tagged. `CaskUpdateTests` holds each refusal.
- **The app reads it.** `UpdateChecker.caskVersion(in:)` reads the version line from the cask on the tap's `main` branch and reads no version from a cask of any other shape: the check logs `unreadable cask` and tries again once its 30-minute gap has passed. `UpdateCheckerTests` holds each shape it refuses. Builds up to 1.2.1 read the latest GitHub release instead, so they announce a version, 1.2.2 included, as soon as its release is created.

Both are tested on `tapCask` in `Tests/TokenRationTests/TestSupport.swift`, a byte copy of the tap's cask at 9ac30ee (1.2.1).

## Changing it

Every build from 1.2.2 on reads the version line as it was when that build shipped, and a build that cannot read it announces nothing until the line is restored, so the shape stays as it is. A change to the cask that touches these two lines, by hand, by `brew style --fix` or by a new stanza, first changes the script, the reader and `tapCask` here, and still leaves every build already installed unable to read the new shape.

The tap keeps that shape by its AGENTS.md rule alone: nothing there checks it. A line reshaped there is refused at this repository's next release, as under "The release writes it", or, when it is still the key and one quoted value, rewritten whatever its value, such as `version "latest"`. Installed builds from 1.2.2 on log `unreadable cask` and announce nothing until the line is restored, by that release's rewrite or by hand after a refused release.
