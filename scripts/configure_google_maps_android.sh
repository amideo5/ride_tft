#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="$ROOT/.env"
MANIFEST="$ROOT/android/app/src/main/AndroidManifest.xml"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Missing .env. Copy .env.example to .env and add GOOGLE_MAPS_ANDROID_API_KEY." >&2
  exit 1
fi
if [[ ! -f "$MANIFEST" ]]; then
  echo "Android manifest not found: $MANIFEST" >&2
  echo "Run this script from a Flutter project with Android enabled." >&2
  exit 1
fi

MAPS_KEY="$(grep -E '^GOOGLE_MAPS_ANDROID_API_KEY=' "$ENV_FILE" | tail -n 1 | cut -d '=' -f2- | tr -d '\r')"
if [[ -z "$MAPS_KEY" || "$MAPS_KEY" == "YOUR_ANDROID_MAPS_SDK_KEY" ]]; then
  echo "Set GOOGLE_MAPS_ANDROID_API_KEY in .env first." >&2
  exit 1
fi

python3 - "$MANIFEST" "$MAPS_KEY" <<'PY'
from pathlib import Path
import re, sys
path = Path(sys.argv[1])
key = sys.argv[2]
text = path.read_text()
meta = f'        <meta-data\n            android:name=\"com.google.android.geo.API_KEY\"\n            android:value=\"{key}\" />'
pattern = r'<meta-data\s+android:name="com\.google\.android\.geo\.API_KEY"\s+android:value="[^"]*"\s*/>'
if re.search(pattern, text):
    text = re.sub(pattern, meta, text, count=1)
else:
    text = re.sub(r'(\s*<application\b[^>]*>)', r'\1\n' + meta, text, count=1)
if 'com.google.android.geo.API_KEY' not in text:
    raise SystemExit('Could not insert Google Maps API metadata into manifest.')

# Ensure the existing Flutter app has network and runtime location permissions.
permissions = [
    '    <uses-permission android:name="android.permission.INTERNET" />',
    '    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />',
    '    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />',
]
missing = [permission for permission in permissions if permission not in text]
if missing:
    app_match = re.search(r'(?m)^([ \t]*)<application\b', text)
    if not app_match:
        raise SystemExit('Could not find the application element to add permissions.')
    indent = app_match.group(1)
    block = ''.join(f'{indent}{permission.strip()}\n' for permission in missing)
    text = text[:app_match.start()] + block + text[app_match.start():]
path.write_text(text)

# google_maps_flutter Android support requires API 24+ in the published plugin.
for build_file in (path.parent.parent.parent / 'build.gradle.kts', path.parent.parent.parent / 'build.gradle'):
    if not build_file.exists():
        continue
    gradle = build_file.read_text()
    def min_sdk_kts(match):
        value = match.group(2).strip()
        if value == 'flutter.minSdkVersion':
            return match.group(1) + '24'
        try:
            return match.group(1) + str(max(24, int(value)))
        except ValueError:
            return match.group(0)

    def min_sdk_groovy(match):
        value = match.group(2).strip()
        if value == 'flutter.minSdkVersion':
            return match.group(1) + '24'
        try:
            return match.group(1) + str(max(24, int(value)))
        except ValueError:
            return match.group(0)

    gradle = re.sub(r'(\bminSdk\s*=\s*)([^\n]+)', min_sdk_kts, gradle)
    gradle = re.sub(r'(\bminSdkVersion\s*=\s*|\bminSdkVersion\s+)([^\s\n]+)', min_sdk_groovy, gradle)
    build_file.write_text(gradle)
PY

echo "Configured Google Maps Android SDK key in AndroidManifest.xml (and minSdk 24 where the Flutter template uses its default)."
echo "Now run: flutter pub get && flutter run"
