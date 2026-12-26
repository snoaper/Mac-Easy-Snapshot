#!/bin/zsh
# Works from source and as Install.command in the binary release.
set -euo pipefail
cd "$(dirname "$0")"
app="Mac Easy Snapshot.app"
target="$HOME/Applications/$app"
binary="$target/Contents/MacOS/MacEasySnapshot"
label="uk.snoaper.screenshot-shelf"
domain="gui/$(id -u)"
agent="$HOME/Library/LaunchAgents/$label.plist"
mode="${1:-}"
if [[ "${0:t}" == Uninstall.command ]]; then mode=--uninstall; fi

fail() { echo "$1" >&2; exit 1; }
verify_identity() {
    [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist")" == "$label" ]] || fail "An unrelated application already uses $1."
}
stop_shelf() {
    if launchctl print "$domain/$label" >/dev/null 2>&1; then
        launchctl bootout "$domain/$label"
    fi
    # Finder may have started a copy outside the agent.
    for pid in $(pgrep -u "$(id -u)" -x MacEasySnapshot || true); do
        if [[ "$(ps -ww -p "$pid" -o comm=)" == "$binary" ]]; then
            kill -TERM "$pid" 2>/dev/null || true
            for attempt in {1..70}; do
                if ! kill -0 "$pid" 2>/dev/null; then break; fi
                /bin/sleep 0.1
            done
            if kill -0 "$pid" 2>/dev/null; then fail "Mac Easy Snapshot is still quitting. Please try again."; fi
        fi
    done
}
retire_app() {
    if [[ -x /usr/bin/trash ]]; then
        /usr/bin/trash "$1"
    else
        local retired
        retired="$(mktemp -d "$HOME/Applications/.snapshot-previous.XXXXXX")"
        mv "$1" "$retired/PreviousBuild"
        echo "Previous app saved in $retired"
    fi
}
if [[ -e "$target" ]]; then verify_identity "$target"; fi
if [[ -e "$agent" ]] && [[ "$(/usr/bin/plutil -extract Label raw "$agent")" != "$label" ]]; then
    fail "An unrelated job already uses $agent."
fi

if [[ "$mode" == --uninstall ]]; then
    stop_shelf
    if [[ -x "$binary" ]]; then "$binary" --restore-settings; fi
    if [[ -f "$agent" ]]; then unlink "$agent"; fi
    if [[ -d "$target" ]]; then retire_app "$target"; fi
    echo "Mac Easy Snapshot was removed. Screenshots remain in ~/Pictures/Screenshot Shelf."
    exit 0
fi

if [[ -d "$PWD/$app" ]]; then
    bundle="$PWD/$app"
else
    cd ..
    if [[ "$mode" != --built ]]; then Scripts/build.sh; fi
    bundle="$PWD/.build/$app"
fi
verify_identity "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
stage="$(mktemp -d "$HOME/Applications/.snapshot-install.XXXXXX")"
trap 'rmdir "$stage" 2>/dev/null || true' EXIT
/usr/bin/ditto "$bundle" "$stage/$app"
/usr/bin/codesign --verify --strict "$stage/$app"
cat > "$stage/agent.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>uk.snoaper.screenshot-shelf</string>
  <key>AssociatedBundleIdentifiers</key><array><string>uk.snoaper.screenshot-shelf</string></array>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProgramArguments</key><array/>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
/usr/bin/plutil -insert ProgramArguments.0 -string "$binary" "$stage/agent.plist"
/usr/bin/plutil -lint "$stage/agent.plist"
stop_shelf
if [[ -d "$target" ]]; then mv "$target" "$stage/old.app"; fi
if [[ -f "$agent" ]]; then mv "$agent" "$stage/old.plist"; fi
mv "$stage/$app" "$target"
mv "$stage/agent.plist" "$agent"
chmod 644 "$agent"
if ! launchctl bootstrap "$domain" "$agent"; then
    mv "$target" "$stage/$app"
    mv "$agent" "$stage/agent.plist"
    if [[ -d "$stage/old.app" ]]; then mv "$stage/old.app" "$target"; fi
    if [[ -f "$stage/old.plist" ]]; then
        mv "$stage/old.plist" "$agent"
        launchctl bootstrap "$domain" "$agent" || true
    fi
    fail "Could not load the login item. The previous installation was restored."
fi
if [[ -d "$stage/old.app" ]]; then retire_app "$stage/old.app"; fi
if [[ -f "$stage/old.plist" ]]; then unlink "$stage/old.plist"; fi
echo "Installed $target"
