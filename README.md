# BugClip

A lightweight macOS menu bar utility that records your screen, extracts frames with `ffmpeg`, uses OpenAI's Decisions API (`POST /v1/decisions`, `gpt-6-luna`) to pick the 5 to 6 frames showing the bug, and puts them directly on your clipboard so one `Cmd+V` attaches all of them into T3 Code or any coding agent.

## Requirements

- macOS 15+ (Apple Silicon or Intel) with Xcode Command Line Tools (`swift`)
- `ffmpeg` (`brew install ffmpeg`)
- An OpenAI API key or an OpenAI-compatible LiteLLM gateway serving `gpt-6-luna` on `/v1/decisions`

## Install

```bash
git clone https://github.com/mliljenberg/bugclip.git
cd bugclip
./scripts/build-app.sh
```

This builds the release binary, bundles `/Applications/BugClip.app`, ad-hoc signs it, symlinks `~/.local/bin/bugclip`, installs a LaunchAgent (`~/Library/LaunchAgents/local.bugclip.app.plist`), and launches it in the top menu bar.

## Configuration

Create `~/.config/bugclip/config.json`:

```json
{
  "base_url": "https://api.openai.com/v1",
  "api_key": "YOUR_API_KEY",
  "model": "gpt-6-luna"
}
```

For an internal LiteLLM proxy, point `base_url` at `<gateway>/v1` and set `api_key` to your LiteLLM key.

## First-time permission

Click the circle icon in the top menu bar to start your first recording. macOS will prompt for Screen Recording access. Enable **BugClip** in **System Settings > Privacy & Security > Screen & System Audio Recording**, then reopen BugClip.

## Usage

1. **Click the menu bar circle icon** to start recording the display your cursor is on.
2. **Reproduce the bug**, then **click the red timer** to stop.
3. **Describe what broke** (e.g. `error when scrolling`) and hit Enter, or hit Enter blank to auto-detect visual glitches.
4. When the bar flips to **Done**, the selected timestamped frames are already on your clipboard. Press `Cmd+V` in T3 Code to attach all of them at once.

Right-click the menu bar icon for monitor selection, selected-area recording, Launch at Login, or Quit.

### CLI mode

Analyze an existing recording directly:

```bash
bugclip --analyze /path/to/recording.mp4 "modal flickers when opening"
```
