#!/bin/sh
# Static checks work with the standalone Apple Command Line Tools.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
check_swift() {
    swiftc -warnings-as-errors -typecheck -module-cache-path "$work/cache" -I Sources/CNative "$@"
}
swiftc -frontend -parse Package.swift
swiftc -warnings-as-errors -module-cache-path "$work/cache" -I Sources/CNative \
    -emit-module -module-name ConnectorCore -emit-module-path "$work/ConnectorCore.swiftmodule" \
    Sources/ConnectorCore/*.swift Sources/ConnectorCore/Agents/*.swift
check_swift -D SWIFT_PACKAGE -I "$work" Sources/Connector/main.swift
check_swift Sources/ConnectorCore/*.swift Sources/ConnectorCore/Agents/*.swift Sources/Connector/main.swift
check_swift Sources/ConnectorCore/*.swift Sources/ConnectorCore/Agents/*.swift Tests/Connector*.swift
for script in scripts/*.sh macOS/*.sh; do sh -n "$script"; done
if [ "$(uname -s)" = Darwin ]; then
    plutil -lint macOS/Info.plist
    check_swift Sources/AgentTeamApp/*.swift
    check_swift Sources/AgentTeamApp/LauncherCore.swift Tests/LauncherTests.swift
    check_swift macOS/Icon.swift
fi
# The launcher bundle version and the connector version must not drift apart.
connector=$(sed -n 's/^let connectorVersion = "\(.*\)"$/\1/p' Sources/ConnectorCore/Configuration.swift)
bundle=$(sed -n 's|.*<key>CFBundleShortVersionString</key><string>\(.*\)</string>.*|\1|p' macOS/Info.plist)
documented=$(sed -n 's/.*Agent-Team-\([0-9][0-9.]*\)-macOS-.*/\1/p' README.md | head -1)
if [ -z "$connector" ] || [ -z "$bundle" ] || [ -z "$documented" ]; then
    echo "Could not read one of the version sources" >&2
    exit 1
fi
if [ "$connector" != "$bundle" ] || [ "$connector" != "$documented" ]; then
    echo "Version mismatch: connector=$connector bundle=$bundle README=$documented" >&2
    exit 1
fi
echo "Static checks passed"
