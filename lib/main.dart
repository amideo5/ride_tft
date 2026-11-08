import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'dart:ui' as ui;
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

// Loaded from the local .env asset before runApp().
late final String _mapboxToken;
late final String _mapplsRestKey;
const _accent = Color(0xFF70D7FF);
const _bg = Color(0xFF070B10);
const _panel = Color(0xFF111A23);
const _panel2 = Color(0xFF17232E);
const _muted = Color(0xFF8799A8);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // .env is optional so the app can still launch in preview mode before keys
  // are configured. Once .env is populated, plain `flutter run` uses them.
  await dotenv.load(fileName: '.env', isOptional: true);
  _mapboxToken = dotenv.env['MAPBOX_ACCESS_TOKEN']?.trim() ?? '';
  _mapplsRestKey = dotenv.env['MAPPLS_REST_KEY']?.trim() ?? '';

  if (_mapboxToken.isNotEmpty) {
    MapboxOptions.setAccessToken(_mapboxToken);
  }
  SystemChrome.setPreferredOrientations(const [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: _bg,
      systemNavigationBarIconBrightness: Brightness.light,
      statusBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const RideTftApp());
}

class RideTftApp extends StatelessWidget {
  const RideTftApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'RIDE TFT',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: _bg,
        colorScheme: const ColorScheme.dark(
          primary: _accent,
          surface: _panel,
          onSurface: Colors.white,
        ),
        useMaterial3: true,
        fontFamily: 'Roboto',
      ),
      home: const CockpitScreen(),
    );
  }
}

class CockpitScreen extends StatefulWidget {
  const CockpitScreen({super.key});

  @override
  State<CockpitScreen> createState() => _CockpitScreenState();
}

class _CockpitScreenState extends State<CockpitScreen> {
  MapboxMap? _map;
  PolylineAnnotationManager? _routeLineManager;
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _suggestions = [];
  List<Map<String, dynamic>> _history = [];
  List<RouteStep> _routeSteps = [];
  List<Position> _routeCoordinates = [];
  int _stepIndex = 0;
  String? _destinationName;
  String? _destinationEloc;
  String? _weatherText;
  bool _weatherLoading = false;
  bool _searching = false;
  bool _routeLoading = false;
  bool _navigating = false;
  double? _routeDistanceMeters;
  double? _routeDurationSeconds;
  DateTime? _lastRerouteAt;
  StreamSubscription<geo.Position>? _positionSubscription;
  Timer? _clockTimer;
  DateTime? _rideStartedAt;
  geo.Position? _lastPosition;
  geo.Position? _position;

  double _speedKmh = 0;
  double _maxSpeedKmh = 0;
  double _tripMeters = 0;
  int _rideSeconds = 0;
  bool _gpsAvailable = false;
  bool _locationPermissionDenied = false;
  bool _followRide = true;
  bool _is3d = true;
  bool _isPlaying = false;
  int _trackIndex = 0;

  static final _demoCenter = Position(77.5946, 12.9716);
  static const _tracks = [
    ('Midnight City', 'M83 · Hurry Up, We’re Dreaming'),
    ('Nightcall', 'Kavinsky · OutRun'),
    ('A Moment Apart', 'ODESZA · A Moment Apart'),
  ];

  @override
  void initState() {
    super.initState();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_rideStartedAt != null && mounted) {
        setState(
          () => _rideSeconds = DateTime.now()
              .difference(_rideStartedAt!)
              .inSeconds,
        );
      }
    });
    _startGps();
    _loadHistory();
    _loadWeather();
  }

  @override
  void dispose() {
    _positionSubscription?.cancel();
    _clockTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _startGps() async {
    try {
      final serviceEnabled = await geo.Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) setState(() => _gpsAvailable = false);
        return;
      }

      var permission = await geo.Geolocator.checkPermission();
      if (permission == geo.LocationPermission.denied) {
        permission = await geo.Geolocator.requestPermission();
      }
      if (permission == geo.LocationPermission.denied ||
          permission == geo.LocationPermission.deniedForever) {
        if (mounted) setState(() => _locationPermissionDenied = true);
        return;
      }

      _positionSubscription?.cancel();
      _positionSubscription =
          geo.Geolocator.getPositionStream(
            locationSettings: const geo.LocationSettings(
              accuracy: geo.LocationAccuracy.bestForNavigation,
              distanceFilter: 2,
            ),
          ).listen(
            _onPosition,
            onError: (_) {
              if (mounted) setState(() => _gpsAvailable = false);
            },
          );
    } catch (_) {
      if (mounted) setState(() => _gpsAvailable = false);
    }
  }

  void _onPosition(geo.Position position) {
    if (!mounted) return;
    final rawSpeed = position.speed.isFinite
        ? math.max(0.0, position.speed * 3.6).toDouble()
        : 0.0;
    final previousSpeed = _speedKmh;
    final smoothedSpeed = _position == null
        ? rawSpeed
        : (previousSpeed * 0.65) + (rawSpeed * 0.35);

    if (_rideStartedAt != null && _lastPosition != null) {
      final delta = geo.Geolocator.distanceBetween(
        _lastPosition!.latitude,
        _lastPosition!.longitude,
        position.latitude,
        position.longitude,
      );
      // Discard implausible GPS jumps; distance is only accumulated during an active ride.
      if (delta >= 1 && delta <= 100 && smoothedSpeed >= 2) {
        _tripMeters += delta;
      }
    }

    setState(() {
      _position = position;
      _lastPosition = position;
      _gpsAvailable = true;
      _locationPermissionDenied = false;
      _speedKmh = smoothedSpeed;
      _maxSpeedKmh = math.max(_maxSpeedKmh, smoothedSpeed).toDouble();
    });

    if (_weatherText == null) unawaited(_loadWeather());
    _updateNavigationProgress(position);

    if (_followRide && _map != null) {
      unawaited(
        _map!.setCamera(
          CameraOptions(
            center: Point(
              coordinates: Position(position.longitude, position.latitude),
            ),
            zoom: 16.2,
            pitch: _is3d ? 55 : 0,
            bearing: position.heading.isFinite && position.heading >= 0
                ? position.heading
                : 0,
          ),
        ),
      );
    }
  }

  Future<void> _onMapCreated(MapboxMap mapboxMap) async {
    _map = mapboxMap;
    _routeLineManager = await mapboxMap.annotations
        .createPolylineAnnotationManager();
    try {
      await mapboxMap.style.setStyleImportConfigProperty(
        "basemap",
        "lightPreset",
        "night",
      );
      await mapboxMap.style.setStyleImportConfigProperty(
        "basemap",
        "show3dObjects",
        true,
      );
    } catch (_) {
      // Keep the default Standard style if the current style build lacks this config.
    }
    final p = _position;
    final center = p == null ? _demoCenter : Position(p.longitude, p.latitude);
    await mapboxMap.setCamera(
      CameraOptions(
        center: Point(coordinates: center),
        zoom: 15.8,
        pitch: _is3d ? 55 : 0,
        bearing: p?.heading ?? 0,
      ),
    );
  }

  Future<void> _togglePerspective() async {
    setState(() => _is3d = !_is3d);
    final map = _map;
    if (map != null) {
      await map.setCamera(CameraOptions(pitch: _is3d ? 55 : 0));
    }
  }

  void _toggleRide() {
    setState(() {
      if (_rideStartedAt == null) {
        _rideStartedAt = DateTime.now();
        _rideSeconds = 0;
        _tripMeters = 0;
        _maxSpeedKmh = _speedKmh;
        _lastPosition = _position;
      } else {
        final ended = DateTime.now();
        _history.insert(0, {
          'date': ended.toIso8601String(),
          'durationSeconds': _rideSeconds,
          'distanceMeters': _tripMeters,
          'averageSpeed': _rideSeconds > 0
              ? (_tripMeters / _rideSeconds * 3.6)
              : 0,
          'maxSpeed': _maxSpeedKmh,
          'destination': _destinationName ?? 'Free ride',
        });
        if (_history.length > 50) _history = _history.take(50).toList();
        _saveHistory();
        _rideStartedAt = null;
        _lastPosition = null;
      }
    });
  }

  Future<void> _loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('ride_history_v1');
    if (raw == null) return;
    try {
      final decoded = jsonDecode(raw) as List;
      if (mounted)
        setState(
          () => _history = decoded
              .cast<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList(),
        );
    } catch (_) {}
  }

  Future<void> _saveHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ride_history_v1', jsonEncode(_history));
  }

  Future<void> _loadWeather() async {
    final pos = _position;
    if (pos == null || _weatherLoading) return;
    _weatherLoading = true;
    try {
      final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
        'latitude': pos.latitude.toString(),
        'longitude': pos.longitude.toString(),
        'current': 'temperature_2m,precipitation,weather_code,wind_speed_10m',
        'timezone': 'auto',
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return;
      final current = (jsonDecode(response.body)['current'] as Map)
          .cast<String, dynamic>();
      final temp = (current['temperature_2m'] as num?)?.round();
      if (mounted && temp != null) setState(() => _weatherText = '${temp}°C');
    } catch (_) {
    } finally {
      _weatherLoading = false;
    }
  }

  Future<void> _openDestinationSearch() async {
    if (_mapplsRestKey.isEmpty) {
      _showMessage(
        'Add MAPPLS_REST_KEY to enable India two-wheeler search and routing.',
      );
      return;
    }
    _searchController.clear();
    _suggestions = [];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, dialogSetState) {
          Future<void> search(String query) async {
            if (query.trim().length < 2) {
              dialogSetState(() => _suggestions = []);
              return;
            }
            dialogSetState(() => _searching = true);
            try {
              final uri = Uri.https(
                'search.mappls.com',
                '/search/places/autosuggest/json',
                {
                  'query': query.trim(),
                  'access_token': _mapplsRestKey,
                  if (_position != null)
                    'location':
                        '${_position!.latitude},${_position!.longitude}',
                },
              );
              final response = await http
                  .get(uri)
                  .timeout(const Duration(seconds: 12));
              if (response.statusCode != 200)
                throw Exception(
                  'Mappls search returned ${response.statusCode}',
                );
              final body = jsonDecode(response.body);
              final list = body is List
                  ? body
                  : (body['suggestedLocations'] ??
                            body['suggestions'] ??
                            body['results'] ??
                            [])
                        as List;
              dialogSetState(
                () => _suggestions = list
                    .whereType<Map>()
                    .map((e) => Map<String, dynamic>.from(e))
                    .toList(),
              );
            } catch (e) {
              _showMessage('Search failed: $e');
            } finally {
              dialogSetState(() => _searching = false);
            }
          }

          return AlertDialog(
            backgroundColor: _panel,
            title: const Text(
              'DESTINATION',
              style: TextStyle(letterSpacing: 1.5, fontWeight: FontWeight.w900),
            ),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: _searchController,
                    autofocus: true,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      hintText: 'Search place or address',
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.search),
                        onPressed: () => search(_searchController.text),
                      ),
                      filled: true,
                      fillColor: _panel2,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: search,
                    onSubmitted: search,
                  ),
                  const SizedBox(height: 8),
                  if (_searching) const LinearProgressIndicator(minHeight: 2),
                  SizedBox(
                    height: 240,
                    child: ListView.builder(
                      itemCount: _suggestions.length,
                      itemBuilder: (_, i) {
                        final item = _suggestions[i];
                        final name =
                            (item['placeName'] ??
                                    item['place_name'] ??
                                    item['placeAddress'] ??
                                    item['name'] ??
                                    'Suggested place')
                                .toString();
                        final address =
                            (item['placeAddress'] ?? item['address'] ?? '')
                                .toString();
                        final eloc =
                            (item['eLoc'] ??
                                    item['eloc'] ??
                                    item['mapplsPin'] ??
                                    '')
                                .toString();
                        return ListTile(
                          dense: true,
                          leading: const Icon(
                            Icons.location_on_outlined,
                            color: _accent,
                          ),
                          title: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            address,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: eloc.isEmpty
                              ? null
                              : () async {
                                  Navigator.pop(dialogContext);
                                  await _calculateBikeRoute(name, eloc);
                                },
                        );
                      },
                    ),
                  ),
                  const Text(
                    'Powered by Mappls. Choose a result to calculate a two-wheeler route.',
                    style: TextStyle(color: _muted, fontSize: 10),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('CANCEL'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _calculateBikeRoute(String name, String destinationEloc) async {
    final origin = _position;
    if (origin == null) {
      _showMessage('Waiting for a GPS fix before calculating the route.');
      return;
    }
    setState(() {
      _routeLoading = true;
      _destinationName = name;
    });
    try {
      final coordinates =
          '${origin.longitude},${origin.latitude};$destinationEloc';
      final uri = Uri.https(
        'route.mappls.com',
        '/route/direction/route_adv/biking/$coordinates',
        {
          'access_token': _mapplsRestKey,
          'steps': 'true',
          'geometries': 'geojson',
        },
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200)
        throw Exception(
          'Route API returned ${response.statusCode}: ${response.body}',
        );
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final routes = body['routes'] as List?;
      if (routes == null || routes.isEmpty)
        throw Exception('No motorcycle route found.');
      final route = Map<String, dynamic>.from(routes.first as Map);
      final geometry = route['geometry'];
      List<Position> points = [];
      if (geometry is Map && geometry['coordinates'] is List) {
        points = (geometry['coordinates'] as List)
            .whereType<List>()
            .map(
              (p) =>
                  Position((p[0] as num).toDouble(), (p[1] as num).toDouble()),
            )
            .toList();
      }
      final steps = <RouteStep>[];
      final legs = route['legs'] as List? ?? [];
      for (final leg in legs) {
        for (final raw in ((leg as Map)['steps'] as List? ?? [])) {
          final step = Map<String, dynamic>.from(raw as Map);
          final maneuver = Map<String, dynamic>.from(
            (step['maneuver'] as Map?) ?? {},
          );
          final loc = maneuver['location'] as List?;
          if (loc == null || loc.length < 2) continue;
          steps.add(
            RouteStep(
              instruction: _instruction(
                maneuver['type']?.toString(),
                maneuver['modifier']?.toString(),
                step['name']?.toString(),
              ),
              roadName: (step['name'] ?? '').toString(),
              distanceMeters: (step['distance'] as num?)?.toDouble() ?? 0,
              location: Position(
                (loc[0] as num).toDouble(),
                (loc[1] as num).toDouble(),
              ),
              type: (maneuver['type'] ?? 'turn').toString(),
              modifier: (maneuver['modifier'] ?? '').toString(),
            ),
          );
        }
      }
      if (points.length < 2)
        throw Exception('Route geometry was missing from the response.');
      _routeLineManager ??= await _map?.annotations
          .createPolylineAnnotationManager();
      await _routeLineManager?.deleteAll();
      await _routeLineManager?.create(
        PolylineAnnotationOptions(
          geometry: LineString(coordinates: points),
          lineColor: 0xFF36CFFF,
          lineWidth: 6,
          lineOpacity: 0.95,
        ),
      );
      setState(() {
        _routeCoordinates = points;
        _routeSteps = steps;
        _stepIndex = steps.length > 1 ? 1 : 0;
        _destinationEloc = destinationEloc;
        _destinationName = name;
        _routeDistanceMeters = (route['distance'] as num?)?.toDouble();
        _routeDurationSeconds = (route['duration'] as num?)?.toDouble();
        _navigating = true;
        _followRide = true;
      });
      if (points.isNotEmpty) {
        await _map?.setCamera(
          CameraOptions(
            center: Point(coordinates: points.first),
            zoom: 15.8,
            pitch: _is3d ? 55 : 0,
          ),
        );
      }
      _showMessage(
        'Two-wheeler route ready. Follow road signs and ride safely.',
      );
    } catch (e) {
      _showMessage('Could not calculate route: $e');
    } finally {
      if (mounted) setState(() => _routeLoading = false);
    }
  }

  String _instruction(String? type, String? modifier, String? road) {
    final t = (type ?? '').toLowerCase();
    final m = (modifier ?? '').replaceAll('_', ' ').toLowerCase();
    final r = (road ?? '').trim();
    String action;
    if (t == 'depart')
      action = 'Continue';
    else if (t == 'arrive')
      action = 'Arrive at destination';
    else if (t.contains('roundabout'))
      action = 'Enter roundabout';
    else if (t.contains('uturn'))
      action = 'Make a U-turn';
    else if (m.isNotEmpty)
      action = 'Turn $m';
    else
      action = 'Continue ahead';
    return r.isEmpty ? action : '$action onto $r';
  }

  void _updateNavigationProgress(geo.Position position) {
    if (!_navigating || _routeSteps.isEmpty || _stepIndex >= _routeSteps.length)
      return;
    final step = _routeSteps[_stepIndex];
    final distance = geo.Geolocator.distanceBetween(
      position.latitude,
      position.longitude,
      step.location[1]!.toDouble(),
      step.location[0]!.toDouble(),
    );
    if (distance < 35 && _stepIndex < _routeSteps.length - 1) {
      setState(() => _stepIndex++);
    }
    // Conservative off-route detection: only reroute with a reasonably accurate GPS fix,
    // and throttle requests so noisy location fixes cannot create repeated API calls.
    if (position.accuracy <= 30 &&
        position.speed >= 2 &&
        _routeCoordinates.isNotEmpty &&
        _destinationEloc != null) {
      var nearest = double.infinity;
      for (var i = 0; i < _routeCoordinates.length - 1; i++) {
        final d = _distanceToSegmentMeters(
          position.latitude,
          position.longitude,
          _routeCoordinates[i],
          _routeCoordinates[i + 1],
        );
        if (d < nearest) nearest = d;
      }
      final now = DateTime.now();
      if (nearest > 100 &&
          (_lastRerouteAt == null ||
              now.difference(_lastRerouteAt!) > const Duration(seconds: 25))) {
        _lastRerouteAt = now;
        final destination = _destinationName;
        final eloc = _destinationEloc;
        if (destination != null && eloc != null)
          unawaited(_calculateBikeRoute(destination, eloc));
      }
    }
  }

  double _distanceToSegmentMeters(
    double lat,
    double lon,
    Position a,
    Position b,
  ) {
    // Local equirectangular projection is sufficient for short route-segment distances.
    final cosLat = math.cos(lat * math.pi / 180);
    final ax = (a[0]!.toDouble() - lon) * 111320 * cosLat;
    final ay = (a[1]!.toDouble() - lat) * 110540;
    final bx = (b[0]!.toDouble() - lon) * 111320 * cosLat;
    final by = (b[1]!.toDouble() - lat) * 110540;
    final dx = bx - ax;
    final dy = by - ay;
    final lengthSquared = dx * dx + dy * dy;
    final t = lengthSquared == 0
        ? 0.0
        : ((-ax * dx - ay * dy) / lengthSquared).clamp(0.0, 1.0);
    final px = ax + t * dx;
    final py = ay + t * dy;
    return math.sqrt(px * px + py * py);
  }

  Widget _navigationBanner() {
    final step = _routeSteps[_stepIndex];
    final pos = _position;
    final distance = pos == null
        ? null
        : geo.Geolocator.distanceBetween(
            pos.latitude,
            pos.longitude,
            step.location[1]!.toDouble(),
            step.location[0]!.toDouble(),
          );
    final distanceText = distance == null
        ? '--'
        : distance >= 1000
        ? '${(distance / 1000).toStringAsFixed(1)} km'
        : '${distance.round()} m';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xF20B1720),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _accent.withValues(alpha: .55)),
      ),
      child: Row(
        children: [
          const Icon(Icons.turn_right_rounded, color: _accent, size: 27),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  step.instruction.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                    letterSpacing: .5,
                  ),
                ),
                Text(
                  step.roadName.isEmpty
                      ? 'Follow the highlighted route'
                      : step.roadName,
                  style: const TextStyle(color: _muted, fontSize: 10),
                ),
              ],
            ),
          ),
          Text(
            distanceText,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              fontSize: 17,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            onPressed: _stopNavigation,
            icon: const Icon(Icons.close_rounded, color: _muted, size: 18),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Future<void> _stopNavigation() async {
    setState(() {
      _navigating = false;
      _routeSteps = [];
      _routeCoordinates = [];
      _destinationName = null;
      _destinationEloc = null;
    });
    await _routeLineManager?.deleteAll();
  }

  void _showRideHistory() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _panel,
        title: const Text(
          'RIDE HISTORY',
          style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 1.4),
        ),
        content: SizedBox(
          width: 480,
          height: 300,
          child: _history.isEmpty
              ? const Center(
                  child: Text(
                    'No completed rides yet.',
                    style: TextStyle(color: _muted),
                  ),
                )
              : ListView.separated(
                  itemCount: _history.length,
                  separatorBuilder: (_, __) =>
                      const Divider(color: Color(0xFF263440)),
                  itemBuilder: (_, i) {
                    final ride = _history[i];
                    final date = DateTime.tryParse(
                      ride['date']?.toString() ?? '',
                    )?.toLocal();
                    final km = ((ride['distanceMeters'] as num? ?? 0) / 1000)
                        .toStringAsFixed(1);
                    final mins = ((ride['durationSeconds'] as num? ?? 0) / 60)
                        .round();
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.route_rounded, color: _accent),
                      title: Text(ride['destination']?.toString() ?? 'Ride'),
                      subtitle: Text('${date ?? ''} · $mins min'),
                      trailing: Text(
                        '$km km',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('CLOSE'),
          ),
          if (_history.isNotEmpty)
            TextButton(
              onPressed: () async {
                setState(() => _history.clear());
                await _saveHistory();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('CLEAR HISTORY'),
            ),
        ],
      ),
    );
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  void _moveTrack(int direction) {
    setState(
      () => _trackIndex =
          (_trackIndex + direction + _tracks.length) % _tracks.length,
    );
  }

  void _showNavigationNote() => _openDestinationSearch();

  String get _clock {
    final now = DateTime.now();
    final hour = now.hour.toString().padLeft(2, '0');
    final minute = now.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  String get _duration {
    final h = (_rideSeconds ~/ 3600).toString().padLeft(2, '0');
    final m = ((_rideSeconds % 3600) ~/ 60).toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final compact = width < 720;
            final leftWidth =
                (compact ? width * 0.23 : math.max(170.0, width * 0.205))
                    .toDouble();
            final rightWidth =
                (compact ? width * 0.19 : math.max(145.0, width * 0.18))
                    .toDouble();
            return Padding(
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
              child: Column(
                children: [
                  _buildTopBar(compact),
                  const SizedBox(height: 8),
                  Expanded(
                    child: Row(
                      children: [
                        SizedBox(
                          width: leftWidth,
                          child: _buildSpeedPanel(compact),
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: _buildMapPanel()),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: rightWidth,
                          child: _buildTelemetryPanel(compact),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildBottomBar(compact),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildTopBar(bool compact) {
    return SizedBox(
      height: 35,
      child: Row(
        children: [
          const Icon(Icons.speed_rounded, color: _accent, size: 21),
          const SizedBox(width: 6),
          const Text(
            'RIDE',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w900,
              letterSpacing: 2.4,
            ),
          ),
          const Text(
            ' / TFT',
            style: TextStyle(
              fontSize: 12,
              color: _muted,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(width: 12),
          _statusPill(
            _gpsAvailable
                ? 'GPS LOCK'
                : (_locationPermissionDenied ? 'GPS PERM' : 'GPS SEARCH'),
            _gpsAvailable ? const Color(0xFF53D6A4) : const Color(0xFFFFC36E),
            Icons.my_location_rounded,
          ),
          const Spacer(),
          if (!compact)
            _statusPill(
              'BIKE LINK OFF',
              _muted,
              Icons.bluetooth_disabled_rounded,
            ),
          if (_weatherText != null)
            _statusPill(
              _weatherText!,
              const Color(0xFFFFC36E),
              Icons.cloud_rounded,
            ),
          IconButton(
            tooltip: 'Ride history',
            onPressed: _showRideHistory,
            icon: const Icon(Icons.history_rounded, size: 18, color: _muted),
            visualDensity: VisualDensity.compact,
          ),
          const SizedBox(width: 8),
          const Icon(Icons.battery_5_bar_rounded, size: 17, color: _muted),
          const SizedBox(width: 4),
          Text(
            _clock,
            style: const TextStyle(
              fontFeatures: [FontFeature.tabularFigures()],
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSpeedPanel(bool compact) {
    final speedText = _gpsAvailable ? _speedKmh.toStringAsFixed(0) : '--';
    return Column(
      children: [
        Expanded(
          flex: 6,
          child: _surface(
            padding: EdgeInsets.all(compact ? 9 : 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _eyebrow('LIVE SPEED'),
                const Spacer(),
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          speedText,
                          style: TextStyle(
                            fontSize: compact ? 51 : 64,
                            height: 0.95,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -3,
                            color: Colors.white,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                      const Text(
                        'KM / H',
                        style: TextStyle(
                          color: _muted,
                          fontSize: 10,
                          letterSpacing: 2.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                _speedArc(),
                const SizedBox(height: 5),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _miniStat(
                      'AVG',
                      _rideStartedAt == null || _rideSeconds == 0
                          ? '--'
                          : (_tripMeters / _rideSeconds * 3.6).toStringAsFixed(
                              0,
                            ),
                    ),
                    _miniStat(
                      'MAX',
                      _gpsAvailable ? _maxSpeedKmh.toStringAsFixed(0) : '--',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          flex: 3,
          child: _surface(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _eyebrow('TRIP DISTANCE'),
                const Spacer(),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '${(_tripMeters / 1000).toStringAsFixed(1)} km',
                    style: const TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const Spacer(),
                Row(
                  children: [
                    const Icon(Icons.timer_outlined, size: 13, color: _accent),
                    const SizedBox(width: 5),
                    Text(
                      _duration,
                      style: const TextStyle(
                        color: _muted,
                        fontSize: 12,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _speedArc() {
    return SizedBox(
      height: 7,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: LinearProgressIndicator(
          value: (_speedKmh / 160).clamp(0, 1),
          minHeight: 7,
          backgroundColor: const Color(0xFF263440),
          valueColor: const AlwaysStoppedAnimation(_accent),
        ),
      ),
    );
  }

  Widget _buildMapPanel() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(15),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_mapboxToken.isNotEmpty)
            MapWidget(
              key: const ValueKey('ride-tft-map'),
              styleUri: MapboxStyles.STANDARD,
              onMapCreated: _onMapCreated,
            )
          else
            const _DemoMap(),
          Positioned(
            top: 10,
            left: 10,
            child: _mapTag(
              icon: Icons.explore_rounded,
              title: 'FREE RIDE',
              subtitle: _gpsAvailable ? 'FOLLOWING GPS' : 'WAITING FOR GPS',
            ),
          ),
          if (_navigating && _routeSteps.isNotEmpty)
            Positioned(
              left: 10,
              right: 10,
              top: 58,
              child: _navigationBanner(),
            ),
          if (_gpsAvailable)
            const Center(
              child: IgnorePointer(
                child: Icon(
                  Icons.navigation_rounded,
                  color: Color(0xFF06131B),
                  size: 30,
                ),
              ),
            ),
          Positioned(
            right: 10,
            top: 10,
            child: Column(
              children: [
                _mapButton(_is3d ? '3D' : '2D', _togglePerspective),
                const SizedBox(height: 6),
                _mapButton(
                  _followRide ? 'FOLLOW' : 'FREE',
                  () => setState(() => _followRide = !_followRide),
                ),
              ],
            ),
          ),
          Positioned(
            left: 10,
            bottom: 10,
            child: _mapTag(
              icon: Icons.layers_rounded,
              title: _mapboxToken.isNotEmpty
                  ? 'MAPBOX STANDARD'
                  : 'MAP PREVIEW',
              subtitle: _mapboxToken.isNotEmpty
                  ? '3D VECTOR MAP'
                  : 'ADD TOKEN FOR LIVE MAP',
            ),
          ),
          Positioned(
            right: 10,
            bottom: 10,
            child: Material(
              color: const Color(0xE6101922),
              borderRadius: BorderRadius.circular(11),
              child: InkWell(
                onTap: _openDestinationSearch,
                borderRadius: BorderRadius.circular(11),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.route_rounded, color: _accent, size: 16),
                      const SizedBox(width: 7),
                      Text(
                        _navigating ? 'ROUTE ACTIVE' : 'PLAN ROUTE',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTelemetryPanel(bool compact) {
    final heading = _position?.heading;
    final headingText = heading == null || !heading.isFinite
        ? '--°'
        : '${heading.round()}°';
    return Column(
      children: [
        Expanded(
          flex: 4,
          child: _surface(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _eyebrow('COMPASS'),
                const Spacer(),
                Center(
                  child: Transform.rotate(
                    angle: ((heading ?? 0) * math.pi / 180),
                    child: const Icon(
                      Icons.navigation_rounded,
                      color: _accent,
                      size: 32,
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                Center(
                  child: Text(
                    headingText,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const Spacer(),
                Center(
                  child: Text(
                    _cardinal(heading),
                    style: const TextStyle(
                      fontSize: 10,
                      letterSpacing: 1.5,
                      color: _muted,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          flex: 5,
          child: _surface(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _eyebrow('BIKE TELEMETRY'),
                const Spacer(),
                _telemetryLine('RPM', '—'),
                _telemetryLine('GEAR', '—'),
                _telemetryLine('FUEL', '—'),
                const Spacer(),
                Container(height: 1, color: const Color(0xFF263440)),
                const SizedBox(height: 7),
                const Row(
                  children: [
                    Icon(
                      Icons.bluetooth_disabled_rounded,
                      size: 13,
                      color: _muted,
                    ),
                    SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        'NOT CONNECTED',
                        style: TextStyle(
                          fontSize: 8,
                          color: _muted,
                          fontWeight: FontWeight.w700,
                          letterSpacing: .6,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomBar(bool compact) {
    final track = _tracks[_trackIndex];
    return Container(
      height: compact ? 59 : 66,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: _panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF253440)),
      ),
      child: Row(
        children: [
          Container(
            width: 39,
            height: 39,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              gradient: const LinearGradient(
                colors: [Color(0xFF17394A), Color(0xFF264D60)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: const Icon(
              Icons.graphic_eq_rounded,
              color: _accent,
              size: 22,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            flex: 3,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'MEDIA PREVIEW',
                  style: TextStyle(
                    color: _muted,
                    fontSize: 8,
                    letterSpacing: 1.1,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  track.$1,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (!compact)
                  Text(
                    track.$2,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _muted, fontSize: 9),
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => _moveTrack(-1),
            icon: const Icon(Icons.skip_previous_rounded),
            iconSize: 20,
            visualDensity: VisualDensity.compact,
            color: Colors.white,
          ),
          IconButton(
            onPressed: () => setState(() => _isPlaying = !_isPlaying),
            icon: Icon(
              _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
            ),
            iconSize: 24,
            visualDensity: VisualDensity.compact,
            color: _accent,
          ),
          IconButton(
            onPressed: () => _moveTrack(1),
            icon: const Icon(Icons.skip_next_rounded),
            iconSize: 20,
            visualDensity: VisualDensity.compact,
            color: Colors.white,
          ),
          const SizedBox(width: 7),
          Container(width: 1, height: 34, color: const Color(0xFF2A3945)),
          const SizedBox(width: 9),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'RIDE SESSION',
                style: TextStyle(
                  color: _muted,
                  fontSize: 8,
                  letterSpacing: 1,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                _rideStartedAt == null ? 'READY' : 'RECORDING  $_duration',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(width: 9),
          FilledButton.icon(
            onPressed: _toggleRide,
            style: FilledButton.styleFrom(
              backgroundColor: _rideStartedAt == null
                  ? const Color(0xFF174C45)
                  : const Color(0xFF5A292B),
              foregroundColor: Colors.white,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 15,
                vertical: 11,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              visualDensity: VisualDensity.compact,
            ),
            icon: Icon(
              _rideStartedAt == null
                  ? Icons.play_arrow_rounded
                  : Icons.stop_rounded,
              size: 16,
            ),
            label: Text(
              _rideStartedAt == null ? 'START' : 'END',
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: .8,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(String label, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: .25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 8,
              letterSpacing: .6,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _surface({
    required Widget child,
    EdgeInsets padding = const EdgeInsets.all(10),
  }) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: _panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF253440)),
      ),
      child: child,
    );
  }

  Widget _eyebrow(String text) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(
      color: _muted,
      fontSize: 9,
      letterSpacing: 1.15,
      fontWeight: FontWeight.w800,
    ),
  );

  Widget _miniStat(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: _muted,
            fontSize: 8,
            letterSpacing: 1,
            fontWeight: FontWeight.w800,
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w800,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _telemetryLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                color: _muted,
                fontSize: 9,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _mapTag({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xE6101922),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x553C5567)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: _accent, size: 16),
          const SizedBox(width: 7),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  letterSpacing: .8,
                ),
              ),
              Text(
                subtitle,
                style: const TextStyle(
                  color: _muted,
                  fontSize: 7,
                  fontWeight: FontWeight.w700,
                  letterSpacing: .7,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _mapButton(String label, VoidCallback onTap) {
    return Material(
      color: const Color(0xE6101922),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9,
              fontWeight: FontWeight.w900,
              letterSpacing: .8,
            ),
          ),
        ),
      ),
    );
  }

  String _cardinal(double? heading) {
    if (heading == null || !heading.isFinite) return 'NO HEADING';
    const directions = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    return directions[((heading % 360) / 45).round() % 8];
  }
}

class RouteStep {
  const RouteStep({
    required this.instruction,
    required this.roadName,
    required this.distanceMeters,
    required this.location,
    required this.type,
    required this.modifier,
  });
  final String instruction;
  final String roadName;
  final double distanceMeters;
  final Position location;
  final String type;
  final String modifier;
}

class _DemoMap extends StatelessWidget {
  const _DemoMap();

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _DemoMapPainter(),
      child: const SizedBox.expand(),
    );
  }
}

class _DemoMapPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, ui.Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF142B31), Color(0xFF233A36), Color(0xFF17282E)],
        ).createShader(rect),
    );

    final blockPaint = Paint()
      ..color = const Color(0xFF2D4540).withValues(alpha: .78);
    for (var row = 0; row < 5; row++) {
      for (var col = 0; col < 7; col++) {
        final x = col * size.width / 6.2 - 10;
        final y = row * size.height / 4.5 - 12;
        final w = size.width / 8.5;
        final h = size.height / 6.5;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, y, w, h),
            const Radius.circular(4),
          ),
          blockPaint,
        );
      }
    }

    final minorRoad = Paint()
      ..color = const Color(0xFF718985).withValues(alpha: .48)
      ..strokeWidth = 5
      ..style = PaintingStyle.stroke;
    final majorRoad = Paint()
      ..color = const Color(0xFF899C92).withValues(alpha: .7)
      ..strokeWidth = 12
      ..style = PaintingStyle.stroke;
    final roadLine = Path()
      ..moveTo(-20, size.height * .73)
      ..cubicTo(
        size.width * .2,
        size.height * .62,
        size.width * .31,
        size.height * .86,
        size.width * .51,
        size.height * .54,
      )
      ..cubicTo(
        size.width * .69,
        size.height * .27,
        size.width * .81,
        size.height * .41,
        size.width + 20,
        size.height * .1,
      );
    canvas.drawPath(roadLine, majorRoad);
    canvas.drawPath(roadLine, minorRoad);

    final route = Path()
      ..moveTo(-10, size.height * .8)
      ..cubicTo(
        size.width * .18,
        size.height * .65,
        size.width * .30,
        size.height * .88,
        size.width * .49,
        size.height * .55,
      )
      ..cubicTo(
        size.width * .68,
        size.height * .29,
        size.width * .8,
        size.height * .42,
        size.width + 15,
        size.height * .13,
      );
    canvas.drawPath(
      route,
      Paint()
        ..color = _accent.withValues(alpha: .24)
        ..strokeWidth = 13
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(
      route,
      Paint()
        ..color = _accent
        ..strokeWidth = 4
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );

    final center = Offset(size.width * .49, size.height * .55);
    canvas.drawCircle(
      center,
      11,
      Paint()..color = _accent.withValues(alpha: .2),
    );
    canvas.drawCircle(center, 5, Paint()..color = _accent);
    canvas.drawCircle(center, 2, Paint()..color = Colors.white);

    final label = TextPainter(
      text: const TextSpan(
        text: 'MAP PREVIEW  ·  ADD A MAPBOX TOKEN',
        style: TextStyle(
          color: Color(0xFFB5C6C1),
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width - 28);
    label.paint(canvas, Offset(14, size.height * .5 - 30));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
