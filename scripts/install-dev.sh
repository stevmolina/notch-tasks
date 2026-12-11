#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vorssaint

# Installs the dev build ("Vorssaint (Developer)") into ~/Applications and
# reconnects Todoist with no prompt. Dev builds are ad-hoc signed, so a new
# build cannot read the Keychain item the old one made: the old item goes,
# and the new app saves its own copy of the token, read from Doppler
# (project notch-tasks, config dev, TODOIST_API_TOKEN).
#
# Usage: ./build.sh --dev && scripts/install-dev.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Vorssaint (Developer).app"
STAGED="build/stage.noindex/$APP_NAME"
TARGET="$HOME/Applications/$APP_NAME"
# The process path, for pgrep and pkill (no regex characters in it).
PROC="Applications/Vorssaint .Developer..app/Contents/MacOS/VorssaintDeveloper"
DOPPLER_PROJECT="${NOTCH_DOPPLER_PROJECT:-notch-tasks}"
DOPPLER_CONFIG="${NOTCH_DOPPLER_CONFIG:-dev}"

[[ -d "$STAGED" ]] || { echo "No staged build. Run ./build.sh --dev first." >&2; exit 1; }

# Read the token first: if it is missing, stop before anything changes.
TOKEN="$(doppler secrets get TODOIST_API_TOKEN --plain \
    --project "$DOPPLER_PROJECT" --config "$DOPPLER_CONFIG")"
[[ -n "$TOKEN" ]] || { echo "TODOIST_API_TOKEN is empty in Doppler." >&2; exit 1; }

osascript -e 'quit app "Vorssaint (Developer)"' >/dev/null 2>&1 || true
sleep 2
pkill -f "$PROC" 2>/dev/null || true

security delete-generic-password -s com.notch-tasks.todoist -a api-token >/dev/null 2>&1 || true
mkdir -p "$HOME/Applications"
rm -rf "$TARGET"
cp -R "$STAGED" "$TARGET"

print -rn -- "$TOKEN" | "$TARGET/Contents/MacOS/VorssaintDeveloper" --todoist-token-stdin
unset TOKEN
# The token run must be fully gone, or open treats the app as running.
sleep 2
open "$TARGET"
for _ in {1..10}; do
    pgrep -f "$PROC" >/dev/null && break
    sleep 1
    open "$TARGET"
done
pgrep -f "$PROC" >/dev/null \
    || { echo "The app did not start." >&2; exit 1; }
echo "Installed $TARGET with Todoist connected."
