## bgg-tui v0.4.4

bgg-tui now builds against Chasen 0.2.2. Page rendering and screen transitions use the new cell-position API. Transitions reuse glyphs already drawn in the current frame.

### Installing and upgrading

- **Homebrew** — Upgrade the formula with `brew update && brew upgrade hiroaqii/tap/bgg-tui`, or install it with `brew install hiroaqii/tap/bgg-tui`.
- **mise** — Install this release with `mise use -g github:hiroaqii/bgg-tui@0.4.4`.
- **Release archives** — Download the archive for macOS or Linux on Intel/AMD x86-64 or ARM64. The release includes SHA-256 checksums for all four archives.

Run `bgg-tui --version` to confirm it prints `0.4.4`.
