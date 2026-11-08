#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET_DIR="${1:-ride_tft_app}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "Flutter is not installed or is not on PATH. Install Flutter 3.38.1+ first." >&2
  exit 1
fi

if [ -e "$TARGET_DIR" ]; then
  echo "Target already exists: $TARGET_DIR" >&2
  echo "Choose a new folder name or move the existing folder." >&2
  exit 1
fi

flutter create --platforms=android --org com.ridetft "$TARGET_DIR"
cp -R "$ROOT_DIR/lib" "$TARGET_DIR/"
cp "$ROOT_DIR/pubspec.yaml" "$TARGET_DIR/pubspec.yaml"

python3 - "$TARGET_DIR/android/app/src/main/AndroidManifest.xml" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text()
permissions = [
    '    <uses-permission android:name="android.permission.INTERNET" />',
    '    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />',
    '    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />',
    '    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />',
]
for permission in permissions:
    if permission not in text:
        text = text.replace('    <application', permission + '\n\n    <application', 1)
path.write_text(text)
PY

(
  cd "$TARGET_DIR"
  flutter pub get
)

echo
printf 'Project created: %s\n' "$TARGET_DIR"
echo "Next: cd '$TARGET_DIR'"
echo 'Then: flutter run --dart-define=MAPBOX_ACCESS_TOKEN=pk.YOUR_PUBLIC_TOKEN'
