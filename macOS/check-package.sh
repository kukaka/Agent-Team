#!/bin/sh
# Static archive manifest and byte comparison only. Never launch either binary.
set -eu
export LC_ALL=C
zip="$1"
app="$2"
entries='Helpers/agent-team-connector
Info.plist
MacOS/AgentTeam
Resources/AgentTeam.icns
_CodeSignature/CodeResources'
actual=$(unzip -Z1 "$zip" | grep -v '/$' | sort)
expected=$(printf '%s\n' "$entries" | sed 's|^|Agent Team.app/Contents/|' | sort)
if [ "$actual" != "$expected" ]; then
    echo "Unexpected archive entries" >&2
    printf '%s\n' "$actual" >&2
    exit 1
fi
for file in $entries; do
    unzip -p "$zip" "Agent Team.app/Contents/$file" | cmp - "$app/Contents/$file"
done
echo "Release files match the signed app"
