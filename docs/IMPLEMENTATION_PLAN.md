# RIDE TFT implementation status

## Included in this expanded prototype

- Landscape immersive Flutter cockpit, responsive for POCO M2 Pro's wide landscape display.
- Mapbox Standard native GPU map renderer, pitched 3D camera, 2D/3D and follow/free controls.
- GPS speed/heading and active-session distance/time/max/average speed.
- Mappls autosuggest destination search.
- Mappls two-wheeler (`biking`) route calculation with route steps and GeoJSON geometry.
- Route line drawn over the map, turn banner, GPS-proximity step progression and conservative off-route reroute.
- Open-Meteo current temperature display.
- Locally persisted ride summary history.

## Still required before calling it production-ready

1. Test Mappls account entitlement, REST-key authentication, response schema and quotas using the user's own key.
2. Validate Mapbox 3D building coverage and frame-time on the actual POCO M2 Pro. Consider Mappls Flutter Vector 3D map renderer if its 3D coverage and visual design outperform Mapbox on the device.
3. Replace direct Mappls REST calls from the APK with a backend proxy before public distribution.
4. Add Android foreground-service location recording, process-death recovery, route breadcrumb persistence and GPX export.
5. Add voice instructions and test instruction timing, route-step parsing and off-route thresholds on controlled routes.
6. Add Android MediaSession controls and headset handling.
7. Confirm Royal Enfield exact model/year and compatible read-only OBD/BLE telemetry hardware before implementing ECU data.
8. Add automated tests for API parsing, polyline geometry, GPS smoothing, route progress and rerouting.
9. Run sustained thermal, sunlight, vibration, charging and GPS tests on the mounted phone.

## Safety

GPS speed is advisory only. The factory speedometer remains authoritative. The prototype is not a certified instrument cluster or safety-rated navigation product.
