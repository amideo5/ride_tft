import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'dart:ui' as ui;
import 'dart:convert';

import 'package:flutter/foundation.dart' show Factory;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator_android/geolocator_android.dart' as geo_android;
import 'package:google_maps_flutter/google_maps_flutter.dart';

// Loaded from the local .env asset before runApp().
String _googleMapsAndroidKey = '';
String _googleMapsRestKey = '';
const _accent = Color(0xFF70D7FF);
const _bg = Color(0xFF070B10);
const _panel = Color(0xFF111A23);
const _panel2 = Color(0xFF17232E);
const _muted = Color(0xFF8799A8);

// High-contrast dark TFT map: local streets, arterial roads and highways each
// use distinct luminance levels so the road network remains readable at night.
const _googleMapNavigationStyle = r'''[
  {"elementType":"geometry","stylers":[{"color":"#151F2A"}]},
  {"elementType":"labels.text.fill","stylers":[{"color":"#E7F0F7"}]},
  {"elementType":"labels.text.stroke","stylers":[{"color":"#101820"},{"weight":4}]},
  {"featureType":"administrative","elementType":"geometry.stroke","stylers":[{"color":"#425565"}]},
  {"featureType":"administrative","elementType":"labels.text.fill","stylers":[{"color":"#B8C8D5"}]},
  {"featureType":"landscape","elementType":"geometry","stylers":[{"color":"#192632"}]},
  {"featureType":"poi","elementType":"geometry","stylers":[{"color":"#213441"}]},
  {"featureType":"poi","elementType":"labels","stylers":[{"visibility":"off"}]},
  {"featureType":"road","elementType":"geometry","stylers":[{"color":"#899EAF"}]},
  {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#344A5B"},{"weight":1.3}]},
  {"featureType":"road.local","elementType":"geometry","stylers":[{"color":"#AFC0CE"}]},
  {"featureType":"road.local","elementType":"geometry.stroke","stylers":[{"color":"#465B6C"},{"weight":1.2}]},
  {"featureType":"road.arterial","elementType":"geometry","stylers":[{"color":"#C0D0DC"}]},
  {"featureType":"road.arterial","elementType":"geometry.stroke","stylers":[{"color":"#526C80"},{"weight":1.6}]},
  {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#E2EDF5"}]},
  {"featureType":"road.highway","elementType":"geometry.stroke","stylers":[{"color":"#587A96"},{"weight":2.2}]},
  {"featureType":"road.highway.controlled_access","elementType":"geometry","stylers":[{"color":"#9FC8E8"}]},
  {"featureType":"transit","elementType":"labels","stylers":[{"visibility":"off"}]},
  {"featureType":"water","elementType":"geometry","stylers":[{"color":"#092638"}]}
]''';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // .env is optional so the app can still launch in preview mode before keys
  // are configured. Once .env is populated, plain `flutter run` uses them.
  await dotenv.load(fileName: '.env', isOptional: true);
  final androidKey = dotenv.env['GOOGLE_MAPS_ANDROID_API_KEY']?.trim() ?? '';
  final restKey = dotenv.env['GOOGLE_MAPS_REST_API_KEY']?.trim() ?? '';
  _googleMapsAndroidKey = androidKey.startsWith('YOUR_') ? '' : androidKey;
  _googleMapsRestKey = restKey.startsWith('YOUR_') ? '' : restKey;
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
  GoogleMapController? _map;
  final Set<int> _mapPointerIds = <int>{};
  bool _manualMapGestureInProgress = false;
  bool _captureNextMapIdleZoom = false;
  double? _manualMapZoom;
  final Set<Polyline> _mapPolylines = {};
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _dashboardScrollController = ScrollController();
  final PageController _navigationPageController = PageController();
  int _navigationPage = 0;
  List<Map<String, dynamic>> _suggestions = [];
  List<Map<String, dynamic>> _history = [];
  List<RouteStep> _routeSteps = [];
  List<LatLng> _routeCoordinates = [];
  List<double> _routeCumulativeMeters = [];
  List<double> _stepProgressMeters = [];
  double _routeProgressMeters = 0;
  double? _routeRemainingMeters;
  LatLng? _matchedRoutePosition;
  BitmapDescriptor? _riderMarkerIcon;
  final FlutterTts _turnTts = FlutterTts();
  bool _turnSpeechReady = false;
  int _announcedStepIndex = -1;
  int _announcedCueLevel = 0;
  DateTime? _lastRouteProgressUpdateAt;
  int _stepIndex = 0;
  // Google Routes travel mode. Bike is the default for this motorcycle cockpit.
  String _travelMode = 'TWO_WHEELER';
  // Map and routing controls.
  bool _trafficEnabled = true;
  String _mapLayer = 'NORMAL'; // NORMAL, SATELLITE, TERRAIN, HYBRID
  String _mapStyleMode = 'AUTO'; // AUTO, DAY, NIGHT
  bool _hudMode = false;
  bool _avoidHighways = false;
  bool _avoidTolls = false;
  String _routePreference =
      'FASTEST'; // FASTEST, SHORTEST, SCENIC, AVOID_HIGHWAYS
  int _preferredAlternativeIndex = 0;
  int _selectedRouteOption = 0;
  bool _forceAlternativeSelection = false;
  final Set<Marker> _routeFeatureMarkers = <Marker>{};
  List<Map<String, dynamic>> _routeOptions = [];
  final Set<Marker> _poiMarkers = <Marker>{};
  List<Map<String, dynamic>> _poiResults = [];
  LatLng? _droppedPin;
  String? _droppedPinAddress;
  LatLng? _destinationPoint;
  double? _speedLimitKmh;
  DateTime? _lastSpeedLimitLookup;
  double _fuelLevelPercent = 75;
  double _fuelTankLitres = 13.5;
  double _fuelEfficiencyKmPerLitre = 30;
  String? _weatherDetail;
  DateTime? _lastWeatherUpdateAt;
  List<double> _elevationSamples = [];
  bool _elevationLoading = false;
  bool _arrivalAnnounced = false;
  bool _routePreviewMode = false;
  // A stationary GPS fix can wander several metres. Require evidence of
  // sustained movement before moving the trusted rider position.
  geo.Position? _pendingMovementFix;
  int _movementConfirmations = 0;
  bool _gpsMovementConfirmed = false;
  int _stationaryFixSamples = 0;
  String? _destinationName;
  String? _destinationPlaceId;
  String? _weatherText;
  bool _weatherLoading = false;
  bool _searching = false;
  bool _routeLoading = false;
  bool _navigating = false;
  double? _routeDistanceMeters;
  double? _routeDurationSeconds;
  DateTime? _lastRerouteAt;
  DateTime? _lastOffRouteCheckAt;
  int _offRouteSamples = 0;
  int _routeProgressSegmentIndex = 0;
  StreamSubscription<geo.Position>? _positionSubscription;
  StreamSubscription<CompassEvent>? _compassSubscription;
  Timer? _searchDebounce;
  DateTime? _lastUiRefreshAt;
  DateTime? _lastCameraUpdateAt;
  geo.Position? _lastCameraPosition;
  double? _lastCameraBearing;
  double? _compassHeading;
  bool _routeRequestInFlight = false;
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

  static const _demoCenter = LatLng(12.9716, 77.5946);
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
    _startCompass();
    unawaited(_initializeTurnSpeech());
    unawaited(_createRiderMarkerIcon());
    _loadHistory();
    _loadRideSettings();
    _loadWeather();
  }

  @override
  void dispose() {
    _positionSubscription?.cancel();
    _compassSubscription?.cancel();
    _searchDebounce?.cancel();
    _clockTimer?.cancel();
    _searchController.dispose();
    _dashboardScrollController.dispose();
    unawaited(_turnTts.stop());
    _navigationPageController.dispose();
    super.dispose();
  }

  Future<void> _initializeTurnSpeech() async {
    try {
      try {
        await _turnTts.setLanguage('en-IN');
      } catch (_) {
        await _turnTts.setLanguage('en-US');
      }
      await _turnTts.setSpeechRate(0.48);
      await _turnTts.setPitch(1.0);
      await _turnTts.setVolume(0.9);
      await _turnTts.awaitSpeakCompletion(false);
      try {
        await _turnTts.setAudioAttributesForNavigation();
      } catch (_) {
        // Speech can still work with the system's default audio attributes.
      }
      _turnSpeechReady = true;
    } catch (_) {
      // Visual turn guidance remains available when Android TTS is unavailable.
      _turnSpeechReady = false;
    }
  }

  Future<void> _createRiderMarkerIcon() async {
    const size = 96.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final arrow = Path()
      ..moveTo(size * 0.5, size * 0.04)
      ..lineTo(size * 0.91, size * 0.91)
      ..lineTo(size * 0.5, size * 0.73)
      ..lineTo(size * 0.09, size * 0.91)
      ..close();

    canvas.drawShadow(arrow, Colors.black, 10, true);
    canvas.drawPath(
      arrow,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 9
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      arrow,
      Paint()
        ..color = const Color(0xFF0878FF)
        ..style = PaintingStyle.fill,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(size.toInt(), size.toInt());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data != null && mounted) {
      setState(() {
        _riderMarkerIcon = BitmapDescriptor.bytes(
          data.buffer.asUint8List(),
          width: 48,
          height: 48,
        );
      });
    }
    image.dispose();
    picture.dispose();
  }

  Set<Marker> get _navigationMarkers {
    final position = _position;
    final icon = _riderMarkerIcon;
    final markers = <Marker>{..._poiMarkers, ..._routeFeatureMarkers};
    if (_droppedPin != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('ride-tft-dropped-pin'),
          position: _droppedPin!,
          infoWindow: const InfoWindow(
            title: 'Dropped pin',
            snippet: 'Tap to plan a route',
          ),
          onTap: _showDroppedPinActions,
          zIndexInt: 900,
        ),
      );
    }
    if (!_gpsAvailable || position == null || icon == null) return markers;
    final point =
        _matchedRoutePosition ?? LatLng(position.latitude, position.longitude);
    markers.add(
      Marker(
        markerId: const MarkerId('ride-tft-rider'),
        position: point,
        icon: icon,
        anchor: const Offset(0.5, 0.5),
        flat: true,
        rotation: _effectiveHeading ?? 0,
        zIndexInt: 1000,
      ),
    );
    return markers;
  }

  Future<void> _speakTurnCue(String message) async {
    if (!_turnSpeechReady || !_navigating || message.trim().isEmpty) return;
    try {
      await _turnTts.stop();
      await _turnTts.speak(message);
    } catch (_) {
      // Never interrupt navigation UI if the speech engine fails.
    }
  }

  Future<void> _startGps() async {
    try {
      if (!await geo.Geolocator.isLocationServiceEnabled()) {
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

      // Paint from a recent cached fix immediately; the live fused stream then
      // replaces it with fresh high-accuracy fixes.
      final cached = await geo.Geolocator.getLastKnownPosition();
      if (cached != null &&
          DateTime.now().difference(cached.timestamp) <=
              const Duration(seconds: 20) &&
          cached.accuracy.isFinite &&
          cached.accuracy <= 45) {
        _position = cached;
        _lastPosition = cached;
        if (mounted) setState(() {});
      }

      var settings = geo_android.AndroidSettings(
        accuracy: geo.LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
        intervalDuration: const Duration(milliseconds: 250),
        forceLocationManager: false,
      );

      await _positionSubscription?.cancel();
      _positionSubscription =
          geo.Geolocator.getPositionStream(locationSettings: settings).listen(
            _onPosition,
            onError: (_) {
              if (mounted) setState(() => _gpsAvailable = false);
            },
          );

      // Ask for a fresh one-shot fix in parallel with the stream so startup
      // does not wait for the next periodic location event.
      unawaited(
        geo.Geolocator.getCurrentPosition(locationSettings: settings)
            .then(_onPosition)
            .catchError((Object _) {}),
      );
    } catch (_) {
      if (mounted) setState(() => _gpsAvailable = false);
    }
  }

  Future<void> _startCompass() async {
    final events = FlutterCompass.events;
    if (events == null) return;
    _compassSubscription = events.listen((event) {
      final raw = event.heading;
      if (raw == null || !raw.isFinite || !mounted) return;
      final next = (raw % 360 + 360) % 360;
      final current = _compassHeading;
      if (current == null) {
        _compassHeading = next;
      } else {
        final delta = ((next - current + 540) % 360) - 180;
        _compassHeading = (current + delta * 0.22 + 360) % 360;
      }

      final now = DateTime.now();
      if (_lastUiRefreshAt == null ||
          now.difference(_lastUiRefreshAt!) >=
              const Duration(milliseconds: 100)) {
        _lastUiRefreshAt = now;
        setState(() {});
      }
      final position = _position;
      if (position != null &&
          (position.speed < 2 || !position.heading.isFinite)) {
        _updateFollowCamera(position);
      }
    }, onError: (_) {});
  }

  double? get _effectiveHeading {
    final position = _position;
    // GPS course is more useful once the bike is moving; the magnetometer
    // supplies direction while stopped or moving too slowly for GPS course.
    if (position != null &&
        position.speed >= 2.5 &&
        position.heading.isFinite &&
        position.heading >= 0) {
      return position.heading;
    }
    if (_compassHeading != null) return _compassHeading;
    if (position != null &&
        position.heading.isFinite &&
        position.heading >= 0) {
      return position.heading;
    }
    return null;
  }

  double _smoothSpeed(double rawKmh, geo.Position position) {
    final current = _speedKmh;
    final previous = _position;
    var measured = rawKmh;

    double? displacementMeters;
    double? elapsedSeconds;
    if (previous != null) {
      final elapsedMs = position.timestamp
          .difference(previous.timestamp)
          .inMilliseconds;
      if (elapsedMs > 0 && elapsedMs <= 8000) {
        elapsedSeconds = elapsedMs / 1000.0;
        displacementMeters = geo.Geolocator.distanceBetween(
          previous.latitude,
          previous.longitude,
          position.latitude,
          position.longitude,
        );
      }
    }

    // GPS coordinates can drift while the phone is lying still. Treat very
    // small movement as stationary when the reported speed is only walking
    // pace, instead of displaying a false 2–6 km/h.
    if (rawKmh <= 6.0) {
      final accuracy = position.accuracy.isFinite ? position.accuracy : 50.0;
      final stationaryDistance = math.max(2.5, math.min(accuracy, 12.0) * 0.35);
      final barelyMoved =
          displacementMeters == null || displacementMeters < stationaryDistance;
      final weakSpeedFix =
          !position.speedAccuracy.isFinite ||
          position.speedAccuracy < 0 ||
          position.speedAccuracy > 2.5;
      if (barelyMoved || (weakSpeedFix && accuracy > 8)) {
        measured = 0;
      }
    }

    // When the GNSS speed estimate is unreliable, derive speed from two
    // position fixes, but only accept a plausible displacement.
    if ((!position.speedAccuracy.isFinite ||
            position.speedAccuracy < 0 ||
            position.speedAccuracy > 3.0) &&
        displacementMeters != null &&
        elapsedSeconds != null) {
      if (displacementMeters >= 2.5 && displacementMeters <= 80) {
        final derived = displacementMeters / elapsedSeconds * 3.6;
        if (derived.isFinite && derived <= 180) measured = derived;
      } else if (displacementMeters < 2.5) {
        measured = 0;
      }
    }

    measured = measured.clamp(0.0, 240.0).toDouble();
    // Respond quickly to acceleration and deceleration; keep only light
    // smoothing to avoid a visually noisy needle/readout.
    final alpha = measured >= current ? 0.90 : 0.78;
    final result = current + (measured - current) * alpha;
    return result < 0.7 ? 0 : result;
  }

  bool _shouldAcceptGpsFix(geo.Position candidate) {
    if (!candidate.latitude.isFinite ||
        !candidate.longitude.isFinite ||
        candidate.latitude.abs() > 90 ||
        candidate.longitude.abs() > 180 ||
        !candidate.accuracy.isFinite ||
        candidate.accuracy > 45) {
      _stationaryFixSamples++;
      if (_stationaryFixSamples >= 20) {
        _gpsMovementConfirmed = false;
        _pendingMovementFix = null;
        _movementConfirmations = 0;
      }
      _speedKmh = 0;
      _offRouteSamples = 0;
      return false;
    }

    final previous = _position;
    if (previous == null) return candidate.accuracy <= 35;

    final elapsed = candidate.timestamp.difference(previous.timestamp);
    if (elapsed.inMilliseconds <= 0) return false;
    if (elapsed > const Duration(seconds: 15)) {
      _gpsMovementConfirmed = false;
      _pendingMovementFix = null;
      _movementConfirmations = 0;
      _stationaryFixSamples = 0;
      _speedKmh = 0;
      return false;
    }

    final displacement = geo.Geolocator.distanceBetween(
      previous.latitude,
      previous.longitude,
      candidate.latitude,
      candidate.longitude,
    );
    final reportedSpeed = candidate.speed.isFinite
        ? math.max(0.0, candidate.speed).toDouble()
        : 0.0;
    final speedAccuracy = candidate.speedAccuracy;
    final reliableSpeed =
        speedAccuracy.isFinite &&
        speedAccuracy > 0.05 &&
        speedAccuracy <= 0.7 &&
        candidate.accuracy <= 18;

    // Once movement has been established, accept good fixes while moving.
    // A stopped bike produces several consecutive low-displacement fixes;
    // after those arrive, freeze the position and zero the displayed speed.
    if (_gpsMovementConfirmed) {
      final reliableLowSpeedMovement =
          reportedSpeed >= 0.45 && reliableSpeed && displacement >= 0.18;
      final clearSpatialMovement =
          displacement >= 1.5 && candidate.accuracy <= 30;
      if (reliableLowSpeedMovement || clearSpatialMovement) {
        _stationaryFixSamples = 0;
        return true;
      }

      _stationaryFixSamples++;
      if (_stationaryFixSamples >= 20) {
        _gpsMovementConfirmed = false;
        _pendingMovementFix = null;
        _movementConfirmations = 0;
        _speedKmh = 0;
      }
      return false;
    }

    // A high-confidence speed reading can establish movement immediately,
    // but only when the coordinate has also moved enough to exceed GPS noise.
    final strongMovement =
        reportedSpeed >= 2.0 &&
        reliableSpeed &&
        displacement >= 1.2 &&
        candidate.accuracy <= 20;
    if (strongMovement) {
      _gpsMovementConfirmed = true;
      _stationaryFixSamples = 0;
      _pendingMovementFix = null;
      _movementConfirmations = 0;
      return true;
    }

    // While stationary, ignore the usual few-metre GNSS wobble. For slower
    // riding, require multiple fixes that move consistently away from the
    // last trusted position before allowing the marker and route progress on.
    final movementThreshold = math
        .max(
          4.5,
          math.min(8.0, math.max(previous.accuracy, candidate.accuracy) * 0.65),
        )
        .toDouble();
    if (candidate.accuracy > 25 || displacement < movementThreshold) {
      _pendingMovementFix = null;
      _movementConfirmations = 0;
      _stationaryFixSamples = 0;
      _speedKmh = 0;
      _offRouteSamples = 0;
      return false;
    }

    final pending = _pendingMovementFix;
    if (pending == null) {
      _pendingMovementFix = candidate;
      _movementConfirmations = 1;
      _speedKmh = 0;
      return false;
    }

    final pendingDistance = geo.Geolocator.distanceBetween(
      pending.latitude,
      pending.longitude,
      candidate.latitude,
      candidate.longitude,
    );
    final anchorToPending = geo.Geolocator.distanceBetween(
      previous.latitude,
      previous.longitude,
      pending.latitude,
      pending.longitude,
    );
    final progressed = displacement >= anchorToPending + 0.8;
    var directionConsistent = false;
    if (pendingDistance >= 0.5 && anchorToPending >= 1.0) {
      final firstBearing = _bearingBetween(
        LatLng(previous.latitude, previous.longitude),
        LatLng(pending.latitude, pending.longitude),
      );
      final secondBearing = _bearingBetween(
        LatLng(previous.latitude, previous.longitude),
        LatLng(candidate.latitude, candidate.longitude),
      );
      final bearingDelta = ((secondBearing - firstBearing + 540) % 360) - 180;
      directionConsistent = bearingDelta.abs() <= 40;
    }

    final fixesAreConsistent =
        pendingDistance <= math.max(12.0, candidate.accuracy * 1.2) &&
        (progressed || directionConsistent);
    if (fixesAreConsistent) {
      _movementConfirmations++;
    } else {
      _movementConfirmations = 1;
    }
    _pendingMovementFix = candidate;

    if (_movementConfirmations >= 2) {
      _gpsMovementConfirmed = true;
      _stationaryFixSamples = 0;
      _pendingMovementFix = null;
      _movementConfirmations = 0;
      return true;
    }

    _speedKmh = 0;
    return false;
  }

  void _onPosition(geo.Position position) {
    if (!mounted) return;
    final now = DateTime.now();
    if (!_shouldAcceptGpsFix(position)) {
      _offRouteSamples = 0;
      if (_lastUiRefreshAt == null ||
          now.difference(_lastUiRefreshAt!) >=
              const Duration(milliseconds: 100)) {
        _lastUiRefreshAt = now;
        setState(() {});
      }
      return;
    }
    final rawSpeed = position.speed.isFinite
        ? math.max(0.0, position.speed * 3.6).toDouble()
        : 0.0;
    final smoothedSpeed = _smoothSpeed(rawSpeed, position);

    final previousForTrip = _lastPosition;
    if (_rideStartedAt != null && previousForTrip != null) {
      final delta = geo.Geolocator.distanceBetween(
        previousForTrip.latitude,
        previousForTrip.longitude,
        position.latitude,
        position.longitude,
      );
      final elapsed = position.timestamp
          .difference(previousForTrip.timestamp)
          .inMilliseconds;
      if (position.accuracy <= 35 &&
          smoothedSpeed >= 2.0 &&
          delta >= 1.5 &&
          delta <= 80 &&
          elapsed > 0 &&
          elapsed <= 8000) {
        _tripMeters += delta;
      }
    }

    _position = position;
    _lastPosition = position;
    if (previousForTrip != null && smoothedSpeed >= 10) {
      unawaited(_refreshSpeedLimit(previousForTrip, position));
    }
    _gpsAvailable = true;
    _locationPermissionDenied = false;
    _speedKmh = smoothedSpeed;
    _maxSpeedKmh = math.max(_maxSpeedKmh, smoothedSpeed).toDouble();

    // Native GPS keeps running at the requested cadence; rebuild Flutter UI
    // at max 5 FPS to reduce work on the Poco's CPU/GPU.
    if (_lastUiRefreshAt == null ||
        now.difference(_lastUiRefreshAt!) >=
            const Duration(milliseconds: 100)) {
      _lastUiRefreshAt = now;
      setState(() {});
    }

    if (_weatherText == null ||
        _lastWeatherUpdateAt == null ||
        now.difference(_lastWeatherUpdateAt!) >= const Duration(minutes: 15)) {
      unawaited(_loadWeather());
    }
    _updateNavigationProgress(position);
    _updateFollowCamera(position);
  }

  void _onMapCreated(GoogleMapController controller) {
    _map = controller;
    final position = _position;
    if (position != null) {
      _lastCameraUpdateAt = null;
      _updateFollowCamera(position, force: true);
    }
  }

  void _updateFollowCamera(geo.Position position, {bool force = false}) {
    final map = _map;
    // Let an active two-finger gesture own the camera. Resume GPS follow
    // after the pinch ends, retaining the zoom selected by the rider.
    if (!_followRide || map == null || _manualMapGestureInProgress) return;

    final now = DateTime.now();
    final previous = _lastCameraPosition;
    final movedMeters = previous == null
        ? double.infinity
        : geo.Geolocator.distanceBetween(
            previous.latitude,
            previous.longitude,
            position.latitude,
            position.longitude,
          );
    final heading = _effectiveHeading ?? 0.0;
    final previousBearing = _lastCameraBearing;
    final bearingDelta = previousBearing == null
        ? 360.0
        : (((heading - previousBearing + 540) % 360) - 180).abs();
    final elapsed = _lastCameraUpdateAt == null
        ? const Duration(days: 1)
        : now.difference(_lastCameraUpdateAt!);

    // Throttle camera animations, not the GPS stream. A smaller movement
    // threshold keeps the rider centred without making the map jump on every fix.
    if (!force && elapsed < const Duration(milliseconds: 220)) return;
    if (!force && movedMeters < 0.55 && bearingDelta < 1.8) return;

    _lastCameraUpdateAt = now;
    _lastCameraPosition = position;
    _lastCameraBearing = heading;

    // Look farther ahead while navigating so the next junction is visible;
    // shorten the look-ahead as a turn approaches so the junction stays framed.
    final turnDistance = _navigating
        ? (_distanceToCurrentStepMeters(position) ?? double.infinity)
        : double.infinity;
    final normalLookAhead = 68.0 + math.min(42.0, _speedKmh * 0.34);
    final turnLookAhead = math.max(24.0, turnDistance * 0.65);
    final lookAheadMeters =
        (_navigating ? math.min(normalLookAhead, turnLookAhead) : 20.0)
            .toDouble();
    final riderPoint =
        _matchedRoutePosition ?? LatLng(position.latitude, position.longitude);
    final target = _cameraTargetAhead(riderPoint, heading, lookAheadMeters);
    final turnZoomBoost = turnDistance <= 70
        ? 0.35
        : (turnDistance <= 140 ? 0.18 : 0.0);
    final navigationZoom =
        (19.0 - math.max(0.0, _speedKmh - 18.0) * 0.018 + turnZoomBoost)
            .clamp(18.0, 19.25)
            .toDouble();

    final camera = CameraPosition(
      target: target,
      // Respect a rider-selected zoom level. GPS follow still recentres on
      // the bike, but must not reset the zoom after every location update.
      zoom: (_manualMapZoom ?? (_navigating ? navigationZoom : 17.8))
          .clamp(14.0, 21.0)
          .toDouble(),
      tilt: _is3d ? (_navigating ? 62 : 55) : 0,
      bearing: heading,
    );
    // A short animation makes heading/location changes feel continuous.
    // Errors can occur if the map widget is being disposed during a route change.
    unawaited(
      map
          .animateCamera(
            CameraUpdate.newCameraPosition(camera),
            duration: const Duration(milliseconds: 260),
          )
          .catchError((Object _) {}),
    );
  }

  LatLng _cameraTargetAhead(
    LatLng position,
    double bearingDegrees,
    double distanceMeters,
  ) {
    const earthRadius = 6371000.0;
    final lat1 = position.latitude * math.pi / 180.0;
    final lon1 = position.longitude * math.pi / 180.0;
    final bearing = bearingDegrees * math.pi / 180.0;
    final angularDistance = distanceMeters / earthRadius;

    final lat2 = math.asin(
      math.sin(lat1) * math.cos(angularDistance) +
          math.cos(lat1) * math.sin(angularDistance) * math.cos(bearing),
    );
    final lon2 =
        lon1 +
        math.atan2(
          math.sin(bearing) * math.sin(angularDistance) * math.cos(lat1),
          math.cos(angularDistance) - math.sin(lat1) * math.sin(lat2),
        );
    return LatLng(lat2 * 180.0 / math.pi, lon2 * 180.0 / math.pi);
  }

  Future<void> _togglePerspective() async {
    setState(() => _is3d = !_is3d);
    final position = _position;
    if (position != null) {
      _lastCameraUpdateAt = null;
      _updateFollowCamera(position, force: true);
    } else if (_map != null) {
      await _map!.moveCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(target: _demoCenter, zoom: 17.8, tilt: _is3d ? 55 : 0),
        ),
      );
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
        'current': 'temperature_2m,relative_humidity_2m,precipitation,weather_code,wind_speed_10m',
        'timezone': 'auto',
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return;
      final current = (jsonDecode(response.body)['current'] as Map)
          .cast<String, dynamic>();
      final temp = (current['temperature_2m'] as num?)?.round();
      final wind = (current['wind_speed_10m'] as num?)?.round();
      final humidity = (current['relative_humidity_2m'] as num?)?.round();
      final precipitation = (current['precipitation'] as num?)?.toDouble() ?? 0;
      final code = (current['weather_code'] as num?)?.toInt() ?? 0;
      final condition = _weatherCondition(code);
      if (mounted && temp != null) {
        setState(() {
          _weatherText = '$temp°C';
          _lastWeatherUpdateAt = DateTime.now();
          _weatherDetail =
              '$condition · ${wind ?? '--'} km/h wind · ${humidity ?? '--'}% humidity${precipitation > 0 ? ' · ${precipitation.toStringAsFixed(1)} mm rain' : ''}';
        });
      }
    } catch (_) {
    } finally {
      _weatherLoading = false;
    }
  }

  String _weatherCondition(int code) {
    if (code == 0) return 'Clear';
    if ([1, 2, 3].contains(code)) return 'Partly cloudy';
    if ([45, 48].contains(code)) return 'Fog';
    if ([51, 53, 55, 56, 57].contains(code)) return 'Drizzle';
    if ([61, 63, 65, 66, 67, 80, 81, 82].contains(code)) return 'Rain';
    if ([71, 73, 75, 77, 85, 86].contains(code)) return 'Snow';
    if ([95, 96, 99].contains(code)) return 'Thunderstorm';
    return 'Conditions updated';
  }

  Future<void> _loadRideSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _fuelLevelPercent = prefs.getDouble('ride_fuel_percent') ?? 75;
        _fuelTankLitres = prefs.getDouble('ride_fuel_tank_l') ?? 13.5;
        _fuelEfficiencyKmPerLitre =
            prefs.getDouble('ride_fuel_efficiency') ?? 30;
      });
    } catch (_) {}
  }

  Future<void> _saveRideSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('ride_fuel_percent', _fuelLevelPercent);
    await prefs.setDouble('ride_fuel_tank_l', _fuelTankLitres);
    await prefs.setDouble('ride_fuel_efficiency', _fuelEfficiencyKmPerLitre);
  }

  double get _estimatedRangeKm =>
      _fuelTankLitres * (_fuelLevelPercent / 100) * _fuelEfficiencyKmPerLitre;

  bool get _isNightTime {
    final hour = DateTime.now().hour;
    return hour >= 19 || hour < 6;
  }

  Future<void> _refreshSpeedLimit(geo.Position from, geo.Position to) async {
    if (_googleMapsRestKey.isEmpty) return;
    final now = DateTime.now();
    if (_lastSpeedLimitLookup != null &&
        now.difference(_lastSpeedLimitLookup!) < const Duration(minutes: 2))
      return;
    if (!from.latitude.isFinite ||
        !to.latitude.isFinite ||
        geo.Geolocator.distanceBetween(
              from.latitude,
              from.longitude,
              to.latitude,
              to.longitude,
            ) <
            8)
      return;
    _lastSpeedLimitLookup = now;
    try {
      final path =
          '${from.latitude},${from.longitude}|${to.latitude},${to.longitude}';
      // Google only serves this endpoint to projects with the required Asset Tracking entitlement;
      // this optional lookup fails closed and never guesses a posted speed limit.
      final uri = Uri.https('roads.googleapis.com', '/v1/speedLimits', {
        'path': path,
        'units': 'KPH',
        'key': _googleMapsRestKey,
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200)
        return; // Roads Speed Limits may not be enabled for this project.
      final items = (jsonDecode(response.body)['speedLimits'] as List? ?? []);
      if (items.isEmpty) return;
      final item = items.first as Map;
      final value = (item['speedLimit'] as num?)?.toDouble();
      if (value != null && mounted) setState(() => _speedLimitKmh = value);
    } catch (_) {}
  }

  Future<void> _loadElevationProfile() async {
    if (_elevationSamples.isNotEmpty) {
      _showElevationSheet();
      return;
    }
    if (_routeCoordinates.length < 2) {
      _showMessage('Plan a route before opening the elevation profile.');
      return;
    }
    if (_googleMapsRestKey.isEmpty) {
      _showMessage(
        'Add GOOGLE_MAPS_REST_API_KEY and enable the Elevation API.',
      );
      return;
    }
    if (_elevationLoading) return;
    setState(() => _elevationLoading = true);
    try {
      final samples = <String>[];
      const count = 32;
      for (var i = 0; i < count; i++) {
        final index = (i * (_routeCoordinates.length - 1) / (count - 1))
            .round();
        final point = _routeCoordinates[index];
        samples.add('${point.latitude},${point.longitude}');
      }
      final uri = Uri.https('maps.googleapis.com', '/maps/api/elevation/json', {
        'locations': samples.join('|'),
        'key': _googleMapsRestKey,
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200)
        throw Exception('Elevation API HTTP ${response.statusCode}');
      final payload = jsonDecode(response.body) as Map<String, dynamic>;
      if (payload['status'] != 'OK')
        throw Exception(payload['error_message'] ?? payload['status']);
      final elevations = (payload['results'] as List? ?? [])
          .map((e) => ((e as Map)['elevation'] as num).toDouble())
          .toList();
      if (mounted) setState(() => _elevationSamples = elevations);
      if (mounted) _showElevationSheet();
    } catch (error) {
      _showMessage('Elevation profile unavailable: $error');
    } finally {
      if (mounted) setState(() => _elevationLoading = false);
    }
  }

  void _showElevationSheet() {
    if (_elevationSamples.isEmpty) return;
    final minElevation = _elevationSamples.reduce((a, b) => a < b ? a : b);
    final maxElevation = _elevationSamples.reduce((a, b) => a > b ? a : b);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'ELEVATION PROFILE',
              style: TextStyle(
                color: _accent,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Lowest ${minElevation.toStringAsFixed(0)} m  ·  Highest ${maxElevation.toStringAsFixed(0)} m',
              style: const TextStyle(color: _muted, fontSize: 12),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 120,
              width: double.infinity,
              child: CustomPaint(
                painter: _ElevationProfilePainter(_elevationSamples),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${_routeDistanceLabel()} route distance · Elevation samples from Google Elevation API',
              style: const TextStyle(color: _muted, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  String _googleApiError(http.Response response) {
    try {
      final data = jsonDecode(response.body);
      if (data is Map && data['error'] is Map) {
        return (data['error']['message'] ?? response.body).toString();
      }
    } catch (_) {}
    return response.body.isEmpty
        ? 'HTTP ${response.statusCode}'
        : response.body;
  }

  Future<void> _searchNearbyPlaces(String type, String label) async {
    final position = _position;
    if (_googleMapsRestKey.isEmpty) {
      _showMessage('Add GOOGLE_MAPS_REST_API_KEY to search nearby places.');
      return;
    }
    if (position == null) {
      _showMessage('Waiting for GPS before searching nearby places.');
      return;
    }
    _showMessage('Finding nearby $label…');
    try {
      final response = await http
          .post(
            Uri.https('places.googleapis.com', '/v1/places:searchNearby'),
            headers: {
              'Content-Type': 'application/json',
              'X-Goog-Api-Key': _googleMapsRestKey,
              'X-Goog-FieldMask': 'places.id,places.displayName,places.formattedAddress,places.location,places.rating,places.userRatingCount,places.currentOpeningHours.openNow',
            },
            body: jsonEncode({
              'includedTypes': [type],
              'maxResultCount': 15,
              'rankPreference': 'DISTANCE',
              'regionCode': 'IN',
              'languageCode': 'en',
              'locationRestriction': {
                'circle': {
                  'center': {
                    'latitude': position.latitude,
                    'longitude': position.longitude,
                  },
                  'radius': 8000.0,
                },
              },
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200)
        throw Exception(_googleApiError(response));
      final places = (jsonDecode(response.body)['places'] as List? ?? []);
      final results = <Map<String, dynamic>>[];
      final markers = <Marker>{};
      for (final raw in places) {
        if (raw is! Map) continue;
        final place = Map<String, dynamic>.from(raw);
        final location = place['location'] as Map?;
        final lat = (location?['latitude'] as num?)?.toDouble();
        final lng = (location?['longitude'] as num?)?.toDouble();
        final id = (place['id'] ?? '').toString();
        if (lat == null || lng == null || id.isEmpty) continue;
        place['distanceMeters'] = geo.Geolocator.distanceBetween(
          position.latitude,
          position.longitude,
          lat,
          lng,
        );
        results.add(place);
        final name = ((place['displayName'] as Map?)?['text'] ?? label)
            .toString();
        markers.add(
          Marker(
            markerId: MarkerId('poi-$id'),
            position: LatLng(lat, lng),
            infoWindow: InfoWindow(
              title: name,
              snippet: (place['formattedAddress'] ?? '').toString(),
            ),
            onTap: () => _showPlaceDetails(place),
          ),
        );
      }
      if (!mounted) return;
      setState(() {
        _poiResults = results;
        _poiMarkers
          ..clear()
          ..addAll(markers);
      });
      if (results.isEmpty) {
        _showMessage('No nearby $label found in an 8 km radius.');
      } else {
        _showNearbyResultsSheet(label);
      }
    } catch (error) {
      _showMessage('Nearby search failed: $error');
    }
  }

  void _showNearbyResultsSheet(String label) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * .72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'NEARBY $label'.toUpperCase(),
                        style: const TextStyle(
                          color: _accent,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                    Text(
                      '${_poiResults.length} places',
                      style: const TextStyle(color: _muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: Color(0xFF2A3945)),
              Expanded(
                child: ListView.separated(
                  itemCount: _poiResults.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 1, color: Color(0xFF263440)),
                  itemBuilder: (context, index) {
                    final place = _poiResults[index];
                    final name =
                        ((place['displayName'] as Map?)?['text'] ?? 'Place')
                            .toString();
                    final distance =
                        (place['distanceMeters'] as num?)?.toDouble() ?? 0;
                    final rating = (place['rating'] as num?)?.toDouble();
                    return ListTile(
                      leading: const CircleAvatar(
                        backgroundColor: _panel2,
                        child: Icon(Icons.place_rounded, color: _accent),
                      ),
                      title: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                        ),
                      ),
                      subtitle: Text(
                        '${distance < 1000 ? '${distance.round()} m' : '${(distance / 1000).toStringAsFixed(1)} km'}${rating == null ? '' : ' · ★ ${rating.toStringAsFixed(1)}'}\n${place['formattedAddress'] ?? ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: _muted, fontSize: 10),
                      ),
                      trailing: IconButton(
                        icon: const Icon(
                          Icons.navigation_rounded,
                          color: _accent,
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          final id = (place['id'] ?? '').toString();
                          _calculateRoute(
                            ((place['displayName'] as Map?)?['text'] ??
                                    'Selected place')
                                .toString(),
                            id,
                            previewOnly: true,
                          );
                        },
                      ),
                      onTap: () => _showPlaceDetails(place),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showPlaceDetails(Map<String, dynamic> place) {
    final name = ((place['displayName'] as Map?)?['text'] ?? 'Selected place')
        .toString();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                (place['formattedAddress'] ?? '').toString(),
                style: const TextStyle(color: _muted, fontSize: 11),
              ),
              const SizedBox(height: 8),
              Text(
                '${place['rating'] ?? 'No rating'}${place['currentOpeningHours'] is Map ? ((place['currentOpeningHours']['openNow'] == true) ? ' · Open now' : ' · Closed / hours unavailable') : ''}',
                style: const TextStyle(
                  color: _accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _calculateRoute(
                      name,
                      (place['id'] ?? '').toString(),
                      previewOnly: true,
                    );
                  },
                  icon: const Icon(Icons.directions_rounded),
                  label: const Text('ROUTE HERE'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _handleMapTap(LatLng point) {
    setState(() {
      _droppedPin = point;
      _droppedPinAddress = null;
    });
    unawaited(_resolveDroppedPinAddress(point));
    _showDroppedPinActions();
  }

  void _handleMapLongPress(LatLng point) {
    setState(() {
      _droppedPin = point;
      _droppedPinAddress = null;
    });
    unawaited(_resolveDroppedPinAddress(point));
    _showDroppedPinActions();
  }

  Future<void> _resolveDroppedPinAddress(LatLng point) async {
    if (_googleMapsRestKey.isEmpty) return;
    try {
      final uri = Uri.https('maps.googleapis.com', '/maps/api/geocode/json', {
        'latlng': '${point.latitude},${point.longitude}',
        'key': _googleMapsRestKey,
        'language': 'en',
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return;
      final payload = jsonDecode(response.body) as Map<String, dynamic>;
      if (payload['status'] != 'OK') return;
      final results = payload['results'] as List? ?? [];
      final address = results.isEmpty
          ? null
          : (results.first as Map)['formatted_address']?.toString();
      if (address != null && mounted && _droppedPin == point)
        setState(() => _droppedPinAddress = address);
    } catch (_) {}
  }

  void _showDroppedPinActions() {
    final point = _droppedPin;
    if (point == null || !mounted) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'DROPPED PIN',
                style: TextStyle(
                  color: _accent,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _droppedPinAddress ??
                    '${point.latitude.toStringAsFixed(6)}, ${point.longitude.toStringAsFixed(6)}',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
              if (_droppedPinAddress != null) const SizedBox(height: 5),
              if (_droppedPinAddress != null)
                Text(
                  '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}',
                  style: const TextStyle(color: _muted, fontSize: 9),
                ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        Clipboard.setData(
                          ClipboardData(
                            text: '${point.latitude},${point.longitude}',
                          ),
                        );
                        _showMessage('Coordinates copied.');
                      },
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('COPY'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _calculateRoute(
                          'Dropped pin',
                          null,
                          destinationPoint: point,
                          previewOnly: true,
                        );
                      },
                      icon: const Icon(Icons.navigation_rounded),
                      label: const Text('ROUTE HERE'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openMapTools() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 22),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'MAP & RIDE TOOLS',
                    style: TextStyle(
                      color: _accent,
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _toolChip(
                        'TRAFFIC',
                        _trafficEnabled,
                        Icons.traffic_rounded,
                        () {
                          setState(() => _trafficEnabled = !_trafficEnabled);
                          setSheetState(() {});
                        },
                      ),
                      _toolChip(
                        'LAYER: $_mapLayer',
                        _mapLayer != 'NORMAL',
                        Icons.layers_rounded,
                        () {
                          _cycleMapLayer();
                          setSheetState(() {});
                        },
                      ),
                      _toolChip(
                        'STYLE: $_mapStyleMode',
                        _mapStyleMode != 'DAY',
                        Icons.dark_mode_rounded,
                        () {
                          _cycleMapStyleMode();
                          setSheetState(() {});
                        },
                      ),
                      _toolChip('HUD', _hudMode, Icons.view_in_ar_rounded, () {
                        setState(() => _hudMode = !_hudMode);
                        setSheetState(() {});
                      }),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'FIND NEARBY',
                    style: TextStyle(
                      color: _muted,
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _toolChip(
                        'PETROL',
                        false,
                        Icons.local_gas_station_rounded,
                        () {
                          Navigator.pop(ctx);
                          _searchNearbyPlaces('gas_station', 'petrol pumps');
                        },
                      ),
                      _toolChip(
                        'EV CHARGING',
                        false,
                        Icons.ev_station_rounded,
                        () {
                          Navigator.pop(ctx);
                          _searchNearbyPlaces(
                            'electric_vehicle_charging_station',
                            'EV chargers',
                          );
                        },
                      ),
                      _toolChip('FOOD', false, Icons.restaurant_rounded, () {
                        Navigator.pop(ctx);
                        _searchNearbyPlaces('restaurant', 'restaurants');
                      }),
                      _toolChip(
                        'HOSPITAL',
                        false,
                        Icons.local_hospital_rounded,
                        () {
                          Navigator.pop(ctx);
                          _searchNearbyPlaces('hospital', 'hospitals');
                        },
                      ),
                      _toolChip('ATM', false, Icons.atm_rounded, () {
                        Navigator.pop(ctx);
                        _searchNearbyPlaces('atm', 'ATMs');
                      }),
                      _toolChip(
                        'PARKING',
                        false,
                        Icons.local_parking_rounded,
                        () {
                          Navigator.pop(ctx);
                          _searchNearbyPlaces('parking', 'parking');
                        },
                      ),
                      _toolChip(
                        'BIKE REPAIR',
                        false,
                        Icons.build_circle_rounded,
                        () {
                          Navigator.pop(ctx);
                          _searchNearbyPlaces(
                            'motorcycle_repair_shop',
                            'motorcycle repair shops',
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openRouteOptions();
                          },
                          icon: const Icon(Icons.alt_route_rounded),
                          label: const Text('ROUTE OPTIONS'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _loadElevationProfile();
                          },
                          icon: const Icon(Icons.show_chart_rounded),
                          label: Text(
                            _elevationLoading ? 'LOADING…' : 'ELEVATION',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openFuelSettings();
                          },
                          icon: const Icon(Icons.local_gas_station_outlined),
                          label: const Text('FUEL & RANGE'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _showWeatherDetails();
                          },
                          icon: const Icon(Icons.cloud_outlined),
                          label: const Text('WEATHER'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _showGroupRideTools();
                      },
                      icon: const Icon(Icons.groups_rounded),
                      label: const Text('GROUP RIDE / SHARE LOCATION'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _cycleMapLayer() {
    const modes = ['NORMAL', 'SATELLITE', 'TERRAIN', 'HYBRID'];
    setState(
      () => _mapLayer = modes[(modes.indexOf(_mapLayer) + 1) % modes.length],
    );
  }

  void _cycleMapStyleMode() {
    const modes = ['AUTO', 'DAY', 'NIGHT'];
    setState(
      () => _mapStyleMode =
          modes[(modes.indexOf(_mapStyleMode) + 1) % modes.length],
    );
  }

  Future<void> _resetMapNorth() async {
    final position = _position;
    final target = position == null
        ? _demoCenter
        : LatLng(position.latitude, position.longitude);
    final zoom = (_manualMapZoom ?? (_navigating ? 18.5 : 17.8))
        .clamp(14.0, 21.0)
        .toDouble();
    setState(() {
      _followRide = false;
      _is3d = false;
    });
    final map = _map;
    if (map != null) {
      try {
        await map.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(target: target, zoom: zoom, tilt: 0, bearing: 0),
          ),
        );
      } catch (_) {}
    }
  }

  Widget _toolChip(
    String label,
    bool selected,
    IconData icon,
    VoidCallback onTap,
  ) {
    return ActionChip(
      avatar: Icon(icon, size: 15, color: selected ? _accent : _muted),
      label: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w900,
          color: selected ? _accent : Colors.white,
        ),
      ),
      backgroundColor: selected ? _accent.withValues(alpha: .13) : _panel2,
      side: BorderSide(
        color: selected
            ? _accent.withValues(alpha: .6)
            : const Color(0xFF354957),
      ),
      onPressed: onTap,
    );
  }

  void _showWeatherDetails() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'RIDE WEATHER',
              style: TextStyle(
                color: _accent,
                fontWeight: FontWeight.w900,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _weatherDetail ?? 'Weather not available yet.',
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
            const SizedBox(height: 8),
            const Text(
              'Weather data from Open-Meteo. Check local alerts before riding.',
              style: TextStyle(color: _muted, fontSize: 10),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _loadWeather,
                child: const Text('REFRESH'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openFuelSettings() {
    var fuel = _fuelLevelPercent;
    var tank = _fuelTankLitres;
    var efficiency = _fuelEfficiencyKmPerLitre;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: _panel,
          title: const Text('FUEL & RANGE'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Fuel level ${fuel.round()}%',
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                  Slider(
                    value: fuel,
                    min: 0,
                    max: 100,
                    divisions: 20,
                    onChanged: (v) => setDialogState(() => fuel = v),
                  ),
                  Text(
                    'Tank capacity ${tank.toStringAsFixed(1)} L',
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                  Slider(
                    value: tank,
                    min: 5,
                    max: 25,
                    divisions: 40,
                    onChanged: (v) => setDialogState(() => tank = v),
                  ),
                  Text(
                    'Average efficiency ${efficiency.toStringAsFixed(0)} km/L',
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                  Slider(
                    value: efficiency,
                    min: 10,
                    max: 60,
                    divisions: 50,
                    onChanged: (v) => setDialogState(() => efficiency = v),
                  ),
                  Text(
                    'Estimated range: ${(tank * fuel / 100 * efficiency).round()} km',
                    style: const TextStyle(
                      color: _accent,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('CANCEL'),
            ),
            FilledButton(
              onPressed: () {
                setState(() {
                  _fuelLevelPercent = fuel;
                  _fuelTankLitres = tank;
                  _fuelEfficiencyKmPerLitre = efficiency;
                });
                _saveRideSettings();
                Navigator.pop(ctx);
              },
              child: const Text('SAVE'),
            ),
          ],
        ),
      ),
    );
  }

  void _showGroupRideTools() {
    final position = _position;
    final point = position == null
        ? null
        : LatLng(position.latitude, position.longitude);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'GROUP RIDE',
              style: TextStyle(
                color: _accent,
                fontWeight: FontWeight.w900,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Share a meeting point or route link with your riding group. Live rider-to-rider tracking is not enabled yet because this project has no group-room backend connected.',
              style: TextStyle(color: _muted, fontSize: 11),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: point == null
                    ? null
                    : () {
                        final url =
                            'https://www.google.com/maps?q=${point.latitude},${point.longitude}';
                        Clipboard.setData(
                          ClipboardData(text: 'RIDE TFT meet-up point: $url'),
                        );
                        Navigator.pop(ctx);
                        _showMessage(
                          'Meeting-point link copied. This is a location snapshot, not live tracking.',
                        );
                      },
                icon: const Icon(Icons.copy_rounded),
                label: const Text('COPY CURRENT MEETING POINT'),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'For live group rides, connect a shared Firebase / Supabase realtime room and add participant authentication + location-sharing consent.',
              style: TextStyle(color: _muted, fontSize: 9),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openRouteOptions() async {
    final choices = <(String, String, IconData)>[
      ('FASTEST', 'Live-traffic fastest route', Icons.bolt_rounded),
      (
        'SHORTEST',
        'Shortest distance among returned alternatives',
        Icons.straighten_rounded,
      ),
      (
        'SCENIC',
        'Longest available alternative (not a scenic-road guarantee)',
        Icons.landscape_rounded,
      ),
      (
        'AVOID_HIGHWAYS',
        'Prefer routes without highways',
        Icons.signpost_rounded,
      ),
      ('AVOID_TOLLS', 'Prefer routes without toll roads', Icons.toll_rounded),
    ];

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        final media = MediaQuery.of(ctx);
        final maxSheetHeight = media.size.height * 0.82;
        return AnimatedPadding(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 34,
                        height: 4,
                        decoration: BoxDecoration(
                          color: _muted.withValues(alpha: .55),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'ROUTE PREFERENCE',
                      style: TextStyle(
                        color: _accent,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ...choices.map((choice) {
                      final selected = _routePreference == choice.$1;
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        minVerticalPadding: 5,
                        visualDensity: const VisualDensity(vertical: -2),
                        leading: Icon(
                          choice.$3,
                          color: selected ? _accent : _muted,
                          size: 21,
                        ),
                        title: Text(
                          choice.$1.replaceAll('_', ' '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: selected ? _accent : Colors.white,
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                          ),
                        ),
                        subtitle: Text(
                          choice.$2,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: _muted, fontSize: 10),
                        ),
                        trailing: selected
                            ? const Icon(
                                Icons.check_circle_rounded,
                                color: _accent,
                                size: 19,
                              )
                            : null,
                        onTap: () async {
                          Navigator.pop(ctx);
                          if (!mounted) return;
                          setState(() {
                            _routePreference = choice.$1;
                            _avoidHighways = choice.$1 == 'AVOID_HIGHWAYS';
                            _avoidTolls = choice.$1 == 'AVOID_TOLLS';
                            _preferredAlternativeIndex = 0;
                            _forceAlternativeSelection = false;
                          });
                          final name = _destinationName;
                          final id = _destinationPlaceId;
                          final point = _destinationPoint;
                          if (name != null && (id != null || point != null)) {
                            await _calculateRoute(
                              name,
                              id,
                              destinationPoint: point,
                              previewOnly: _routePreviewMode,
                            );
                          }
                        },
                      );
                    }),
                    if (_routeOptions.length > 1) ...[
                      const Divider(color: Color(0xFF344652), height: 18),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'AVAILABLE ALTERNATIVES',
                          style: TextStyle(
                            color: _muted,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      ..._routeOptions.asMap().entries.map((entry) {
                        final option = entry.value;
                        final selected = entry.key == _selectedRouteOption;
                        final distance =
                            (option['distanceMeters'] as num?)?.toDouble() ?? 0;
                        final duration =
                            (option['durationSeconds'] as num?)?.toDouble() ??
                            0;
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                          ),
                          title: Text(
                            'Route ${entry.key + 1}${selected ? ' · SELECTED' : ''}',
                            style: TextStyle(
                              color: selected ? _accent : Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 11,
                            ),
                          ),
                          subtitle: Text(
                            '${(distance / 1000).toStringAsFixed(1)} km · ${(duration / 60).round()} min',
                            style: const TextStyle(color: _muted, fontSize: 10),
                          ),
                          trailing: selected
                              ? const Icon(
                                  Icons.check_rounded,
                                  color: _accent,
                                  size: 18,
                                )
                              : null,
                          onTap: () async {
                            Navigator.pop(ctx);
                            if (!mounted) return;
                            setState(() {
                              _preferredAlternativeIndex = entry.key;
                              _forceAlternativeSelection = true;
                            });
                            final name = _destinationName;
                            final id = _destinationPlaceId;
                            final point = _destinationPoint;
                            if (name != null && (id != null || point != null)) {
                              await _calculateRoute(
                                name,
                                id,
                                destinationPoint: point,
                                previewOnly: _routePreviewMode,
                              );
                            }
                          },
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _openDestinationSearch() async {
    if (_googleMapsRestKey.isEmpty) {
      _showMessage('Add GOOGLE_MAPS_REST_API_KEY to your .env file first.');
      return;
    }

    _searchController.clear();
    _suggestions = [];
    _searchDebounce?.cancel();
    var requestGeneration = 0;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, dialogSetState) {
          Future<void> runSearch(String input) async {
            final query = input.trim();
            if (query.isEmpty) {
              requestGeneration++;
              dialogSetState(() {
                _suggestions = [];
                _searching = false;
              });
              return;
            }
            final generation = ++requestGeneration;
            dialogSetState(() => _searching = true);
            try {
              final body = <String, dynamic>{
                'input': query,
                'includedRegionCodes': ['in'],
                'languageCode': 'en',
                'regionCode': 'IN',
                'includeQueryPredictions': false,
              };
              final position = _position;
              if (position != null) {
                body['locationBias'] = {
                  'circle': {
                    'center': {
                      'latitude': position.latitude,
                      'longitude': position.longitude,
                    },
                    'radius': 30000.0,
                  },
                };
              }
              final response = await http
                  .post(
                    Uri.https(
                      'places.googleapis.com',
                      '/v1/places:autocomplete',
                    ),
                    headers: {
                      'Content-Type': 'application/json',
                      'X-Goog-Api-Key': _googleMapsRestKey,
                      'X-Goog-FieldMask': 'suggestions.placePrediction.placeId,suggestions.placePrediction.text,suggestions.placePrediction.structuredFormat',
                    },
                    body: jsonEncode(body),
                  )
                  .timeout(const Duration(seconds: 10));
              if (response.statusCode != 200) {
                throw Exception(
                  'Google Places returned ${response.statusCode}: ${_googleApiError(response)}',
                );
              }
              final payload = jsonDecode(response.body) as Map<String, dynamic>;
              final suggestions = <Map<String, dynamic>>[];
              for (final raw in (payload['suggestions'] as List? ?? [])) {
                if (raw is! Map || raw['placePrediction'] is! Map) continue;
                final prediction = Map<String, dynamic>.from(
                  raw['placePrediction'] as Map,
                );
                final structured = prediction['structuredFormat'] is Map
                    ? Map<String, dynamic>.from(
                        prediction['structuredFormat'] as Map,
                      )
                    : <String, dynamic>{};
                final mainText = structured['mainText'] is Map
                    ? (structured['mainText']['text'] ?? '').toString()
                    : '';
                final secondaryText = structured['secondaryText'] is Map
                    ? (structured['secondaryText']['text'] ?? '').toString()
                    : '';
                final fullText = prediction['text'] is Map
                    ? (prediction['text']['text'] ?? '').toString()
                    : '';
                final placeId = (prediction['placeId'] ?? '').toString();
                if (placeId.isEmpty) continue;
                suggestions.add({
                  'placeId': placeId,
                  'name': mainText.isNotEmpty ? mainText : fullText,
                  'address': secondaryText,
                  'fullText': fullText,
                });
              }
              if (generation == requestGeneration && dialogContext.mounted) {
                dialogSetState(() => _suggestions = suggestions);
              }
            } catch (error) {
              if (generation == requestGeneration && dialogContext.mounted) {
                _showMessage('Search failed: $error');
              }
            } finally {
              if (generation == requestGeneration && dialogContext.mounted) {
                dialogSetState(() => _searching = false);
              }
            }
          }

          void scheduleSearch(String input) {
            _searchDebounce?.cancel();
            if (input.trim().isEmpty) {
              dialogSetState(() {
                _suggestions = [];
                _searching = false;
              });
              return;
            }
            _searchDebounce = Timer(
              const Duration(milliseconds: 350),
              () => runSearch(input),
            );
          }

          Future<void> selectSuggestion(Map<String, dynamic> item) async {
            _searchDebounce?.cancel();
            final placeId = (item['placeId'] ?? '').toString();
            final name = (item['name'] ?? 'Selected destination').toString();
            final address = (item['address'] ?? '').toString();
            if (placeId.isEmpty) return;
            if (!dialogContext.mounted) return;
            Navigator.pop(dialogContext);
            _lastRerouteAt = null;
            _offRouteSamples = 0;
            _routeProgressSegmentIndex = 0;
            await _calculateRoute(
              address.isEmpty ? name : '$name · $address',
              placeId,
              previewOnly: true,
            );
          }

          final media = MediaQuery.of(context);
          final keyboardVisible = media.viewInsets.bottom > 0;
          // Dialog already avoids the keyboard via its viewInsets. Keep this
          // cap slightly below the remaining viewport and let the suggestions
          // list use whatever height is left.
          final availableHeight =
              media.size.height - media.viewInsets.bottom - 20;
          final dialogMaxHeight = math.max(
            112.0,
            math.min(keyboardVisible ? 250.0 : 440.0, availableHeight),
          );

          return Dialog(
            backgroundColor: _panel,
            insetPadding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: keyboardVisible ? 4 : 12,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: _accent.withValues(alpha: .22)),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 520,
                maxHeight: dialogMaxHeight,
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  12,
                  keyboardVisible ? 5 : 10,
                  12,
                  keyboardVisible ? 5 : 8,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.max,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: keyboardVisible ? 30 : 36,
                          height: keyboardVisible ? 30 : 36,
                          decoration: BoxDecoration(
                            color: _accent.withValues(alpha: .12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            Icons.route_rounded,
                            color: _accent,
                            size: keyboardVisible ? 18 : 22,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'PLAN A RIDE',
                                style: TextStyle(
                                  fontSize: keyboardVisible ? 12 : 15,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 1.1,
                                ),
                              ),
                              if (!keyboardVisible) ...[
                                const SizedBox(height: 2),
                                const Text(
                                  'Search for your destination',
                                  style: TextStyle(color: _muted, fontSize: 11),
                                ),
                              ],
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          visualDensity: VisualDensity.compact,
                          constraints: BoxConstraints.tightFor(
                            width: keyboardVisible ? 30 : 40,
                            height: keyboardVisible ? 30 : 40,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: () {
                            _searchDebounce?.cancel();
                            Navigator.pop(dialogContext);
                          },
                          icon: const Icon(
                            Icons.close_rounded,
                            color: _muted,
                            size: 19,
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: keyboardVisible ? 3 : 8),
                    TextField(
                      controller: _searchController,
                      autofocus: true,
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                      decoration: InputDecoration(
                        isDense: keyboardVisible,
                        hintText: 'Destination, road or place',
                        hintStyle: const TextStyle(color: _muted, fontSize: 13),
                        prefixIcon: const Icon(
                          Icons.search_rounded,
                          color: _accent,
                        ),
                        prefixIconConstraints: keyboardVisible
                            ? const BoxConstraints.tightFor(
                                width: 38,
                                height: 38,
                              )
                            : null,
                        suffixIcon: _searching
                            ? const Padding(
                                padding: EdgeInsets.all(10),
                                child: SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            : IconButton(
                                tooltip: 'Search',
                                visualDensity: VisualDensity.compact,
                                constraints: keyboardVisible
                                    ? const BoxConstraints.tightFor(
                                        width: 38,
                                        height: 38,
                                      )
                                    : null,
                                padding: EdgeInsets.zero,
                                icon: const Icon(Icons.arrow_forward_rounded),
                                onPressed: () {
                                  _searchDebounce?.cancel();
                                  runSearch(_searchController.text);
                                },
                              ),
                        suffixIconConstraints: keyboardVisible
                            ? const BoxConstraints.tightFor(
                                width: 38,
                                height: 38,
                              )
                            : null,
                        filled: true,
                        fillColor: _panel2,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: keyboardVisible ? 7 : 14,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(13),
                          borderSide: BorderSide(
                            color: Colors.white.withValues(alpha: .06),
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(13),
                          borderSide: const BorderSide(
                            color: _accent,
                            width: 1.2,
                          ),
                        ),
                      ),
                      onChanged: scheduleSearch,
                      onSubmitted: (value) {
                        _searchDebounce?.cancel();
                        runSearch(value);
                      },
                    ),
                    SizedBox(height: keyboardVisible ? 2 : 4),
                    Expanded(
                      child: _suggestions.isEmpty
                          ? Center(
                              child: keyboardVisible
                                  ? Text(
                                      _searching
                                          ? 'Searching…'
                                          : (_searchController.text
                                                    .trim()
                                                    .isEmpty
                                                ? 'Type to search for a place'
                                                : 'No places found. Try another search.'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: _muted,
                                        fontSize: 10,
                                      ),
                                    )
                                  : Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          _searching
                                              ? Icons.travel_explore
                                              : Icons
                                                    .location_searching_rounded,
                                          color: _muted.withValues(alpha: .65),
                                          size: 30,
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          _searching
                                              ? 'Finding places…'
                                              : (_searchController.text
                                                        .trim()
                                                        .isEmpty
                                                    ? 'Start typing to find a destination'
                                                    : 'No places found. Try another search.'),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: _muted,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                            )
                          : ListView.separated(
                              itemCount: _suggestions.length,
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              separatorBuilder: (_, __) => Divider(
                                height: 1,
                                color: Colors.white.withValues(alpha: .06),
                              ),
                              itemBuilder: (_, index) {
                                final item = _suggestions[index];
                                return ListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  minVerticalPadding: 3,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  leading: const Icon(
                                    Icons.place_rounded,
                                    color: _accent,
                                    size: 21,
                                  ),
                                  title: Text(
                                    (item['name'] ?? '').toString(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  subtitle: Text(
                                    (item['address'] ?? '').toString(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: _muted,
                                      fontSize: 10,
                                    ),
                                  ),
                                  trailing: const Icon(
                                    Icons.north_west_rounded,
                                    color: _muted,
                                    size: 16,
                                  ),
                                  onTap: () => selectSuggestion(item),
                                );
                              },
                            ),
                    ),
                    if (!keyboardVisible) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          const Text(
                            'Powered by Google',
                            style: TextStyle(color: _muted, fontSize: 9),
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: () {
                              _searchDebounce?.cancel();
                              Navigator.pop(dialogContext);
                            },
                            child: const Text('CANCEL'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    _searchDebounce?.cancel();
  }

  int _indexOfMin(List<Map<String, dynamic>> items, String key) {
    if (items.isEmpty) return 0;
    var best = 0;
    for (var i = 1; i < items.length; i++) {
      final value = (items[i][key] as num?)?.toDouble() ?? double.infinity;
      final current = (items[best][key] as num?)?.toDouble() ?? double.infinity;
      if (value < current) best = i;
    }
    return best;
  }

  int _indexOfMax(List<Map<String, dynamic>> items, String key) {
    if (items.isEmpty) return 0;
    var best = 0;
    for (var i = 1; i < items.length; i++) {
      final value = (items[i][key] as num?)?.toDouble() ?? -double.infinity;
      final current =
          (items[best][key] as num?)?.toDouble() ?? -double.infinity;
      if (value > current) best = i;
    }
    return best;
  }

  Future<bool> _calculateRoute(
    String name,
    String? destinationPlaceId, {
    String? travelMode,
    LatLng? destinationPoint,
    bool previewOnly = false,
  }) async {
    final origin = _position;
    if (origin == null) {
      _showMessage('Waiting for a GPS fix before calculating the route.');
      return false;
    }
    if (_routeRequestInFlight) return false;
    final requestedTravelMode = travelMode ?? _travelMode;
    _routeRequestInFlight = true;
    if (mounted) {
      setState(() {
        _routeLoading = true;
        _destinationName = name;
      });
    }

    try {
      final extraComputations = <String>[
        'TRAFFIC_ON_POLYLINE',
        'FLYOVER_INFO_ON_POLYLINE',
      ];
      if (requestedTravelMode == 'DRIVE')
        extraComputations.add('NARROW_ROAD_INFO_ON_POLYLINE');
      final fieldMask = <String>[
        'routes.distanceMeters',
        'routes.duration',
        'routes.staticDuration',
        'routes.polyline.encodedPolyline',
        'routes.legs.steps.distanceMeters',
        'routes.legs.steps.startLocation',
        'routes.legs.steps.endLocation',
        'routes.legs.steps.navigationInstruction.instructions',
        'routes.legs.steps.navigationInstruction.maneuver',
        'routes.travelAdvisory.speedReadingIntervals',
        'routes.polylineDetails.flyoverInfo',
      ];
      if (requestedTravelMode == 'DRIVE')
        fieldMask.add('routes.polylineDetails.narrowRoadInfo');
      final requestBody = {
        'origin': {
          'location': {
            'latLng': {
              'latitude': origin.latitude,
              'longitude': origin.longitude,
            },
          },
        },
        'destination': destinationPoint == null
            ? {'placeId': destinationPlaceId}
            : {
                'location': {
                  'latLng': {
                    'latitude': destinationPoint.latitude,
                    'longitude': destinationPoint.longitude,
                  },
                },
              },
        'travelMode': requestedTravelMode,
        'routingPreference': _routePreference == 'FASTEST'
            ? 'TRAFFIC_AWARE_OPTIMAL'
            : 'TRAFFIC_AWARE',
        'computeAlternativeRoutes': true,
        'extraComputations': extraComputations,
        'routeModifiers': {
          'avoidHighways': _avoidHighways,
          'avoidTolls': _avoidTolls,
        },
        'languageCode': 'en-IN',
        'units': 'METRIC',
      };
      final routesUri = Uri.https(
        'routes.googleapis.com',
        '/directions/v2:computeRoutes',
      );
      var response = await http
          .post(
            routesUri,
            headers: {
              'Content-Type': 'application/json',
              'X-Goog-Api-Key': _googleMapsRestKey,
              'X-Goog-FieldMask': fieldMask.join(','),
            },
            body: jsonEncode(requestBody),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        final failure = _googleApiError(response);
        final lowerFailure = failure.toLowerCase();
        // Flyover/narrow-road metadata is a pre-GA India-only extension. Retry
        // without that optional metadata when it is unsupported for a route.
        if (lowerFailure.contains('flyover') ||
            lowerFailure.contains('narrow') ||
            lowerFailure.contains('extra computation') ||
            lowerFailure.contains('extracomputations') ||
            lowerFailure.contains('traffic_on_polyline')) {
          final fallbackBody = Map<String, dynamic>.from(requestBody)
            ..remove('extraComputations');
          final fallbackFields = fieldMask
              .where(
                (field) =>
                    !field.contains('travelAdvisory') &&
                    !field.contains('polylineDetails'),
              )
              .toList();
          response = await http
              .post(
                routesUri,
                headers: {
                  'Content-Type': 'application/json',
                  'X-Goog-Api-Key': _googleMapsRestKey,
                  'X-Goog-FieldMask': fallbackFields.join(','),
                },
                body: jsonEncode(fallbackBody),
              )
              .timeout(const Duration(seconds: 20));
        }
      }
      if (response.statusCode != 200) {
        throw Exception(
          'Google Routes returned ${response.statusCode}: ${_googleApiError(response)}',
        );
      }

      final payload = jsonDecode(response.body) as Map<String, dynamic>;
      final routes = payload['routes'] as List?;
      if (routes == null || routes.isEmpty) {
        final modeLabel = requestedTravelMode == 'DRIVE'
            ? 'car'
            : 'two-wheeler';
        throw Exception('Google did not return a $modeLabel route.');
      }
      final routeMaps = routes
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (routeMaps.isEmpty)
        throw Exception('Google did not return route details.');
      _routeOptions = routeMaps.asMap().entries.map((entry) {
        final item = entry.value;
        return <String, dynamic>{
          'index': entry.key,
          'distanceMeters': (item['distanceMeters'] as num?)?.toDouble() ?? 0,
          'durationSeconds': _parseGoogleDurationSeconds(
            item['duration'] ?? item['staticDuration'],
          ),
          'polyline':
              (item['polyline'] as Map?)?['encodedPolyline']?.toString() ?? '',
        };
      }).toList();
      var selectedIndex = 0;
      if (_forceAlternativeSelection &&
          _preferredAlternativeIndex >= 0 &&
          _preferredAlternativeIndex < routeMaps.length) {
        selectedIndex = _preferredAlternativeIndex;
      } else if (_routePreference == 'SHORTEST') {
        selectedIndex = _indexOfMin(_routeOptions, 'distanceMeters');
      } else if (_routePreference == 'SCENIC') {
        selectedIndex = _indexOfMax(_routeOptions, 'distanceMeters');
      } else {
        selectedIndex = _indexOfMin(_routeOptions, 'durationSeconds');
      }
      _selectedRouteOption = selectedIndex;
      final route = routeMaps[selectedIndex];
      final encodedPolyline =
          (route['polyline'] as Map?)?['encodedPolyline']?.toString() ?? '';
      final points = _decodeGooglePolyline(encodedPolyline);
      if (points.length < 2) {
        throw Exception('Route geometry was missing from the response.');
      }

      final steps = <RouteStep>[];
      for (final legRaw in (route['legs'] as List? ?? [])) {
        if (legRaw is! Map) continue;
        for (final stepRaw in (legRaw['steps'] as List? ?? [])) {
          if (stepRaw is! Map) continue;
          final step = Map<String, dynamic>.from(stepRaw);
          final instructionData = step['navigationInstruction'] is Map
              ? Map<String, dynamic>.from(step['navigationInstruction'] as Map)
              : <String, dynamic>{};
          final maneuver = (instructionData['maneuver'] ?? '').toString();
          // DEPART is not an upcoming junction turn. The first actionable step
          // should be the next turn/roundabout/merge along the planned route.
          if (maneuver.toUpperCase().contains('DEPART')) continue;

          final startLocation = step['startLocation'] is Map
              ? Map<String, dynamic>.from(step['startLocation'] as Map)
              : <String, dynamic>{};
          final endLocation = step['endLocation'] is Map
              ? Map<String, dynamic>.from(step['endLocation'] as Map)
              : <String, dynamic>{};
          final routeStepLocation = startLocation['latLng'] is Map
              ? Map<String, dynamic>.from(startLocation['latLng'] as Map)
              : (endLocation['latLng'] is Map
                    ? Map<String, dynamic>.from(endLocation['latLng'] as Map)
                    : <String, dynamic>{});
          final latitude = (routeStepLocation['latitude'] as num?)?.toDouble();
          final longitude = (routeStepLocation['longitude'] as num?)
              ?.toDouble();
          if (latitude == null || longitude == null) continue;

          final instruction = (instructionData['instructions'] ?? 'Continue')
              .toString()
              .replaceAll(RegExp(r'<[^>]*>'), ' ')
              .replaceAll('&nbsp;', ' ')
              .replaceAll('&amp;', '&')
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
          steps.add(
            RouteStep(
              instruction: instruction,
              roadName: '',
              distanceMeters: (step['distanceMeters'] as num?)?.toDouble() ?? 0,
              location: LatLng(latitude, longitude),
              type: maneuver,
              modifier: '',
            ),
          );
        }
      }

      // Routes API returns protobuf Duration values such as "1234s".
      // Prefer duration, then staticDuration as a fallback. Do not interpret
      // the raw string as minutes or milliseconds.
      final durationSeconds = _parseGoogleDurationSeconds(
        route['duration'] ?? route['staticDuration'],
      );
      final distanceMeters = (route['distanceMeters'] as num?)?.toDouble();
      final cumulativeMeters = <double>[0.0];
      for (var i = 0; i < points.length - 1; i++) {
        final segmentMeters = geo.Geolocator.distanceBetween(
          points[i].latitude,
          points[i].longitude,
          points[i + 1].latitude,
          points[i + 1].longitude,
        );
        cumulativeMeters.add(cumulativeMeters.last + segmentMeters);
      }
      // A maneuver belongs to its real Google Routes endLocation, not to a
      // proportional share of the route. Proportional estimates drift badly
      // on long routes and can announce the wrong turn too early or too late.
      final stepProgressMeters = <double>[];
      var previousStepProgress = 0.0;
      for (final step in steps) {
        final progress = _routeDistanceAtPoint(
          step.location,
          points,
          cumulativeMeters,
        );
        previousStepProgress = math.max(previousStepProgress, progress);
        stepProgressMeters.add(previousStepProgress);
      }
      if (durationSeconds <= 0) {
        throw Exception('Google returned a route without a valid travel time.');
      }

      if (!mounted) return false;
      setState(() {
        _routeCoordinates = points;
        _routeCumulativeMeters = cumulativeMeters;
        _stepProgressMeters = stepProgressMeters;
        _routeProgressMeters = 0;
        _routeRemainingMeters = distanceMeters ?? cumulativeMeters.last;
        _matchedRoutePosition = null;
        _announcedStepIndex = -1;
        _announcedCueLevel = 0;
        _lastRouteProgressUpdateAt = null;
        _routeSteps = steps;
        _stepIndex = 0;
        _routeProgressSegmentIndex = 0;
        _offRouteSamples = 0;
        _lastOffRouteCheckAt = null;
        _destinationPlaceId = destinationPlaceId;
        _destinationPoint = destinationPoint;
        _destinationName = name;
        _arrivalAnnounced = false;
        _routeDistanceMeters = distanceMeters;
        _routeDurationSeconds = durationSeconds;
        _mapPolylines..clear();
        for (var i = 0; i < _routeOptions.length; i++) {
          if (i == selectedIndex) continue;
          final altPoints = _decodeGooglePolyline(
            (_routeOptions[i]['polyline'] ?? '').toString(),
          );
          if (altPoints.length > 1) {
            _mapPolylines.add(
              Polyline(
                polylineId: PolylineId('route-alternative-$i'),
                points: altPoints,
                color: const Color(0x887C9AAF),
                width: 6,
                zIndex: 2,
                consumeTapEvents: false,
              ),
            );
          }
        }
        _mapPolylines
          ..add(
            Polyline(
              polylineId: const PolylineId('route-casing'),
              points: points,
              color: const Color(0xFF082B63),
              width: 18,
              startCap: Cap.roundCap,
              endCap: Cap.roundCap,
              jointType: JointType.round,
              zIndex: 4,
            ),
          )
          ..add(
            Polyline(
              polylineId: const PolylineId('active-route'),
              points: points,
              color: const Color(0xFF0066FF),
              width: 11,
              startCap: Cap.roundCap,
              endCap: Cap.roundCap,
              jointType: JointType.round,
              zIndex: 5,
            ),
          );
        final advisory = route['travelAdvisory'] as Map?;
        final trafficIntervals =
            advisory?['speedReadingIntervals'] as List? ?? [];
        for (
          var trafficIndex = 0;
          trafficIndex < trafficIntervals.length;
          trafficIndex++
        ) {
          final interval = trafficIntervals[trafficIndex] as Map;
          final first =
              (interval['startPolylinePointIndex'] as num?)?.toInt() ?? 0;
          final last =
              (interval['endPolylinePointIndex'] as num?)?.toInt() ??
              (points.length - 1);
          final fromIndex = first.clamp(0, points.length - 1).toInt();
          final toIndex = last.clamp(0, points.length - 1).toInt();
          if (toIndex <= fromIndex) continue;
          final speed = (interval['speed'] ?? 'NORMAL')
              .toString()
              .toUpperCase();
          final trafficColor = speed.contains('JAM')
              ? const Color(0xFFFF4545)
              : speed.contains('SLOW')
              ? const Color(0xFFFFB547)
              : const Color(0xFF4BD59A);
          _mapPolylines.add(
            Polyline(
              polylineId: PolylineId('traffic-$trafficIndex'),
              points: points.sublist(fromIndex, toIndex + 1),
              color: trafficColor,
              width: 7,
              zIndex: 6,
            ),
          );
        }
        _routeFeatureMarkers.clear();
        final polylineDetails = route['polylineDetails'] as Map?;
        final flyovers = polylineDetails?['flyoverInfo'] as List? ?? [];
        for (
          var featureIndex = 0;
          featureIndex < flyovers.length;
          featureIndex++
        ) {
          final feature = flyovers[featureIndex] as Map;
          final bounds = feature['polylinePointIndex'] as Map?;
          final start = (bounds?['startIndex'] as num?)?.toInt() ?? 0;
          final end = (bounds?['endIndex'] as num?)?.toInt() ?? start;
          final center = ((start + end) / 2)
              .round()
              .clamp(0, points.length - 1)
              .toInt();
          _routeFeatureMarkers.add(
            Marker(
              markerId: MarkerId('flyover-$featureIndex'),
              position: points[center],
              icon: BitmapDescriptor.defaultMarkerWithHue(
                BitmapDescriptor.hueAzure,
              ),
              infoWindow: const InfoWindow(
                title: 'Flyover / elevated road',
                snippet: 'Stay on the highlighted route and follow road signs',
              ),
            ),
          );
        }
        final narrowRoads = polylineDetails?['narrowRoadInfo'] as List? ?? [];
        for (
          var featureIndex = 0;
          featureIndex < narrowRoads.length;
          featureIndex++
        ) {
          final feature = narrowRoads[featureIndex] as Map;
          final bounds = feature['polylinePointIndex'] as Map?;
          final start = (bounds?['startIndex'] as num?)?.toInt() ?? 0;
          final center = start.clamp(0, points.length - 1).toInt();
          _routeFeatureMarkers.add(
            Marker(
              markerId: MarkerId('narrow-road-$featureIndex'),
              position: points[center],
              icon: BitmapDescriptor.defaultMarkerWithHue(
                BitmapDescriptor.hueOrange,
              ),
              infoWindow: const InfoWindow(
                title: 'Narrow road',
                snippet: 'Reduce speed and ride carefully',
              ),
            ),
          );
        }
        _navigating = !previewOnly;
        _routePreviewMode = previewOnly;
        _followRide = true;
        _navigationPage = 0;
      });

      // Do not fit the entire route into the viewport here: that zooms the
      // map far out and fights the live rider-follow camera. Keep the camera
      // centred on the latest GPS fix at navigation zoom instead.
      if (_navigationPageController.hasClients) {
        _navigationPageController.jumpToPage(0);
      }
      final cameraPosition = _position ?? origin;
      _lastCameraUpdateAt = null;
      if (previewOnly && _map != null) {
        try {
          final sw = LatLng(
            points.map((e) => e.latitude).reduce((a, b) => a < b ? a : b),
            points.map((e) => e.longitude).reduce((a, b) => a < b ? a : b),
          );
          final ne = LatLng(
            points.map((e) => e.latitude).reduce((a, b) => a > b ? a : b),
            points.map((e) => e.longitude).reduce((a, b) => a > b ? a : b),
          );
          await _map!.animateCamera(
            CameraUpdate.newLatLngBounds(
              LatLngBounds(southwest: sw, northeast: ne),
              64,
            ),
          );
        } catch (_) {
          _updateFollowCamera(cameraPosition, force: true);
        }
      } else {
        _updateFollowCamera(cameraPosition, force: true);
      }
      if (requestedTravelMode == 'TWO_WHEELER') {
        _showMessage(
          'Google two-wheeler route ready. Two-wheeler routes are beta; follow road signs and ride safely.',
        );
      } else {
        _showMessage(
          'Google car route ready. Follow road signs and drive safely.',
        );
      }
      return true;
    } catch (error) {
      _showMessage('Could not calculate route: $error');
      return false;
    } finally {
      _routeRequestInFlight = false;
      if (mounted) setState(() => _routeLoading = false);
    }
  }

  void _startNavigationFromPreview() {
    if (!_routePreviewMode || _routeCoordinates.length < 2) return;
    setState(() {
      _routePreviewMode = false;
      _navigating = true;
      _routeProgressMeters = 0;
      _routeRemainingMeters = _routeDistanceMeters;
      _stepIndex = 0;
      _routeProgressSegmentIndex = 0;
      _announcedStepIndex = -1;
      _announcedCueLevel = 0;
      _arrivalAnnounced = false;
      _followRide = true;
    });
    final position = _position;
    if (position != null) {
      _lastCameraUpdateAt = null;
      _updateFollowCamera(position, force: true);
    }
  }

  Future<void> _switchTravelMode(String nextMode) async {
    if (_routeLoading || _routeRequestInFlight || nextMode == _travelMode) {
      return;
    }
    final destination = _destinationName;
    final placeId = _destinationPlaceId;
    final destinationPoint = _destinationPoint;
    if ((!_navigating && !_routePreviewMode) ||
        destination == null ||
        (placeId == null && destinationPoint == null))
      return;

    final previousMode = _travelMode;
    setState(() => _travelMode = nextMode);
    final success = await _calculateRoute(
      destination,
      placeId,
      travelMode: nextMode,
      destinationPoint: destinationPoint,
      previewOnly: _routePreviewMode,
    );
    if (!success && mounted) {
      setState(() => _travelMode = previousMode);
    }
  }

  Widget _buildTravelModeToggle() {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xF20B1720),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFF435766)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _travelModeOption(
            mode: 'TWO_WHEELER',
            label: 'BIKE',
            icon: Icons.two_wheeler_rounded,
          ),
          const SizedBox(width: 3),
          _travelModeOption(
            mode: 'DRIVE',
            label: 'CAR',
            icon: Icons.directions_car_rounded,
          ),
        ],
      ),
    );
  }

  Widget _travelModeOption({
    required String mode,
    required String label,
    required IconData icon,
  }) {
    final selected = _travelMode == mode;
    return Material(
      color: selected ? const Color(0xFF1267D6) : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: (_routeLoading || _routeRequestInFlight)
            ? null
            : () => _switchTravelMode(mode),
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          height: 31,
          width: 76,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: selected ? Colors.white : _muted),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: selected ? Colors.white : _muted,
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  letterSpacing: .65,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _parseGoogleDurationSeconds(dynamic value) {
    if (value is num) return value.toDouble();
    if (value == null) return 0;
    final text = value.toString().trim();
    final match = RegExp(r'^([0-9]+(?:\.[0-9]+)?)s$').firstMatch(text);
    if (match == null) return 0;
    return double.tryParse(match.group(1)!) ?? 0;
  }

  List<LatLng> _decodeGooglePolyline(String encoded) {
    final points = <LatLng>[];
    var index = 0;
    var latitude = 0;
    var longitude = 0;
    while (index < encoded.length) {
      var result = 0;
      var shift = 0;
      int byte;
      do {
        if (index >= encoded.length) return points;
        byte = encoded.codeUnitAt(index++) - 63;
        result |= (byte & 0x1f) << shift;
        shift += 5;
      } while (byte >= 0x20);
      final deltaLatitude = (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
      latitude += deltaLatitude;

      result = 0;
      shift = 0;
      do {
        if (index >= encoded.length) return points;
        byte = encoded.codeUnitAt(index++) - 63;
        result |= (byte & 0x1f) << shift;
        shift += 5;
      } while (byte >= 0x20);
      final deltaLongitude = (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
      longitude += deltaLongitude;
      points.add(LatLng(latitude / 1e5, longitude / 1e5));
    }
    return points;
  }

  double _routeDistanceAtPoint(
    LatLng target,
    List<LatLng> points,
    List<double> cumulativeMeters,
  ) {
    var bestDistance = double.infinity;
    var bestProgress = 0.0;
    for (var i = 0; i < points.length - 1; i++) {
      final fraction = _segmentProjectionFraction(
        target.latitude,
        target.longitude,
        points[i],
        points[i + 1],
      );
      final a = points[i];
      final b = points[i + 1];
      final projected = LatLng(
        a.latitude + (b.latitude - a.latitude) * fraction,
        a.longitude + (b.longitude - a.longitude) * fraction,
      );
      final distance = geo.Geolocator.distanceBetween(
        target.latitude,
        target.longitude,
        projected.latitude,
        projected.longitude,
      );
      if (distance < bestDistance) {
        bestDistance = distance;
        final segmentLength = cumulativeMeters[i + 1] - cumulativeMeters[i];
        bestProgress = cumulativeMeters[i] + segmentLength * fraction;
      }
    }
    return bestProgress;
  }

  void _refreshRouteProgress(geo.Position position) {
    if (_routeCumulativeMeters.length != _routeCoordinates.length ||
        _routeCumulativeMeters.length < 2) {
      _matchedRoutePosition = null;
      return;
    }
    final now = DateTime.now();
    final lastUpdate = _lastRouteProgressUpdateAt;
    if (lastUpdate != null &&
        now.difference(lastUpdate) < const Duration(milliseconds: 250)) {
      return;
    }
    _lastRouteProgressUpdateAt = now;

    // Match only to a short forward window. This avoids snapping to a distant
    // loop, a road already travelled, or a later parallel section of the route.
    final first = math.max(0, _routeProgressSegmentIndex - 1).toInt();
    final last = math
        .min(_routeCoordinates.length - 2, _routeProgressSegmentIndex + 45)
        .toInt();
    var nearestDistance = double.infinity;
    var nearestIndex = _routeProgressSegmentIndex;
    var nearestFraction = 0.0;
    LatLng? nearestProjected;

    for (var i = first; i <= last; i++) {
      final a = _routeCoordinates[i];
      final b = _routeCoordinates[i + 1];
      final fraction = _segmentProjectionFraction(
        position.latitude,
        position.longitude,
        a,
        b,
      );
      final projected = LatLng(
        a.latitude + (b.latitude - a.latitude) * fraction,
        a.longitude + (b.longitude - a.longitude) * fraction,
      );
      final distance = geo.Geolocator.distanceBetween(
        position.latitude,
        position.longitude,
        projected.latitude,
        projected.longitude,
      );
      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearestIndex = i;
        nearestFraction = fraction;
        nearestProjected = projected;
      }
    }

    if (nearestProjected == null ||
        nearestIndex < _routeProgressSegmentIndex - 1) {
      _matchedRoutePosition = null;
      return;
    }

    // Snap the visible rider arrow to the planned road only when the GPS fix
    // is close enough and its course broadly agrees with the road direction.
    // Otherwise show the raw GPS position so an off-route rider is not falsely
    // drawn on the planned road.
    final reportedAccuracy = position.accuracy.isFinite
        ? position.accuracy
        : 30.0;
    final snapThreshold = math
        .max(8.0, math.min(32.0, reportedAccuracy * 1.15))
        .toDouble();
    final hasReliableCourse =
        position.speed >= 2.5 &&
        position.heading.isFinite &&
        position.heading >= 0;
    var courseAgrees = true;
    if (hasReliableCourse) {
      final roadBearing = _bearingBetween(
        _routeCoordinates[nearestIndex],
        _routeCoordinates[nearestIndex + 1],
      );
      final delta = ((roadBearing - position.heading + 540) % 360) - 180;
      courseAgrees = delta.abs() <= 65.0;
    }
    final accuracySupportsRoadSnap =
        position.accuracy.isFinite && position.accuracy <= 45.0;
    _matchedRoutePosition =
        accuracySupportsRoadSnap &&
            nearestDistance <= snapThreshold &&
            courseAgrees
        ? nearestProjected
        : null;

    final acceptableDistance = math.max(
      65.0,
      position.accuracy.isFinite ? position.accuracy * 1.5 : 65.0,
    );
    if (nearestDistance > acceptableDistance) return;

    _routeProgressSegmentIndex = math
        .max(_routeProgressSegmentIndex, nearestIndex)
        .toInt();
    final segmentLength =
        _routeCumulativeMeters[nearestIndex + 1] -
        _routeCumulativeMeters[nearestIndex];
    final matchedProgress =
        _routeCumulativeMeters[nearestIndex] + segmentLength * nearestFraction;
    _routeProgressMeters = math
        .max(_routeProgressMeters, matchedProgress)
        .toDouble();

    final polylineLength = _routeCumulativeMeters.last;
    if (polylineLength <= 0) return;
    final remainingFraction = (1.0 - _routeProgressMeters / polylineLength)
        .clamp(0.0, 1.0)
        .toDouble();
    final routeTotalMeters = _routeDistanceMeters ?? polylineLength;
    _routeRemainingMeters = routeTotalMeters * remainingFraction;
  }

  double _bearingBetween(LatLng from, LatLng to) {
    final lat1 = from.latitude * math.pi / 180.0;
    final lat2 = to.latitude * math.pi / 180.0;
    final deltaLon = (to.longitude - from.longitude) * math.pi / 180.0;
    final y = math.sin(deltaLon) * math.cos(lat2);
    final x =
        math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(deltaLon);
    return (math.atan2(y, x) * 180.0 / math.pi + 360.0) % 360.0;
  }

  double _segmentProjectionFraction(
    double lat,
    double lon,
    LatLng a,
    LatLng b,
  ) {
    final cosLat = math.cos(lat * math.pi / 180);
    final ax = (a.longitude - lon) * 111320 * cosLat;
    final ay = (a.latitude - lat) * 110540;
    final bx = (b.longitude - lon) * 111320 * cosLat;
    final by = (b.latitude - lat) * 110540;
    final dx = bx - ax;
    final dy = by - ay;
    final lengthSquared = dx * dx + dy * dy;
    if (lengthSquared == 0) return 0.0;
    return ((-ax * dx - ay * dy) / lengthSquared).clamp(0.0, 1.0).toDouble();
  }

  double? _distanceToCurrentStepMeters(geo.Position position) {
    if (_stepIndex >= _routeSteps.length) return null;
    if (_stepProgressMeters.length == _routeSteps.length) {
      return math
          .max(0.0, _stepProgressMeters[_stepIndex] - _routeProgressMeters)
          .toDouble();
    }
    final step = _routeSteps[_stepIndex];
    return geo.Geolocator.distanceBetween(
      position.latitude,
      position.longitude,
      step.location.latitude,
      step.location.longitude,
    );
  }

  void _updateNavigationProgress(geo.Position position) {
    if (!_navigating || _routeCoordinates.length < 2) return;

    _refreshRouteProgress(position);
    if (!_arrivalAnnounced &&
        (_routeRemainingMeters ?? double.infinity) <= 35) {
      _arrivalAnnounced = true;
      if (_turnSpeechReady)
        unawaited(_speakTurnCue('You have arrived at your destination.'));
      _showMessage('You have arrived at your destination.');
    }

    // Step locations are Google Routes step START locations (where the action
    // happens). Keep the current instruction visible until the rider has
    // physically passed that maneuver, then show the next action.
    var advancedStep = false;
    while (_routeSteps.isNotEmpty &&
        _stepIndex < _routeSteps.length - 1 &&
        _stepProgressMeters.length == _routeSteps.length &&
        _routeProgressMeters >= _stepProgressMeters[_stepIndex] + 12.0) {
      _stepIndex++;
      advancedStep = true;
    }
    if (advancedStep) {
      _announcedStepIndex = -1;
      _announcedCueLevel = 0;
      if (mounted) setState(() {});
    }

    if (_routeSteps.isNotEmpty && _stepIndex < _routeSteps.length) {
      final distanceToStep =
          _distanceToCurrentStepMeters(position) ?? double.infinity;
      _maybeAnnounceUpcomingTurn(distanceToStep);
    }

    final now = DateTime.now();
    final lastCheck = _lastOffRouteCheckAt;
    final canCheckOffRoute =
        lastCheck == null ||
        now.difference(lastCheck) >= const Duration(milliseconds: 900);
    if (!canCheckOffRoute ||
        (_destinationPlaceId == null && _destinationPoint == null) ||
        _routeRequestInFlight) {
      return;
    }

    // Do not let a low-quality stationary GPS fix trigger repeated route calls.
    if (!position.accuracy.isFinite ||
        position.accuracy > 65 ||
        !position.speed.isFinite ||
        position.speed < 1.0) {
      _offRouteSamples = 0;
      return;
    }
    _lastOffRouteCheckAt = now;

    // Match against a bounded window ahead of the rider. Searching the entire
    // route can incorrectly snap the rider to a distant/parallel route segment.
    final firstSegment = math.max(0, _routeProgressSegmentIndex - 1).toInt();
    final lastSegment = math
        .min(_routeCoordinates.length - 2, _routeProgressSegmentIndex + 100)
        .toInt();
    var nearestDistance = double.infinity;
    var nearestSegmentIndex = _routeProgressSegmentIndex;
    for (var i = firstSegment; i <= lastSegment; i++) {
      final candidate = _distanceToSegmentMeters(
        position.latitude,
        position.longitude,
        _routeCoordinates[i],
        _routeCoordinates[i + 1],
      );
      if (candidate < nearestDistance) {
        nearestDistance = candidate;
        nearestSegmentIndex = i;
      }
    }

    final offRouteThreshold = math
        .max(28.0, math.min(55.0, position.accuracy * 1.1))
        .toDouble();
    if (nearestDistance <= offRouteThreshold) {
      _routeProgressSegmentIndex = math
          .max(_routeProgressSegmentIndex, nearestSegmentIndex)
          .toInt();
      _offRouteSamples = 0;
      return;
    }

    // Two consecutive samples avoid reacting to one bad GPS point, while the
    // 900 ms cadence and shorter cooldown make a genuine deviation feel quick.
    _offRouteSamples++;
    final lastReroute = _lastRerouteAt;
    final cooldownComplete =
        lastReroute == null ||
        now.difference(lastReroute) >= const Duration(seconds: 8);
    if (_offRouteSamples >= 2 && cooldownComplete) {
      final destination = _destinationName;
      final placeId = _destinationPlaceId;
      final destinationPoint = _destinationPoint;
      if (destination != null &&
          (placeId != null || destinationPoint != null)) {
        _lastRerouteAt = now;
        _offRouteSamples = 0;
        _announcedStepIndex = -1;
        _announcedCueLevel = 0;
        unawaited(_turnTts.stop());
        _showMessage('Route changed. Finding a new way to your destination…');
        unawaited(
          _calculateRoute(
            destination,
            placeId,
            destinationPoint: destinationPoint,
          ).then<void>((_) {}),
        );
      }
    }
  }

  String _spokenManeuver(RouteStep step) {
    final maneuver = step.type.toUpperCase();
    if (maneuver.contains('ROUNDABOUT')) {
      final exit = _roundaboutExit(step);
      if (exit != null) return 'take the $exit exit at the roundabout';
      return 'continue through the roundabout';
    }

    final action = _maneuverLabel(step).toLowerCase();
    final road = _maneuverDetail(step);
    if (road.isEmpty) return action;
    return '$action onto $road';
  }

  void _maybeAnnounceUpcomingTurn(double distanceMeters) {
    if (!_turnSpeechReady || !distanceMeters.isFinite || distanceMeters < 0) {
      return;
    }
    if (_announcedStepIndex != _stepIndex) {
      _announcedStepIndex = _stepIndex;
      _announcedCueLevel = 0;
    }
    final step = _routeSteps[_stepIndex];
    final maneuver = _spokenManeuver(step);

    // A second short cue at 25 m functions like a "turn now" reminder. If GPS
    // jumps directly inside 25 m, speak only the closer cue, not both at once.
    if (distanceMeters <= 25.0 && _announcedCueLevel < 2) {
      _announcedCueLevel = 2;
      unawaited(_speakTurnCue('$maneuver now.'));
    } else if (distanceMeters <= 100.0 && _announcedCueLevel < 1) {
      _announcedCueLevel = 1;
      unawaited(_speakTurnCue('In 100 metres, $maneuver.'));
    }
  }

  double _distanceToSegmentMeters(double lat, double lon, LatLng a, LatLng b) {
    final fraction = _segmentProjectionFraction(lat, lon, a, b);
    final projected = LatLng(
      a.latitude + (b.latitude - a.latitude) * fraction,
      a.longitude + (b.longitude - a.longitude) * fraction,
    );
    return geo.Geolocator.distanceBetween(
      lat,
      lon,
      projected.latitude,
      projected.longitude,
    );
  }

  String? _roundaboutExit(RouteStep step) {
    final instruction = step.instruction
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    const wordOrdinals = <String, String>{
      'first': '1ST',
      'second': '2ND',
      'third': '3RD',
      'fourth': '4TH',
      'fifth': '5TH',
      'sixth': '6TH',
      'seventh': '7TH',
      'eighth': '8TH',
      'ninth': '9TH',
      'tenth': '10TH',
    };
    const ordinal =
        r'(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|\d{1,2}(?:st|nd|rd|th)?)';
    final match =
        RegExp(
          r'\b(?:take|use|follow)?\s*(?:the\s+)?(' + ordinal + r')\s+exit\b',
          caseSensitive: false,
        ).firstMatch(instruction) ??
        RegExp(
          r'\bexit\s+(?:number\s+)?(' + ordinal + r')\b',
          caseSensitive: false,
        ).firstMatch(instruction);
    if (match == null) return null;
    final value = match.group(1)!.toLowerCase();
    return wordOrdinals[value] ?? value.toUpperCase();
  }

  String _maneuverLabel(RouteStep step) {
    final maneuver = step.type.toUpperCase();
    if (maneuver.contains('ROUNDABOUT')) {
      final exit = _roundaboutExit(step);
      return exit == null ? 'AT THE ROUNDABOUT' : 'TAKE $exit EXIT';
    }
    if (maneuver.contains('UTURN')) return 'MAKE A U-TURN';
    if (maneuver.contains('SHARP_LEFT')) return 'TURN SHARPLY LEFT';
    if (maneuver.contains('SLIGHT_LEFT') || maneuver.contains('FORK_LEFT')) {
      return maneuver.contains('FORK') ? 'KEEP LEFT' : 'BEAR LEFT';
    }
    if (maneuver.contains('TURN_LEFT') || maneuver == 'RAMP_LEFT') {
      return maneuver == 'RAMP_LEFT' ? 'TAKE LEFT RAMP' : 'TURN LEFT';
    }
    if (maneuver.contains('SHARP_RIGHT')) return 'TURN SHARPLY RIGHT';
    if (maneuver.contains('SLIGHT_RIGHT') || maneuver.contains('FORK_RIGHT')) {
      return maneuver.contains('FORK') ? 'KEEP RIGHT' : 'BEAR RIGHT';
    }
    if (maneuver.contains('TURN_RIGHT') || maneuver == 'RAMP_RIGHT') {
      return maneuver == 'RAMP_RIGHT' ? 'TAKE RIGHT RAMP' : 'TURN RIGHT';
    }
    if (maneuver.contains('MERGE')) return 'MERGE';
    if (maneuver.contains('FERRY_TRAIN')) return 'BOARD THE TRAIN';
    if (maneuver.contains('FERRY')) return 'TAKE THE FERRY';
    if (maneuver.contains('DESTINATION')) return 'ARRIVE AT DESTINATION';
    if (maneuver.contains('DEPART') || maneuver.contains('STRAIGHT')) {
      return 'CONTINUE STRAIGHT';
    }
    if (maneuver.contains('NAME_CHANGE')) return 'CONTINUE';

    // Never turn a compass heading such as HEAD SOUTHWEST into turn guidance.
    // If Google's enum is unspecified, infer only an explicit left/right action.
    final instruction = step.instruction.toLowerCase();
    if (RegExp(r'\b(left|turn left)\b').hasMatch(instruction))
      return 'TURN LEFT';
    if (RegExp(r'\b(right|turn right)\b').hasMatch(instruction))
      return 'TURN RIGHT';
    if (RegExp(r'\broundabout\b').hasMatch(instruction)) {
      final exit = _roundaboutExit(step);
      return exit == null ? 'AT THE ROUNDABOUT' : 'TAKE $exit EXIT';
    }
    return 'CONTINUE STRAIGHT';
  }

  IconData _maneuverIcon(RouteStep step) {
    final maneuver = step.type.toUpperCase();
    if (maneuver.contains('ROUNDABOUT')) return Icons.alt_route_rounded;
    if (maneuver.contains('UTURN')) {
      return maneuver.contains('RIGHT')
          ? Icons.u_turn_right_rounded
          : Icons.u_turn_left_rounded;
    }
    if (maneuver.contains('LEFT')) return Icons.turn_left_rounded;
    if (maneuver.contains('RIGHT')) return Icons.turn_right_rounded;
    if (maneuver.contains('MERGE')) return Icons.alt_route_rounded;
    if (maneuver.contains('FERRY')) return Icons.directions_boat_rounded;
    return Icons.straight_rounded;
  }

  String _maneuverDetail(RouteStep step) {
    final instruction = step.instruction
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (instruction.isEmpty) return '';
    if (step.type.toUpperCase().contains('ROUNDABOUT')) return '';

    // Show a street name only when it can be extracted confidently.
    final roadMatch = RegExp(
      r'\b(?:to stay on|onto|toward|towards|on)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(instruction);
    if (roadMatch == null) return '';
    var road = roadMatch.group(1)!.trim();
    road = road.replaceFirst(RegExp(r'\s*\([^)]*\).*$'), '').trim();
    road = road.replaceFirst(RegExp(r'[,;].*$'), '').trim();
    road = road.replaceAll(RegExp(r'\s+'), ' ');
    if (road.isEmpty || road.length > 48) return '';
    return road.toUpperCase();
  }

  String _formatTurnDistance(double? meters) {
    if (meters == null || !meters.isFinite) return '--';
    if (meters >= 1000) return '${(meters / 1000).toStringAsFixed(1)} km';
    return '${meters.round()} m';
  }

  Widget _navigationBanner() {
    if (_routeSteps.isEmpty || _stepIndex >= _routeSteps.length) {
      return const SizedBox.shrink();
    }
    final step = _routeSteps[_stepIndex];
    final pos = _position;
    final distance = pos == null ? null : _distanceToCurrentStepMeters(pos);
    final detail = _maneuverDetail(step);

    return Container(
      constraints: const BoxConstraints(minHeight: 66, maxHeight: 72),
      padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
      decoration: BoxDecoration(
        color: const Color(0xF20B1720),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _accent.withValues(alpha: .65), width: 1.1),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 13,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 52,
            decoration: BoxDecoration(
              color: const Color(0xFF1267D6),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(_maneuverIcon(step), color: Colors.white, size: 29),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'NEXT TURN',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _accent,
                    fontWeight: FontWeight.w900,
                    fontSize: 8,
                    letterSpacing: 1,
                  ),
                ),
                Text(
                  _maneuverLabel(step),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                    height: 1.05,
                  ),
                ),
                Text(
                  detail.isEmpty ? 'FOLLOW THE HIGHLIGHTED ROUTE' : detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF9EB0BF),
                    fontSize: 8,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Container(width: 1, height: 42, color: const Color(0xFF344957)),
          const SizedBox(width: 7),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _formatTurnDistance(distance),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 18,
                  height: 1,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 3),
              const Text(
                'TO TURN',
                style: TextStyle(
                  color: _accent,
                  fontSize: 7,
                  fontWeight: FontWeight.w900,
                  letterSpacing: .8,
                ),
              ),
            ],
          ),
          IconButton(
            tooltip: 'End navigation',
            onPressed: _stopNavigation,
            icon: const Icon(Icons.close_rounded, color: _muted, size: 18),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 28, height: 32),
            padding: EdgeInsets.zero,
          ),
        ],
      ),
    );
  }

  Future<void> _stopNavigation() async {
    setState(() {
      _navigating = false;
      _routePreviewMode = false;
      _navigationPage = 0;
      _routeSteps = [];
      _routeCoordinates = [];
      _routeCumulativeMeters = [];
      _stepProgressMeters = [];
      _routeProgressMeters = 0;
      _routeRemainingMeters = null;
      _matchedRoutePosition = null;
      _announcedStepIndex = -1;
      _announcedCueLevel = 0;
      _lastRouteProgressUpdateAt = null;
      _routeProgressSegmentIndex = 0;
      _offRouteSamples = 0;
      _lastOffRouteCheckAt = null;
      _mapPolylines.clear();
      _destinationName = null;
      _destinationPlaceId = null;
      _destinationPoint = null;
      _routeOptions = [];
      _poiMarkers.clear();
      _routeFeatureMarkers.clear();
      _droppedPin = null;
      _droppedPinAddress = null;
    });
    unawaited(_turnTts.stop());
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

  double? get _remainingRouteSeconds {
    final totalSeconds = _routeDurationSeconds;
    final totalPolylineMeters = _routeCumulativeMeters.isEmpty
        ? null
        : _routeCumulativeMeters.last;
    if (totalSeconds == null || totalSeconds <= 0 || !totalSeconds.isFinite) {
      return null;
    }
    if (totalPolylineMeters == null || totalPolylineMeters <= 0) {
      return totalSeconds;
    }
    final remainingMeters =
        _routeRemainingMeters ?? _routeDistanceMeters ?? totalPolylineMeters;
    final totalMeters = _routeDistanceMeters ?? totalPolylineMeters;
    if (totalMeters <= 0) return totalSeconds;
    return totalSeconds *
        (remainingMeters / totalMeters).clamp(0.0, 1.0).toDouble();
  }

  String _routeDistanceLabel() {
    final meters = _routeRemainingMeters ?? _routeDistanceMeters;
    if (meters == null || !meters.isFinite) return '--';
    return meters >= 1000
        ? '${(meters / 1000).toStringAsFixed(1)} km'
        : '${meters.round()} m';
  }

  String _routeDurationLabel() {
    final seconds = _remainingRouteSeconds;
    if (seconds == null || !seconds.isFinite || seconds <= 0) return '--';
    final minutes = (seconds / 60).ceil();
    if (minutes >= 60) {
      return '${minutes ~/ 60} h ${minutes % 60} min';
    }
    return '$minutes min';
  }

  String _routeArrivalLabel() {
    final seconds = _remainingRouteSeconds;
    if (seconds == null || !seconds.isFinite || seconds <= 0) return '--:--';
    final arrival = DateTime.now().add(Duration(seconds: seconds.ceil()));
    final hour = arrival.hour.toString().padLeft(2, '0');
    final minute = arrival.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // The destination dialog handles keyboard insets itself. Keeping the
      // cockpit viewport stable prevents the dashboard behind it from being
      // squeezed into a few pixels when the landscape keyboard appears.
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (_navigating || _routePreviewMode) {
              return _buildActiveNavigationLayout(constraints);
            }
            final width = constraints.maxWidth;
            final compact = width < 760 || constraints.maxHeight < 460;
            // The map remains the primary, permanently visible surface. The
            // dashboard to its right is an independent horizontal strip so
            // controls never get squeezed into narrow columns.
            // Keep the map as the primary surface while reserving enough
            // width for the complete dashboard (speed/trip + compass/telemetry).
            // This avoids leaving the second card clipped off-screen on phones.
            final mapWidth = (width * (compact ? 0.52 : 0.56))
                .clamp(0.0, width)
                .toDouble();
            return Padding(
              padding: EdgeInsets.fromLTRB(
                compact ? 6 : 10,
                compact ? 4 : 7,
                compact ? 6 : 10,
                compact ? 5 : 8,
              ),
              child: Column(
                children: [
                  _buildTopBar(compact),
                  SizedBox(height: compact ? 5 : 8),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(width: mapWidth, child: _buildMapPanel()),
                        SizedBox(width: compact ? 6 : 8),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(15),
                            child: Container(
                              decoration: BoxDecoration(
                                color: const Color(0xFF0B1219),
                                border: Border.all(
                                  color: const Color(0xFF253440),
                                ),
                                borderRadius: BorderRadius.circular(15),
                              ),
                              child: Scrollbar(
                                controller: _dashboardScrollController,
                                thumbVisibility: true,
                                child: SingleChildScrollView(
                                  controller: _dashboardScrollController,
                                  scrollDirection: Axis.horizontal,
                                  physics: const BouncingScrollPhysics(),
                                  padding: EdgeInsets.all(compact ? 6 : 8),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: compact ? 150 : 190,
                                        child: _buildSpeedPanel(compact),
                                      ),
                                      SizedBox(width: compact ? 6 : 8),
                                      SizedBox(
                                        width: compact ? 135 : 165,
                                        child: _buildTelemetryPanel(compact),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Keep media and ride-session controls available during
                  // navigation too; the compact bar preserves cockpit features.
                  SizedBox(height: compact ? 5 : 8),
                  _buildBottomBar(compact),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildActiveNavigationLayout(BoxConstraints constraints) {
    final compact = constraints.maxHeight < 430;
    return Padding(
      padding: EdgeInsets.fromLTRB(8, compact ? 3 : 6, 8, compact ? 3 : 6),
      child: Column(
        children: [
          _buildTopBar(true),
          const SizedBox(height: 5),
          Expanded(
            child: PageView(
              controller: _navigationPageController,
              onPageChanged: (page) => setState(() => _navigationPage = page),
              children: [
                _buildMapPanel(),
                _buildNavigationDashboardPage(compact),
              ],
            ),
          ),
          SizedBox(
            height: 25,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _navigationPageDot(0, 'MAP'),
                const SizedBox(width: 12),
                _navigationPageDot(1, 'DASHBOARD'),
                const SizedBox(width: 12),
                Text(
                  _navigationPage == 0
                      ? 'SWIPE LEFT FOR DASHBOARD'
                      : 'SWIPE RIGHT FOR MAP',
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 8,
                    fontWeight: FontWeight.w800,
                    letterSpacing: .7,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _navigationPageDot(int page, String label) {
    final selected = _navigationPage == page;
    return InkWell(
      onTap: () => _navigationPageController.animateToPage(
        page,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? _accent.withValues(alpha: .16) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? _accent : const Color(0xFF344652),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? _accent : _muted,
            fontSize: 8,
            fontWeight: FontWeight.w900,
            letterSpacing: .8,
          ),
        ),
      ),
    );
  }

  Widget _buildNavigationDashboardPage(bool compact) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0B1219),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF253440)),
      ),
      padding: const EdgeInsets.all(6),
      child: Column(
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildSpeedPanel(compact)),
                const SizedBox(width: 6),
                Expanded(child: _buildTelemetryPanel(compact)),
              ],
            ),
          ),
          const SizedBox(height: 5),
          _buildBottomBar(true),
        ],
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
    if (compact) {
      return Column(
        children: [
          Expanded(
            flex: 6,
            child: _surface(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _eyebrow('LIVE SPEED'),
                    Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          speedText,
                          style: const TextStyle(
                            fontSize: 46,
                            height: .9,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -2,
                            color: Colors.white,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    const Center(
                      child: Text(
                        'KM / H',
                        style: TextStyle(
                          color: _muted,
                          fontSize: 9,
                          letterSpacing: 2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _speedArc(),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _miniStat(
                          'AVG',
                          _rideStartedAt == null || _rideSeconds == 0
                              ? '--'
                              : (_tripMeters / _rideSeconds * 3.6)
                                    .toStringAsFixed(0),
                        ),
                        _miniStat(
                          'MAX',
                          _gpsAvailable
                              ? _maxSpeedKmh.toStringAsFixed(0)
                              : '--',
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 5),
          Expanded(
            flex: 3,
            child: _surface(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _eyebrow('TRIP DISTANCE'),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${(_tripMeters / 1000).toStringAsFixed(1)} km',
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        const Icon(
                          Icons.timer_outlined,
                          size: 12,
                          color: _accent,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            _duration,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: _muted, fontSize: 10),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        Expanded(
          flex: 6,
          child: _surface(
            padding: const EdgeInsets.all(10),
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _eyebrow('LIVE SPEED'),
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            speedText,
                            style: const TextStyle(
                              fontSize: 64,
                              height: .95,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -3,
                              color: Colors.white,
                              fontFeatures: [FontFeature.tabularFigures()],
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
                  _speedArc(),
                  const SizedBox(height: 5),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _miniStat(
                        'AVG',
                        _rideStartedAt == null || _rideSeconds == 0
                            ? '--'
                            : (_tripMeters / _rideSeconds * 3.6)
                                  .toStringAsFixed(0),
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
        ),
        const SizedBox(height: 8),
        Expanded(
          flex: 3,
          child: _surface(
            padding: const EdgeInsets.all(8),
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _eyebrow('TRIP DISTANCE'),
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
                  Row(
                    children: [
                      const Icon(
                        Icons.timer_outlined,
                        size: 13,
                        color: _accent,
                      ),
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

  Widget _navigationMetricPill(String label, String value, String suffix) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 230),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xE80B1720),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _accent.withValues(alpha: .55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: _accent,
              fontSize: 8,
              fontWeight: FontWeight.w900,
              letterSpacing: 1,
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  suffix,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 8,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _onMapCameraMove(CameraPosition position) {
    // Capture only zoom changes made during a two-finger map gesture. Camera
    // animations initiated by GPS follow must not overwrite this preference.
    if (_manualMapGestureInProgress && position.zoom.isFinite) {
      _manualMapZoom = position.zoom.clamp(14.0, 21.0).toDouble();
    }
  }

  Future<void> _onMapCameraIdle() async {
    if (!_captureNextMapIdleZoom || _mapPointerIds.length >= 2) return;
    _captureNextMapIdleZoom = false;
    final map = _map;
    if (map == null) return;
    try {
      final zoom = await map.getZoomLevel();
      if (zoom.isFinite) {
        _manualMapZoom = zoom.clamp(14.0, 21.0).toDouble();
      }
    } catch (_) {
      // The map may be detaching during a page transition.
    }
  }

  Future<void> _changeMapZoom(double delta) async {
    final map = _map;
    if (map == null) return;
    try {
      final currentZoom = await map.getZoomLevel();
      final nextZoom = (currentZoom + delta).clamp(14.0, 21.0).toDouble();
      _manualMapZoom = nextZoom;
      final position = _position;
      if (_followRide && position != null) {
        _lastCameraUpdateAt = null;
        _updateFollowCamera(position, force: true);
      } else {
        await map.animateCamera(CameraUpdate.zoomTo(nextZoom));
      }
    } catch (_) {
      _showMessage('Map zoom is temporarily unavailable.');
    }
  }

  Widget _mapZoomButton(IconData icon, VoidCallback onTap) {
    return Material(
      color: const Color(0xE6101922),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: SizedBox(
          width: 38,
          height: 36,
          child: Icon(icon, color: Colors.white, size: 21),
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
          if (_googleMapsAndroidKey.isNotEmpty)
            Listener(
              onPointerDown: (event) {
                _mapPointerIds.add(event.pointer);
                if (_mapPointerIds.length >= 2) {
                  _manualMapGestureInProgress = true;
                  _captureNextMapIdleZoom = true;
                }
              },
              onPointerMove: (event) {
                if (_mapPointerIds.length >= 2) {
                  _manualMapGestureInProgress = true;
                }
              },
              onPointerUp: (event) {
                _mapPointerIds.remove(event.pointer);
                if (_mapPointerIds.length < 2) {
                  _manualMapGestureInProgress = false;
                }
              },
              onPointerCancel: (event) {
                _mapPointerIds.remove(event.pointer);
                if (_mapPointerIds.length < 2) {
                  _manualMapGestureInProgress = false;
                }
              },
              child: GoogleMap(
                initialCameraPosition: CameraPosition(
                  target: _position == null
                      ? _demoCenter
                      : LatLng(_position!.latitude, _position!.longitude),
                  zoom: _position == null ? 15.5 : 17.8,
                  tilt: _is3d ? 55 : 0,
                  bearing: _effectiveHeading ?? 0,
                ),
                onMapCreated: _onMapCreated,
                onTap: _handleMapTap,
                onLongPress: _handleMapLongPress,
                mapType: _mapLayer == 'SATELLITE'
                    ? MapType.satellite
                    : _mapLayer == 'TERRAIN'
                    ? MapType.terrain
                    : _mapLayer == 'HYBRID'
                    ? MapType.hybrid
                    : MapType.normal,
                style:
                    (_mapStyleMode == 'NIGHT' ||
                        (_mapStyleMode == 'AUTO' && _isNightTime))
                    ? _googleMapNavigationStyle
                    : null,
                buildingsEnabled: true,
                compassEnabled: false,
                // Use the filtered in-app marker rather than Google's raw
                // native blue dot, which can wander while the phone is still.
                myLocationEnabled: false,
                myLocationButtonEnabled: false,
                mapToolbarEnabled: false,
                zoomControlsEnabled: false,
                trafficEnabled: _trafficEnabled,
                rotateGesturesEnabled: true,
                tiltGesturesEnabled: true,
                zoomGesturesEnabled: true,
                scrollGesturesEnabled: true,
                gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                  Factory<OneSequenceGestureRecognizer>(
                    () => ScaleGestureRecognizer(),
                  ),
                },
                onCameraMove: _onMapCameraMove,
                onCameraIdle: _onMapCameraIdle,
                markers: _navigationMarkers,
                polylines: _mapPolylines,
              ),
            )
          else
            const _DemoMap(),
          if (_routePreviewMode)
            Positioned(
              left: 10,
              right: 94,
              top: 10,
              child: _routePreviewBanner(),
            ),
          if (_navigating && _routeSteps.isNotEmpty)
            Positioned(
              left: 10,
              right: 94,
              // top: 58,
              child: _navigationBanner(),
            ),
          if (_navigating || _routePreviewMode)
            Positioned(left: 12, bottom: 72, child: _buildTravelModeToggle()),
          if (_navigating)
            Positioned(
              left: 12,
              bottom: 12,
              child: _navigationMetricPill(
                'SPEED',
                '${_speedKmh.toStringAsFixed(0)}',
                'KM/H',
              ),
            ),
          if (_navigating && _speedLimitKmh != null)
            Positioned(left: 12, bottom: 122, child: _speedLimitBadge()),
          if (_navigating)
            Positioned(
              right: 12,
              bottom: 12,
              child: _navigationMetricPill(
                'REMAINING',
                _routeDistanceLabel(),
                '${_routeDurationLabel()} · ETA ${_routeArrivalLabel()}',
              ),
            ),
          Positioned(
            right: 10,
            top: 10,
            child: Column(
              children: [
                _mapButton(_is3d ? '3D' : '2D', _togglePerspective),
                const SizedBox(height: 6),
                _mapButton('TOOLS', _openMapTools),
                const SizedBox(height: 6),
                if (_navigating || _routePreviewMode)
                  _mapButton('ROUTES', _openRouteOptions),
                if (_navigating || _routePreviewMode) const SizedBox(height: 6),
                _mapButton('NORTH', _resetMapNorth),
                const SizedBox(height: 6),
                _mapButton(_followRide ? 'FOLLOW' : 'FREE', () {
                  setState(() {
                    _followRide = !_followRide;
                    if (_followRide) _manualMapZoom = null;
                  });
                  if (_followRide && _position != null) {
                    _lastCameraUpdateAt = null;
                    _updateFollowCamera(_position!, force: true);
                  }
                }),
                const SizedBox(height: 6),
                _mapZoomButton(Icons.add_rounded, () => _changeMapZoom(1)),
                const SizedBox(height: 4),
                _mapZoomButton(Icons.remove_rounded, () => _changeMapZoom(-1)),
              ],
            ),
          ),
          if (_googleMapsAndroidKey.isEmpty)
            Positioned(
              left: 10,
              bottom: 42,
              child: _mapTag(
                icon: Icons.layers_rounded,
                title: 'MAP PREVIEW',
                subtitle: 'ADD GOOGLE MAPS ANDROID KEY',
              ),
            ),
          if (!_navigating && !_routePreviewMode)
            Positioned(
              right: 10,
              bottom: 10,
              child: Material(
                color: const Color(0xE6101922),
                borderRadius: BorderRadius.circular(11),
                child: InkWell(
                  onTap: _routeLoading ? null : _openDestinationSearch,
                  borderRadius: BorderRadius.circular(11),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 13,
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.route_rounded,
                          color: _accent,
                          size: 16,
                        ),
                        const SizedBox(width: 7),
                        Text(
                          _routeLoading ? 'CALCULATING…' : 'PLAN ROUTE',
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
          if (_hudMode && _navigating)
            Positioned.fill(child: _buildHudOverlay()),
        ],
      ),
    );
  }

  Widget _routePreviewBanner() {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: const Color(0xF20B1720),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _accent.withValues(alpha: .6)),
      ),
      child: Row(
        children: [
          const Icon(Icons.route_rounded, color: _accent, size: 23),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _destinationName ?? 'Route preview',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
                  ),
                ),
                Text(
                  '${_routeDistanceLabel()} · ${_routeDurationLabel()} · ${_routeOptions.length} route option(s)',
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          FilledButton(
            onPressed: _startNavigationFromPreview,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              backgroundColor: const Color(0xFF1267D6),
            ),
            child: const Text(
              'START',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 10),
            ),
          ),
          IconButton(
            onPressed: _stopNavigation,
            icon: const Icon(Icons.close_rounded, color: _muted, size: 18),
            tooltip: 'Cancel route preview',
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _speedLimitBadge() {
    final over = _speedLimitKmh != null && _speedKmh > _speedLimitKmh! + 5;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: over ? const Color(0xEE6D2024) : const Color(0xEE101C26),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: over ? Colors.redAccent : Colors.white54,
          width: 1.2,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${_speedLimitKmh!.round()}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w900,
            ),
          ),
          const Text(
            'LIMIT',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 7,
              fontWeight: FontWeight.w900,
              letterSpacing: .8,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHudOverlay() {
    final step = _routeSteps.isNotEmpty && _stepIndex < _routeSteps.length
        ? _routeSteps[_stepIndex]
        : null;
    return IgnorePointer(
      child: Container(
        color: const Color(0xAA05090D),
        child: Center(
          child: Transform(
            transform: Matrix4.diagonal3Values(-1, 1, 1),
            alignment: Alignment.center,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '${_speedKmh.round()} km/h',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 48,
                    fontWeight: FontWeight.w900,
                    shadows: [Shadow(color: _accent, blurRadius: 14)],
                  ),
                ),
                const SizedBox(height: 12),
                if (step != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(_maneuverIcon(step), color: _accent, size: 34),
                      const SizedBox(width: 10),
                      Text(
                        '${_maneuverLabel(step)} · ${_formatTurnDistance(_position == null ? null : _distanceToCurrentStepMeters(_position!))}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 12),
                Text(
                  'REMAINING ${_routeDistanceLabel()}  ·  ETA ${_routeArrivalLabel()}',
                  style: const TextStyle(
                    color: _accent,
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 20),
                const Text(
                  'HUD MIRROR · KEEP PHONE MOUNTED SECURELY',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 8,
                    letterSpacing: 1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTelemetryPanel(bool compact) {
    final heading = _effectiveHeading;
    final headingText = heading == null || !heading.isFinite
        ? '--°'
        : '${heading.round()}°';
    if (compact) {
      return Column(
        children: [
          Expanded(
            flex: 4,
            child: _surface(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _eyebrow('COMPASS'),
                  ),
                  Transform.rotate(
                    angle: ((heading ?? 0) * math.pi / 180),
                    child: const Icon(
                      Icons.navigation_rounded,
                      color: _accent,
                      size: 20,
                    ),
                  ),
                  Text(
                    headingText,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    _cardinal(heading),
                    style: const TextStyle(
                      fontSize: 9,
                      letterSpacing: 1.2,
                      color: _muted,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 5),
          Expanded(
            flex: 5,
            child: _surface(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _eyebrow('BIKE TELEMETRY'),
                    _telemetryLine('RPM', '—'),
                    _telemetryLine('GEAR', '—'),
                    _telemetryLine('FUEL', '${_fuelLevelPercent.round()}%'),
                    _telemetryLine('RANGE', '${_estimatedRangeKm.round()} km'),
                    const Divider(height: 1, color: Color(0xFF263440)),
                    const Row(
                      children: [
                        Icon(
                          Icons.bluetooth_disabled_rounded,
                          size: 12,
                          color: _muted,
                        ),
                        SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            'NOT CONNECTED',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 8,
                              color: _muted,
                              fontWeight: FontWeight.w700,
                              letterSpacing: .4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        Expanded(
          flex: 4,
          child: _surface(
            padding: const EdgeInsets.all(8),
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _eyebrow('COMPASS'),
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
        ),
        const SizedBox(height: 8),
        Expanded(
          flex: 5,
          child: _surface(
            padding: const EdgeInsets.all(8),
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _eyebrow('BIKE TELEMETRY'),
                  _telemetryLine('RPM', '—'),
                  _telemetryLine('GEAR', '—'),
                  _telemetryLine('FUEL', '${_fuelLevelPercent.round()}%'),
                  _telemetryLine('RANGE', '${_estimatedRangeKm.round()} km'),
                  Container(height: 1, color: const Color(0xFF263440)),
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
        ),
      ],
    );
  }

  Widget _buildBottomBar(bool compact) {
    final track = _tracks[_trackIndex];
    return Container(
      height: compact ? 52 : 62,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: _panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF253440)),
      ),
      child: Row(
        children: [
          Container(
            width: compact ? 32 : 36,
            height: compact ? 32 : 36,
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
          const SizedBox(width: 7),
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
              SizedBox(
                width: 170,
                child: Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 7,
                    fontWeight: FontWeight.w700,
                    letterSpacing: .7,
                  ),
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

class _ElevationProfilePainter extends CustomPainter {
  const _ElevationProfilePainter(this.values);
  final List<double> values;
  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2 || size.isEmpty) return;
    final minValue = values.reduce((a, b) => a < b ? a : b);
    final maxValue = values.reduce((a, b) => a > b ? a : b);
    final spread = math.max(1.0, maxValue - minValue);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = i * size.width / (values.length - 1);
      final y =
          size.height -
          ((values[i] - minValue) / spread) * (size.height - 12) -
          6;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..color = _accent.withValues(alpha: .14)
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = _accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    for (final y in [0.0, size.height / 2, size.height]) {
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        Paint()
          ..color = Colors.white.withValues(alpha: .08)
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ElevationProfilePainter oldDelegate) =>
      oldDelegate.values != values;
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
  final LatLng location;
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
        text: 'MAP PREVIEW  ·  ADD A GOOGLE MAPS KEY',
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
