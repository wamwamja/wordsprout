#!/usr/bin/env bash
# Builds libwordsprout.dylib and embeds it into the Flutter macOS app bundle.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
DYLIB="$BUILD_DIR/core/libwordsprout.dylib"
TARGET_DIR="$ROOT/app/macos/Frameworks"
TARGET="$TARGET_DIR/libwordsprout.dylib"

ARCHS="${CMAKE_OSX_ARCHITECTURES:-arm64;x86_64}"
cmake -S "$ROOT" -B "$BUILD_DIR" -G Ninja \
  -DCMAKE_BUILD_TYPE="${BUILD_TYPE:-Debug}" \
  -DCMAKE_OSX_ARCHITECTURES="$ARCHS" >/dev/null
cmake --build "$BUILD_DIR" --target wordsprout -j "${JOBS:-$(sysctl -n hw.ncpu)}" >/dev/null

mkdir -p "$TARGET_DIR"
cp "$DYLIB" "$TARGET"
install_name_tool -id @rpath/libwordsprout.dylib "$TARGET"

# The checked-in project already embeds the dylib. A clean CI runner does
# not need the xcodeproj gem to patch a project that is already configured.
if grep -q 'libwordsprout.dylib in Embed Core' "$ROOT/app/macos/Runner.xcodeproj/project.pbxproj"; then
  exit 0
fi

# Add an Embed Frameworks copy phase the first time. The core is loaded by
# dart:ffi from the app bundle, not linked into the Runner executable.
if ! ruby -e 'require "xcodeproj"' >/dev/null 2>&1; then
  if POD_BIN="$(command -v pod)"; then
    POD_GEM_HOME="$(sed -n 's/^GEM_HOME="\(.*\)" exec.*$/\1/p' "$POD_BIN")"
    if [[ -n "$POD_GEM_HOME" ]]; then
      export GEM_HOME="$POD_GEM_HOME"
    fi
  fi
fi
/usr/bin/ruby - "$ROOT/app/macos/Runner.xcodeproj" <<'RUBY'
require 'xcodeproj'

project_path = ARGV[0]
project = Xcodeproj::Project.open(project_path)
target = project.targets.find { |item| item.name == 'Runner' }
abort('Runner target not found') unless target

group = project.main_group.children.find do |child|
  child.is_a?(Xcodeproj::Project::Object::PBXGroup) && child.display_name == 'Frameworks'
end
group ||= project.main_group.new_group('Frameworks', 'Frameworks')

file_ref = group.files.find { |file| file.path == 'libwordsprout.dylib' }
file_ref ||= group.new_file('libwordsprout.dylib')

phase = target.copy_files_build_phases.find { |item| item.name == 'Embed Core' }
unless phase
  phase = target.new_copy_files_build_phase('Embed Core')
  phase.dst_subfolder_spec = Xcodeproj::Constants::COPY_FILES_BUILD_PHASE_DESTINATIONS[:frameworks]
end

unless phase.files_references.include?(file_ref)
  build_file = phase.add_file_reference(file_ref, true)
  build_file.settings = {
    'ATTRIBUTES' => ['CodeSignOnCopy', 'RemoveHeadersOnCopy']
  }
end

project.save
puts 'Embedded libwordsprout.dylib into Runner (Embed Core phase)'
RUBY
