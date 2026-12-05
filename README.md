# bgg-tui

A terminal user interface for [BoardGameGeek](https://boardgamegeek.com/), built with the terminal runtime and widgets from [Chasen](https://github.com/hiroaqii/chasen).

> **Note:** This app uses the [BGG XML API 2](https://boardgamegeek.com/wiki/page/BGG_XML_API2). You must register and obtain a bearer token at <https://boardgamegeek.com/applications> before using this app.

![bgg-tui demo](https://github.com/user-attachments/assets/eb51219a-3597-49b3-9b39-06389537bd0f)

## Features

- 🔥 Browse trending (Hot) games with ratings, weight, and rank
- 🔍 Search games by name
- 📚 View user collections with status filter and ratings
- 📋 Game details: year, rating, geek rating, rank, players, play time, weight, age, owned, comments, designers, artists, categories, mechanics, description
- 💬 Browse game forums and read threads
- 🖼️ Board game cover thumbnails
- 🔎 Filter-as-you-type on any list
- 🎨 Multiple color themes
- ✨ Screen transition effects
- 🎯 Selection animations
- 🔲 Multiple border styles
- ⚙️ Configurable list density, date format, list/thread/detail width
- 🌐 Open any game in browser

## Requirements

- **BGG API bearer token** — You must register for API access on BoardGameGeek and generate a token at <https://boardgamegeek.com/applications>. Without a valid token, the app cannot fetch any data.
- A terminal that supports the Kitty graphics protocol (optional, for cover images)

## Installation

### Homebrew (macOS and Linux)

> [!NOTE]
> If you installed bgg-tui 0.3.1 or earlier with `brew install --cask bgg-tui`, remove the cask before installing the formula.
>
> ```bash
> brew uninstall --cask hiroaqii/bgg-tui/bgg-tui
> ```
>
> If you already installed the formula, you can still run this command to remove the old cask.

```bash
brew install hiroaqii/tap/bgg-tui
```

### mise (macOS and Linux)

With [mise](https://mise.jdx.dev/) activated in your shell, install bgg-tui globally from GitHub Releases.

```bash
mise use -g github:hiroaqii/bgg-tui@latest
bgg-tui --version
```

To update bgg-tui later, run this command.

```bash
mise upgrade github:hiroaqii/bgg-tui
```

By default, `@latest` selects releases that are at least 24 hours old. See the [mise minimum release age setting](https://mise.jdx.dev/configuration/settings.html#minimum_release_age).

### Release archives

Download the archive for your OS and CPU from the [releases page](https://github.com/hiroaqii/bgg-tui/releases). Each archive contains the `bgg-tui` executable, README and license. The release includes a SHA-256 checksum manifest.

On macOS, Gatekeeper may block the first launch of a browser-downloaded binary because the releases are not notarized. Use the Homebrew formula for installation without this extra step.

### Build from source

Use Zig 0.17.1. The build downloads [Chasen 0.2.0](https://github.com/hiroaqii/chasen/releases/tag/chasen-v0.2.0) and a pinned revision of zig-xml.

```bash
git clone https://github.com/hiroaqii/bgg-tui.git
cd bgg-tui
zig build
zig build run
zig build test
zig build run -- --version
```

The executable is installed at `zig-out/bin/bgg-tui`. Tests use bundled BGG fixtures and a local HTTP server. With a BGG API token set in `BGG_TUI_API_TOKEN` or `BGG_API_TOKEN`, run `zig build check-live-api` to check an authenticated request.

On macOS with the Command Line Tools for Xcode installed, run `python3 scripts/package.py 0.4.0 --output dist` to build release candidates. On Linux, supply an Apple SDK with `--macos-sdk /path/to/MacOSX.sdk`. The command generates Linux and macOS archives for amd64 and arm64, a checksum manifest, and the matching Homebrew formula.

## Getting Started

bgg-tui requires a BGG API bearer token. You need to register for API access on BoardGameGeek before using the app.

1. Go to <https://boardgamegeek.com/applications> and register for API access
2. Create an application and generate a bearer token
3. Launch bgg-tui — on first launch, a token setup screen will appear
4. Paste the token into the input field and press `Enter`

You can change the token later from the Settings screen. To supply a token for one session, set `BGG_TUI_API_TOKEN` or `BGG_API_TOKEN`. The first variable takes precedence.

## Configuration

Configuration file is created on first launch in your OS's default config directory (`bgg-tui/config.toml`). You can check the exact path in the Settings screen. Set `BGG_TUI_CONFIG_PATH` to choose a different settings file.

| Section | Key | Description |
|---------|-----|-------------|
| `interface` | `color_theme` | Color theme |
| `interface` | `transition` | Screen transition effect |
| `interface` | `selection` | List selection animation |
| `interface` | `border_style` | Border style for panels |
| `interface` | `list_density` | List item spacing |
| `interface` | `date_format` | Date display format |
| `display` | `show_images` | Show board game thumbnail images |
| `display` | `image_protocol` | With `auto` or `kitty`, show covers when the terminal reports Kitty graphics support. Select `off` to hide covers |
| `display` | `list_width` | List screen content width |
| `display` | `thread_width` | Forum thread display width |
| `display` | `detail_width` | Game detail display width |
| `collection` | `default_username` | Default BGG username for collection lookup |
| `collection` | `status_filter` | Filter by collection status: owned, prev_owned, for_trade, want, want_to_play, want_to_buy, wishlist, preordered |
| `api` | `token` | BGG API bearer token |

## License

MIT
