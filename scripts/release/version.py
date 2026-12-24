"""Apply the release tag to every binary in the current checkout."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[2]
tag = sys.argv[1] if len(sys.argv) == 2 else ""
if not re.fullmatch(r"v[1-9][0-9]{0,2}\.(?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,2})", tag):
    sys.exit("Expected a stable version tag such as v1.6.4 (components 0–999)")
version = tag[1:]
major, minor, patch = map(int, version.split("."))
code = major * 1_000_000 + minor * 1_000 + patch

# Keep the script idempotent. Refuse to publish with stale fields after a refactor.
fields = {
    "app/pubspec.yaml": (r"^version: [\d.]+\+\d+$", f"version: {version}+{code}"),
    "tv/pubspec.yaml": (r"^version: [\d.]+\+\d+$", f"version: {version}+{code}"),
    "CMakeLists.txt": (r"^    VERSION [\d.]+$", f"    VERSION {version}"),
    "app/lib/core/core_client.dart": (r"versionPointer = '[\d.]+'", f"versionPointer = '{version}'"),
    "app/android/app/src/main/kotlin/com/wordsprout/android/CoreHost.kt": (
        r'const val VERSION = "[\d.]+"', f'const val VERSION = "{version}"'),
    "core/src/c_api/ffi.cpp": (r'ws_core_version\(void\) \{ return "[\d.]+"',
                               f'ws_core_version(void) {{ return "{version}"'),
    "tests/c_api_test.cpp": (r'ws_core_version\(\)\) == "[\d.]+"',
                             f'ws_core_version()) == "{version}"'),
}
updates = {}
for name, (pattern, replacement) in fields.items():
    path = root / name
    content, count = re.subn(pattern, replacement, path.read_text(encoding="utf-8"), flags=re.M)
    if count != 1:
        sys.exit(f"Expected one version in {name}, found {count}")
    updates[path] = content
for path, content in updates.items():
    path.write_text(content, encoding="utf-8")
print(version)
