# RIDE TFT — Google Maps edition

Landscape motorcycle cockpit prototype for Android / Poco M2 Pro.

## Provider architecture

- **Google Maps Flutter SDK** renders the live map, road labels, buildings and map gestures. The map defaults to a flat 2D view; 3D camera tilt remains available through the perspective toggle.
- **Google Places API (New)** provides Indian place/address autocomplete.
- **Google Routes API** computes motorcycle routes with `TWO_WHEELER` for India.
- **Geolocator** supplies live GPS and speed; **flutter_compass** supplies the device's physical compass heading while stationary or moving slowly.
- The app draws the Google route polyline over Google Maps and renders step instructions in its own TFT overlay.

Google's two-wheeler route mode is available in India, but is beta and billed at a higher rate than standard routing. It can sometimes return unsuitable motorcycle paths. Keep road-sign and rider judgement primary. This app is a prototype guidance layer, not Google's Navigation SDK or a safety-certified navigation product.

## Google Cloud setup

Create/select a Google Cloud project, attach a billing account, and enable:

1. **Maps SDK for Android**
2. **Places API (New)**
3. **Routes API**

Create two API keys (recommended):

### Android map key

- Restrict application to **Android apps**.
- Add your package name and signing SHA-1 (get it with `cd android && ./gradlew signingReport`).
- Restrict APIs to **Maps SDK for Android**.
- Put it in `.env` as `GOOGLE_MAPS_ANDROID_API_KEY`.

### REST key

- Restrict APIs to **Places API (New)** and **Routes API**.
- Direct REST calls from a mobile client cannot be protected with Android app restrictions in the same way as the native Maps SDK key. This prototype reads it from `.env`, which is bundled in the APK and can be extracted. For public/release distribution, move Places/Routes calls to a small backend and keep the REST key server-side. Set quotas and budget alerts in Google Cloud.
- Put it in `.env` as `GOOGLE_MAPS_REST_API_KEY`.

Google requires billing to be enabled for Maps Platform APIs. Usage is pay-as-you-go; India pricing and per-SKU free usage thresholds are published in the official pricing table. Do not assume all use is free. The two-wheeler Routes mode is beta and billed at a higher rate; display its warning and validate routes against road signs and local restrictions.

## Configure Android and run

1. Copy `.env.example` to `.env` and fill in the two keys.
2. From the project root, run once:

```bash
chmod +x scripts/configure_google_maps_android.sh
./scripts/configure_google_maps_android.sh
```

3. Then use the normal workflow:

```bash
flutter pub get
flutter run
```

The configure script inserts/updates `com.google.android.geo.API_KEY` in `android/app/src/main/AndroidManifest.xml` from `.env`. The live map key is therefore available to the native Maps SDK without `--dart-define` arguments. The REST key is loaded by `flutter_dotenv`.

## Sensor and rendering changes

- Uses Android fused location provider with navigation accuracy, a 750 ms requested interval and 1 m distance filter. Android/GNSS hardware may still deliver about one fix per second; the requested interval is not a guaranteed sensor rate.
- Uses a recent cached fix immediately, then requests a fresh fix while keeping the stream active.
- Speed values are smoothed with quicker acceleration response; implausible GPS jumps are excluded from trip distance.
- Uses GPS course while moving and compass sensor heading while stationary/slow.
- Limits Flutter dashboard rebuilds to 5 FPS and map camera moves to meaningful changes (about 450 ms minimum cadence) to avoid flooding the UI/native map renderer.
- Off-route checks are accuracy-gated, limited to at most once every two seconds, and route requests are rate-limited.

Actual GPS cadence depends on the phone's GNSS, Google Play services, battery mode, sky visibility and Android background limits. A phone's GPS speed is not a substitute for the motorcycle's factory speedometer.

## Notes

- Mapbox and Mappls dependencies/endpoints are removed from the source.
- Weather still uses Open-Meteo; ride summaries remain local with SharedPreferences.
- Ride history can share a generated ride-stats image through Android's share sheet.
- Local music supports saved in-app playlists, repeat and shuffle; the phone-media tab controls supported Android media sessions.
- Bike RPM/gear/fuel remain UI placeholders until bike telemetry hardware is connected.
