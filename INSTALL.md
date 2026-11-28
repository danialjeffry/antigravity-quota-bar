# Install Antigravity Quota Bar (instructions for humans and AI agents)

macOS menu-bar app that shows Google Antigravity quota / token usage. It reads local
session transcripts, so **no API key is needed**.

## Requirements
- macOS 14 or later
- Xcode Command Line Tools (provides `swiftc`): `xcode-select --install`
- Python 3 (used by the bundled `fetch_agy_quota.py` helper)
- Antigravity (`agy`) installed and used at least once

## Install
```bash
git clone https://github.com/danialjeffry/antigravity-quota-bar.git
cd antigravity-quota-bar
./build.sh                # installs to ~/Applications and launches the app
# or: ./build.sh --system # installs to /Applications
# or: ./build.sh --no-install   # build only, output in ./dist
```

The app icon appears at the top-right of the menu bar (green / orange / red bolt).
Click it for the breakdown.

## Start at login
System Settings → General → Login Items → `+` → choose `Antigravity Quota Bar`.

## Update
```bash
cd antigravity-quota-bar && git pull && ./build.sh
```

## Uninstall
```bash
pkill -x AntigravityQuotaBar
rm -rf ~/Applications/"Antigravity Quota Bar.app" /Applications/"Antigravity Quota Bar.app"
```

## Troubleshooting
- **"swiftc not found"**: run `xcode-select --install`.
- **Icon missing**: run `open ~/Applications/"Antigravity Quota Bar.app"`. If macOS blocks it,
  right-click the app in Finder → Open.
- **No data**: make sure transcripts exist in `~/.gemini/antigravity-cli/brain` or
  `~/.gemini/antigravity/brain`.
