#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

usage() {
    echo "Usage: ./macOS/build.sh [--release [arm64|x86_64]]" >&2
    exit 2
}
host=$(uname -m)
case "$host" in arm64|x86_64) ;; *) usage ;; esac
release=no
case "$#" in
    0) architectures="$host" ;;
    1|2)
        [ "$1" = "--release" ] || usage
        release=yes
        case "${2:-both}" in
            both) architectures="arm64 x86_64" ;;
            arm64|x86_64) architectures="$2" ;;
            *) usage ;;
        esac ;;
    *) usage ;;
esac

work=$(mktemp -d "$PWD/macOS/.build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' macOS/Info.plist)
minimum_os=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" macOS/Info.plist)
mkdir "$work/AgentTeam.iconset"
xcrun swiftc -warnings-as-errors -module-cache-path "$work/cache" macOS/Icon.swift -o "$work/icon"
"$work/icon" "$work/AgentTeam.iconset"
iconutil -c icns "$work/AgentTeam.iconset" -o "$work/AgentTeam.icns"

compile_product() {
    xcrun swiftc -warnings-as-errors -Osize -whole-module-optimization -target "$arch-apple-macosx$minimum_os" \
        -module-cache-path "$work/cache" "$@"
}

# Stage and verify every requested architecture before publishing any of them.
for arch in $architectures; do
    app="$work/$arch/Agent Team.app"
    helper="$app/Contents/Helpers/agent-team-connector"
    launcher="$app/Contents/MacOS/AgentTeam"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
    cp macOS/Info.plist "$app/Contents/Info.plist"
    cp "$work/AgentTeam.icns" "$app/Contents/Resources/"
    compile_product -I Sources/CNative -module-name Connector Sources/ConnectorCore/*.swift \
        Sources/ConnectorCore/Agents/*.swift Sources/Connector/main.swift -o "$helper"
    compile_product -module-name AgentTeamApp Sources/AgentTeamApp/*.swift -o "$launcher"
    codesign --force --sign - --identifier local.agentteam.connector "$helper"
    codesign --force --sign - "$app"
    codesign --verify --strict "$helper"
    codesign --verify --deep --strict "$app"
    for binary in "$launcher" "$helper"; do
        [ -x "$binary" ] && [ "$(xcrun lipo -archs "$binary")" = "$arch" ] || {
            echo "Expected a single $arch executable: $binary" >&2
            exit 1
        }
    done
    if [ "$release" = yes ]; then
        case "$arch" in
            arm64) platform=Apple-Silicon ;;
            x86_64) platform=Intel ;;
        esac
        archive="Agent-Team-$version-macOS-$platform-$arch.zip"
        ditto -c -k --keepParent --norsrc --noextattr --noacl "$app" "$work/$archive"
        ./macOS/check-package.sh "$work/$archive" "$app"
        (cd "$work" && LC_ALL=C shasum -a 256 "$archive" > "$archive.sha256")
        echo "Packaged $archive"
    fi
done

publish_app() {
    source_app="$1"
    target="$2"
    if [ -e "$target" ] || [ -L "$target" ]; then
        [ ! -L "$target" ] && [ -f "$target/Contents/MacOS/AgentTeam" ] || exit 1
        mv "$target" "$work/previous-$3.app"
    fi
    if ! mv "$source_app" "$target"; then
        if [ -d "$work/previous-$3.app" ]; then mv "$work/previous-$3.app" "$target"; fi
        exit 1
    fi
    echo "Built $target"
}

# Keep the root launcher usable on this Mac, even for a cross-only release.
if [ -d "$work/$host/Agent Team.app" ]; then
    if [ "$release" = yes ]; then
        ditto "$work/$host/Agent Team.app" "$work/Agent Team.app"
        publish_app "$work/Agent Team.app" "Agent Team.app" host
    else
        publish_app "$work/$host/Agent Team.app" "Agent Team.app" host
    fi
fi
if [ "$release" = yes ]; then
    for arch in $architectures; do
        mkdir -p "dist/$arch"
        publish_app "$work/$arch/Agent Team.app" "dist/$arch/Agent Team.app" "$arch"
    done
    mv "$work"/*.zip "$work"/*.zip.sha256 dist/
fi
