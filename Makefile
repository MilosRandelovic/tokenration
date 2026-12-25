# TokenRation Makefile

.PHONY: all build test coverage format lint shellcheck icon app release clean help

# The sources both format and lint operate on, named once so the two cannot drift apart.
FORMAT_PATHS = Package.swift Sources Tests

# Default target
all: build

# Build the application
build:
	swift build

# Run the test suite. Each test runs in a worker process of its own, and an import the test target
# does not declare fails the build.
test:
	swift test --parallel --explicit-target-dependency-import-check error

# Run the test suite and enforce the coverage thresholds (what CI runs)
coverage:
	./scripts/coverage.sh

# Format the sources in place
format:
	swift format --in-place --recursive $(FORMAT_PATHS)

# The check CI runs. --strict is what makes a finding fail: plain `lint` reports problems and
# still exits 0. Not every finding is fixable by `make format` — the documentation-comment
# rules need editing by hand.
lint:
	swift format lint --strict --recursive $(FORMAT_PATHS)

# Check every script with shellcheck, following what each sources (what CI runs after lint)
shellcheck:
	shellcheck -x scripts/*.sh

# Regenerate Resources/AppIcon.icns from scripts/make-icon.swift
icon:
	swift scripts/make-icon.swift

# Build TokenRation.app for local use (ad-hoc signed)
app:
	./scripts/build-app.sh

# Build a distributable release; rewrite the Homebrew cask in GitHub Actions, print it rewritten locally
release:
	./scripts/release.sh

# Clean build artifacts
clean:
	rm -rf .build TokenRation.app TokenRation.zip

# Show help
help:
	@echo "Available targets:"
	@echo "  build      - Build the application"
	@echo "  test       - Run the test suite"
	@echo "  coverage   - Run tests and enforce coverage thresholds"
	@echo "  format     - Format the sources in place"
	@echo "  lint       - Check formatting and lint rules (what CI runs)"
	@echo "  shellcheck - Check the scripts with shellcheck (what CI runs)"
	@echo "  icon       - Regenerate the app icon"
	@echo "  app        - Build TokenRation.app (ad-hoc signed, local use)"
	@echo "  release    - Build a distributable release; rewrite the cask in GitHub Actions, print it locally"
	@echo "  clean      - Clean build artifacts"
	@echo "  help       - Show this help"
