# Map provider decision

## Chosen prototype architecture: Mapbox renderer + Mappls two-wheeler search/routing

### Why Mapbox renders the map

The official Mapbox Flutter SDK uses native GPU-accelerated map rendering, supports Android API 21+, custom styles, vector maps, 3D terrain, 3D fill-extrusion layers and route annotations. It is a strong fit for a custom premium TFT map canvas. The Mapbox Directions API does not document a motorcycle routing profile; its supported profiles are driving-traffic, driving, walking and cycling.

### Why Mappls supplies search and routing

Mappls documents an India-focused two-wheeler/biking route profile, route geometry, route steps, maneuver type/modifier, road names and maneuver coordinates. Autosuggest supports location-biased place search. This better matches an Indian Royal Enfield use case than routing a motorcycle on a car or bicycle profile.

### Why not simply use Mappls Navigation SDK as a Flutter dependency

Mappls advertises a native Android/iOS Navigation SDK with voice turn-by-turn, rerouting, traffic and junction/lane guidance. Its Flutter documentation clearly covers map display, search and routing APIs, but a full Flutter drop-in equivalent of the automotive Navigation SDK is not established in the current Flutter docs. A Kotlin platform bridge or a custom Flutter guidance layer would need to be validated with Mappls. This prototype therefore uses the documented REST biking route + route steps for custom guidance.

### Future comparison

Run a POCO M2 Pro field test with Mapbox 3D rendering and the Mappls Flutter Vector 3D map SDK. Compare building coverage, road labels, night styling, memory, frame-time, tile latency, route alignment and thermal behaviour. If Mappls 3D renders better in Indian cities and remains smooth, migrate the renderer to Mappls while keeping the `MapProvider` boundary.

## Official references

- Mapbox Flutter Maps SDK: https://docs.mapbox.com/flutter/maps/guides/
- Mapbox Directions profiles: https://docs.mapbox.com/api/navigation/directions/
- Mappls Flutter SDK: https://developer.mappls.com/documentation/sdk/flutter-sdk/
- Mappls Route API: https://developer.mappls.com/documentation/sdk/rest-apis/mappls-routing-api/readme/
- Mappls Bike Routing: https://about.mappls.com/api/routes-and-navigation/
- Mappls Navigation SDK: https://about.mappls.com/api/navigation-sdk/
