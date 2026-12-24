#!/usr/bin/env bash
# Configures and builds the C++ core, then runs the Catch2 suite.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
BUILD_TYPE="${BUILD_TYPE:-Debug}"

cmake -S "$ROOT" -B "$BUILD_DIR" -G Ninja -DCMAKE_BUILD_TYPE="$BUILD_TYPE"
cmake --build "$BUILD_DIR" -j "${JOBS:-$(sysctl -n hw.ncpu)}"
ctest --test-dir "$BUILD_DIR" --output-on-failure
