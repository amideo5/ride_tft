#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET_DIR="${1:-ride_tft_app}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "Flutter is not installed or is not on PATH." >&2
  exit 1
fi
if [ -e "$TARGET_DIR" ]; then
  echo "Target already exists: $TARGET_DIR" >&2
  exit 1
fi

flutter create --platforms=android --org com.ridetft "$TARGET_DIR"
cp -R "$ROOT_DIR/lib" "$TARGET_DIR/"
cp "$ROOT_DIR/pubspec.yaml" "$TARGET_DIR/pubspec.yaml"
cp "$ROOT_DIR/.env.example" "$TARGET_DIR/.env.example"
cp "$ROOT_DIR/.env.example" "$TARGET_DIR/.env"
mkdir -p "$TARGET_DIR/scripts"
cp "$ROOT_DIR/scripts/configure_google_maps_android.sh" "$TARGET_DIR/scripts/configure_google_maps_android.sh"
chmod +x "$TARGET_DIR/scripts/configure_google_maps_android.sh"

python3 - "$TARGET_DIR/android/app/src/main/AndroidManifest.xml" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
perms = [
 '    <uses-permission android:name="android.permission.INTERNET" />',
 '    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />',
 '    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />',
]
for perm in perms:
    if perm not in text:
        text = text.replace('    <application', perm + '\n\n    <application', 1)
path.write_text(text)
PY

cd "$TARGET_DIR"
flutter pub get

echo
echo "Project created at: $TARGET_DIR"
echo "Add your keys to .env, then run: ./scripts/configure_google_maps_android.sh"
echo "After that run: flutter run"
