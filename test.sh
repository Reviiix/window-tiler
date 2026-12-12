#!/usr/bin/env bash
cd "$(dirname "$0")"
source ./script/setup.sh

export SWIFTPM_WARNINGS_AS_ERRORS=1
./build-debug.sh
./swift-test.sh

./.debug/window-tiler -h > /dev/null
./.debug/window-tiler --help > /dev/null
./.debug/window-tiler -v | grep -q "0.0.0-SNAPSHOT SNAPSHOT"
./.debug/window-tiler --version | grep -q "0.0.0-SNAPSHOT SNAPSHOT"

./lint.sh
./generate.sh
./script/check-uncommitted-files.sh

echo
echo "✅ All tests have passed successfully"
