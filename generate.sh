#!/usr/bin/env bash
cd "$(dirname "$0")"
source ./script/setup.sh

source ./versions.sh

while test $# -gt 0; do
    case $1 in
        --ignore-xcodeproj) shift 1 ;; # nothing to generate: kept for old callers
        *) echo "Unknown option $1"; exit 1 ;;
    esac
done

echo $SWIFT_TOOLCHAIN_VERSION > ./.swift-version

cp Package.swift .swap-Package.swift
sed -i '' "1s|.*|// swift-tools-version: ${SWIFT_PACKAGE_MANAGER_MANIFEST_FORMAT}|" .swap-Package.swift
if ! cmp -s -- .swap-Package.swift Package.swift; then mv -- .swap-Package.swift Package.swift; fi

./script/generate-cmd-help.sh
./script/generate-subcommand-descriptions.sh

