#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -warnings-as-errors -module-cache-path "$work/cache" -I Sources/CNative \
    Sources/ConnectorCore/*.swift Sources/ConnectorCore/Agents/*.swift Tests/Connector*.swift -o "$work/connector-tests"
"$work/connector-tests"
if [ "$(uname -s)" = Darwin ]; then
    swiftc -warnings-as-errors -module-cache-path "$work/cache" Sources/AgentTeamApp/LauncherCore.swift \
        Tests/LauncherTests.swift -o "$work/launcher-tests"
    "$work/launcher-tests"
fi
