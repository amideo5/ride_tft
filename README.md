# RIDE TFT — Flutter motorcycle cockpit (Poco M2 Pro target)

A landscape Android motorcycle cockpit prototype for a Royal Enfield rider, designed around the POCO M2 Pro's 6.67-inch 20:9 display (landscape approximately 2400 × 1080 logical-pixel ratio; actual usable space depends on Android display scaling and system insets).

## Current implementation

- Locks to landscape and immersive sticky display mode.
- Responsive TFT layout: speed/ride panel, large map canvas, compass/telemetry panel and bottom media/ride strip.
- Mapbox Standard native map renderer, GPU accelerated, with pitched 3D camera and Standard-style 3D objects enabled where map coverage/style supports them.
- 2D/3D camera toggle, follow/free camera.
- GPS speed, heading and distance accumulation while app is active.
- Destination autosuggest using Mappls Search REST API.
- Two-wheeler route calculation using Mappls `route_adv/biking` REST endpoint, with route steps and GeoJSON route geometry.
- Route line drawn over the Mapbox map.
- Custom turn instruction banner, distance to next maneuver and step progression based on GPS proximity.
- Conservative off-route detection and throttled route recalculation.
- Weather temperature from Open-Meteo (no API key for non-commercial use; review its terms before commercial use).
- Local ride summary history using SharedPreferences.
- Manual ride start/end, session duration, average/max speed and distance.
- Music widget UI preview (not yet connected to Android MediaSession / Spotify / YouTube Music).
- Bike RPM/gear/fuel fields are explicitly placeholders; no Royal Enfield ECU/OBD adapter is integrated.

## Map architecture decision

This is a deliberate hybrid:

1. **Mapbox Maps Flutter** renders the premium, pitched 3D map. It is a native GPU-accelerated map renderer with custom styles, terrain/building layers and route overlays.
2. **Mappls Search + Biking Routing REST APIs** provide India-focused place suggestions and a two-wheeler route profile. Mappls documents `biking` as its two-wheeler profile and returns route geometry, route legs and maneuver steps when `steps=true`.
3. The app currently implements basic maneuver progression and off-route rerouting itself from Mappls route steps. It is not Mappls' licensed automotive Navigation SDK, and should be treated as a development navigation implementation until tested against real riding routes and Mappls terms/support.

Mapbox Directions does not provide a motorcycle-specific routing profile (its documented profiles are driving, driving-traffic, walking and cycling), which is why Mappls is used for route calculation rather than Mapbox Directions.

## POCO M2 Pro considerations

The POCO M2 Pro uses Snapdragon 720G / Adreno 618 and was sold in 4 GB and 6 GB RAM variants. It should be suitable for a prototype, but it is an older device. Start with 3D pitch around 45–55 degrees, avoid excessive Flutter blur/animation, and test sustained heat while charging and navigating. Keep the factory motorcycle speedometer as the authoritative instrument; phone GPS speed can lag or become inaccurate in poor reception.

## Requirements

- Flutter 3.38.1+ and Dart 3.10+.
- Android 7/API 24+ is the stated minimum in this project; confirm the phone's actual Android/MIUI build.
- Google Play services and location services enabled.
- Network access for online maps, search, route and weather.

## Setup

1. Create a Mapbox account and a **public** token beginning `pk.`. Enable only the public scopes needed to load styles/tiles. Do not put a secret `sk.` token in the app.
2. Create a Mappls developer account and obtain a REST API key with **Autosuggest/Search** and **Routing (biking/two-wheeler)** access enabled. The key used here is the REST credential from the Mappls console, not the Mappls Navigation SDK Android/iOS licence files.
3. For personal testing only, pass the keys as Dart defines:

```bash
flutter run \
  --dart-define=MAPBOX_ACCESS_TOKEN=pk.eyJ1IjoiYXJ5YW50cnZkMjIiLCJhIjoiY213NnBzMmwwMG1jZzMwcjF3MDQ2YWJpdyJ9.7tITBMKKnsanWYHoXOdh_A \
  --dart-define=MAPPLS_REST_KEY=YOUR_MAPPLS_REST_KEY
```

Build APK:

```bash
flutter build apk --release \
  --dart-define=MAPBOX_ACCESS_TOKEN=pk.YOUR_MAPBOX_PUBLIC_TOKEN \
  --dart-define=MAPPLS_REST_KEY=YOUR_MAPPLS_REST_KEY
```

The same two defines are required when building a release. If you use Android Studio/VS Code, add them to the Flutter run configuration's additional args.

### Key security

- Mapbox `pk.` public token is designed for client apps; restrict it in the Mapbox account where possible.
- A Mappls REST key embedded in an APK can be extracted. This is acceptable only for a private prototype with a restricted/test key and usage limits. Before public distribution, move Mappls REST calls behind a small backend/proxy and keep the Mappls secret on the server. Do not commit either key to Git.
- Open-Meteo needs no key for non-commercial use.

## Generate the Android project

The ZIP contains a bootstrap script that creates the native Android shell, copies the Dart source and runs `flutter pub get`:

```bash
chmod +x bootstrap.sh
./bootstrap.sh ride_tft_app
cd ride_tft_app
flutter run \
  --dart-define=MAPBOX_ACCESS_TOKEN=pk.YOUR_MAPBOX_PUBLIC_TOKEN \
  --dart-define=MAPPLS_REST_KEY=YOUR_MAPPLS_REST_KEY
```

## Important functional limits

- Ride tracking and GPS updates currently run while the cockpit process is active; this is not yet a hardened Android foreground-service recorder for process death/background operation.
- Ride history stores trip summaries, not a complete breadcrumb/GPX route replay.
- Turn-by-turn is a custom client implementation using Mappls route steps. Voice prompts, lane-level guidance, Mappls Junction View SDK, traffic-aware live rerouting and offline navigation are not included.
- Music controls are still visual preview controls. Android MediaSession/notification-listener integration is a separate native Android integration.
- Royal Enfield RPM, gear, fuel, engine temperature and TPMS are not available from phone GPS. They require a model/year-compatible read-only adapter and verified ECU protocol.
- Weather currently displays current temperature only.
- The map's 3D building coverage varies by location and zoom; a 3D camera angle does not guarantee every building is modelled.

This is a development prototype, not a certified vehicle instrument cluster or safety-rated navigation system. Keep the phone securely mounted, do not interact with it while moving, obey road signs, and retain the bike's factory instrument cluster as authoritative.

## Website app-store release updates

When a GitHub Release is published, `.github/workflows/notify-website-store.yml` dispatches a `ride-tft-release` event to `amideo5/amideo5.github.io`. Configure the `WEBSITE_REPOSITORY_DISPATCH_TOKEN` Actions secret as a fine-grained personal access token restricted to that website repository with **Actions: write** permission. The website separately needs its `RIDE_TFT_RELEASE_TOKEN` secret, restricted to this repository with **Contents: read**, to fetch the latest private release and APK metadata.
