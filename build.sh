#!/bin/sh
# Builds and signs KVMory.app.
#   ./build.sh                 sign with your first code-signing certificate
#   ./build.sh "Apple Development: Name (TEAMID)"   sign with this one
#   ./build.sh -               sign ad hoc (macOS asks for permissions again after each build)
set -e
cd "$(dirname "$0")"

identity="${1:-$KVMORY_IDENTITY}"
if [ -z "$identity" ]; then
    identity=$(security find-identity -v -p codesigning | sed -n 's/^ *1) [0-9A-F]* "\(.*\)"$/\1/p')
    if [ -z "$identity" ]; then
        echo "No code-signing certificate found; signing ad hoc." >&2
        identity=-
    fi
fi

make clean
make IDENTITY="$identity"
codesign --verify --strict KVMory.app
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' KVMory.app/Contents/Info.plist)
echo "Built KVMory $version, signed by: $identity"
