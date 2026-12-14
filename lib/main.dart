import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'dart:ui' as ui;
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator_android/geolocator_android.dart' as geo_android;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart' as mb;
import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:media_notification_service/media_notification_service.dart';
import 'package:share_plus/share_plus.dart';

// Loaded from --dart-define=ACCESS_TOKEN or MAPBOX_ACCESS_TOKEN in .env.
String _mapboxAccessToken = '';

class LatLng {
  const LatLng(this.latitude, this.longitude);
  final double latitude;
  final double longitude;
}

class _RidePolyline {
  const _RidePolyline({required this.points, required this.color, required this.width});
  final List<LatLng> points;
  final Color color;
  final double width;
}

// Mapbox Search Box requires the same UUIDv4 session token for suggest/retrieve.
String _newMapboxSessionToken() {
  final random = math.Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
const _accent = Color(0xFF70D7FF);
const _bg = Color(0xFF070B10);
const _panel = Color(0xFF111A23);
const _panel2 = Color(0xFF17232E);
const _muted = Color(0xFF8799A8);

const MethodChannel _localAudioChannel = MethodChannel('ride_tft/local_audio');

class LocalAudioSong {
  const LocalAudioSong({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    required this.uri,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final int duration;
  final String uri;

  factory LocalAudioSong.fromMap(Map<String, dynamic> map) {
    return LocalAudioSong(
      id: map['id'].toString(),
      title: (map['title'] as String?)?.trim().isNotEmpty == true
          ? (map['title'] as String).trim()
          : 'Unknown title',
      artist: (map['artist'] as String?)?.trim().isNotEmpty == true
          ? (map['artist'] as String).trim()
          : 'Unknown artist',
      album: (map['album'] as String?)?.trim().isNotEmpty == true
          ? (map['album'] as String).trim()
          : 'Unknown album',
      duration: (map['duration'] as num?)?.toInt() ?? 0,
      uri: map['uri'] as String,
    );
  }
}

class LocalMusicPlaylist {
  const LocalMusicPlaylist({
    required this.id,
    required this.name,
    required this.songIds,
  });

  final String id;
  final String name;
  final List<String> songIds;

  factory LocalMusicPlaylist.fromMap(Map<String, dynamic> map) {
    final rawSongIds = map['songIds'];
    return LocalMusicPlaylist(
      id: map['id']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      songIds: rawSongIds is List
          ? rawSongIds.map((id) => id.toString()).toList()
          : const [],
    );
  }

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'songIds': songIds};
}

class _CreatePlaylistDialog extends StatefulWidget {
  const _CreatePlaylistDialog({required this.songs});

  final List<LocalAudioSong> songs;

  @override
  State<_CreatePlaylistDialog> createState() => _CreatePlaylistDialogState();
}

class _CreatePlaylistDialogState extends State<_CreatePlaylistDialog> {
  final TextEditingController _nameController = TextEditingController();
  final Set<String> _selectedSongIds = {};
  String? _validationMessage;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _createPlaylist() {
    final name = _nameController.text.trim();
    if (name.isEmpty || _selectedSongIds.isEmpty) {
      setState(() {
        _validationMessage = name.isEmpty
            ? 'Enter a playlist name.'
            : 'Select at least one song.';
      });
      return;
    }

    Navigator.of(context).pop(
      LocalMusicPlaylist(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        name: name,
        songIds: widget.songs
            .where((song) => _selectedSongIds.contains(song.id))
            .map((song) => song.id)
            .toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final dialogHeight = math.min(520.0, screenSize.height - 48).toDouble();
    final dialogWidth = math.min(520.0, screenSize.width - 40).toDouble();

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Material(
          color: _panel,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Color(0xFF2D4656)),
          ),
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 14, 14, 8),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'NEW PLAYLIST',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.2,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close_rounded, color: _muted),
                        ),
                      ],
                    ),
                    TextField(
                      controller: _nameController,
                      maxLength: 40,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Playlist name',
                        hintText: 'Weekend ride',
                        counterText: '',
                      ),
                      onChanged: (_) {
                        if (_validationMessage != null) {
                          setState(() => _validationMessage = null);
                        }
                      },
                    ),
                    if (_validationMessage != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          _validationMessage!,
                          style: const TextStyle(
                            color: Color(0xFFFF8A80),
                            fontSize: 11,
                          ),
                        ),
                      ),
                    const Padding(
                      padding: EdgeInsets.only(top: 12, bottom: 4),
                      child: Text(
                        'CHOOSE SONGS',
                        style: TextStyle(
                          color: _accent,
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
              SliverList(
                delegate: SliverChildBuilderDelegate((context, index) {
                  final song = widget.songs[index];
                  return CheckboxListTile(
                    value: _selectedSongIds.contains(song.id),
                    activeColor: _accent,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 18),
                    title: Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${song.artist} · ${song.album}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onChanged: (selected) {
                      setState(() {
                        if (selected == true) {
                          _selectedSongIds.add(song.id);
                        } else {
                          _selectedSongIds.remove(song.id);
                        }
                        _validationMessage = null;
                      });
                    },
                  );
                }, childCount: widget.songs.length),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('CANCEL'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _createPlaylist,
                        child: const Text('CREATE'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// High-contrast dark TFT map: local streets, arterial roads and highways each
// use distinct luminance levels so the road network remains readable at night.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // .env is optional so the app can still launch in preview mode before keys
  // are configured. Once .env is populated, plain `flutter run` uses them.
  await dotenv.load(fileName: '.env', isOptional: true);
  await JustAudioBackground.init(
    androidNotificationChannelId: 'com.ride.tft.audio',
    androidNotificationChannelName: 'RIDE TFT Music',
    androidNotificationOngoing: true,
  );
  final dartDefineToken = const String.fromEnvironment('ACCESS_TOKEN').trim();
  final envToken = dotenv.env['MAPBOX_ACCESS_TOKEN']?.trim() ?? '';
  _mapboxAccessToken = dartDefineToken.isNotEmpty ? dartDefineToken : envToken;
  if (_mapboxAccessToken.isNotEmpty) {
    mb.MapboxOptions.setAccessToken(_mapboxAccessToken);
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
  mb.MapboxMap? _map;
  mb.CircleAnnotationManager? _mapCircleManager;
  mb.PointAnnotationManager? _mapPointManager;
  mb.PolylineAnnotationManager? _mapPolylineManager;
  mb.PointAnnotation? _riderAnnotation;
  final Map<String, Map<String, dynamic>> _mapAnnotationData = {}; 
  final Set<int> _mapPointerIds = <int>{};
  bool _manualMapGestureInProgress = false;
  bool _captureNextMapIdleZoom = false;
  double? _manualMapZoom;
  final Set<_RidePolyline> _mapPolylines = {}; 
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _dashboardScrollController = ScrollController();
  final PageController _navigationPageController = PageController();
  int _navigationPage = 0;
  bool _mapMode = false;
  bool _musicMode = false;
  int _musicTab = 0;
  int _localLibraryTab = 0;
  String? _selectedPlaylistId;
  final AudioPlayer _audioPlayer = AudioPlayer();
  final MediaNotificationService _externalMediaService =
      MediaNotificationService();
  final List<StreamSubscription<dynamic>> _mediaSubscriptions = [];
  List<LocalAudioSong> _songs = [];
  List<LocalAudioSong> _activeLocalQueue = [];
  List<LocalMusicPlaylist> _musicPlaylists = [];
  bool _musicPlaylistsLoading = true;
  bool _musicLoading = false;
  bool _musicPermissionDenied = false;
  bool _externalMediaPermission = false;
  dynamic _externalMedia;
  dynamic _externalPosition;
  bool _externalMediaLoading = false;
  List<Map<String, dynamic>> _suggestions = [];
  List<Map<String, dynamic>> _history = [];
  List<RouteStep> _routeSteps = [];
  List<LatLng> _routeCoordinates = [];
  List<double> _routeCumulativeMeters = [];
  List<double?> _routeMaxSpeedsKmh = [];
  List<double> _stepProgressMeters = [];
  double _routeProgressMeters = 0;
  double? _routeRemainingMeters;
  LatLng? _matchedRoutePosition;
  Uint8List? _riderMarkerImage;
  final FlutterTts _turnTts = FlutterTts();
  bool _turnSpeechReady = false;
  int _announcedStepIndex = -1;
  int _announcedCueLevel = 0;
  DateTime? _lastRouteProgressUpdateAt;
  int _stepIndex = 0;
  // Logical vehicle selection. Mapbox has no dedicated motorcycle profile;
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
  List<Map<String, dynamic>> _routeOptions = [];
  List<Map<String, dynamic>> _poiResults = [];
  LatLng? _droppedPin;
  String? _droppedPinAddress;
  LatLng? _destinationPoint;
  double? _speedLimitKmh;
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
  bool _is3d = false;
  static const _demoCenter = LatLng(12.9716, 77.5946);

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
    unawaited(_loadMusicPlaylists());
    _loadRideSettings();
    _loadWeather();
    _listenToExternalMedia();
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
    for (final subscription in _mediaSubscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_audioPlayer.dispose());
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
        _riderMarkerImage = data.buffer.asUint8List();
      });
    }
    image.dispose();
    picture.dispose();
  }

  void _onMapCreated(mb.MapboxMap mapboxMap) {
    _map = mapboxMap;
    mapboxMap.addInteraction(
      mb.TapInteraction.onMap((context) {
        final coordinates = context.point.coordinates;
        _handleMapTap(LatLng(coordinates.lat.toDouble(), coordinates.lng.toDouble()));
      }),
    );
    mapboxMap.addInteraction(
      mb.LongTapInteraction.onMap((context) {
        final coordinates = context.point.coordinates;
        _handleMapLongPress(LatLng(coordinates.lat.toDouble(), coordinates.lng.toDouble()));
      }),
    );
    final position = _position;
    final initial = position == null
        ? _demoCenter
        : LatLng(position.latitude, position.longitude);
    unawaited(mapboxMap.setCamera(
      mb.CameraOptions(
        center: mb.Point(coordinates: mb.Position(initial.longitude, initial.latitude)),
        zoom: position == null ? 15.0 : 17.0,
        pitch: _is3d ? 55 : 0,
        bearing: _effectiveHeading ?? 0,
      ),
    ));
    if (position != null) {
      _lastCameraUpdateAt = null;
      _updateFollowCamera(position, force: true);
    }
  }

  Future<void> _onMapStyleLoaded(dynamic _) async {
    final mapboxMap = _map;
    if (mapboxMap == null) return;
    try {
      _mapCircleManager = await mapboxMap.annotations.createCircleAnnotationManager();
      _mapPointManager = await mapboxMap.annotations.createPointAnnotationManager();
      _mapPolylineManager = await mapboxMap.annotations.createPolylineAnnotationManager();
      _riderAnnotation = null;
      _mapCircleManager!.tapEvents(onTap: (annotation) {
        final data = _mapAnnotationData[annotation.id];
        if (data == null) return;
        if (data['kind'] == 'poi') {
          _showPlaceDetails(Map<String, dynamic>.from(data['place'] as Map));
        } else if (data['kind'] == 'dropped-pin') {
          _showDroppedPinActions();
        }
      });
      await _syncMapAnnotations();
    } catch (error) {
      _showMessage('Mapbox map layers could not be initialized: $error');
    }
  }

  Future<void> _syncMapAnnotations() async {
    final circles = _mapCircleManager;
    final lines = _mapPolylineManager;
    if (circles == null || lines == null) return;
    try {
      await circles.deleteAll();
      await lines.deleteAll();
      _mapAnnotationData.clear();

      for (final line in _mapPolylines) {
        if (line.points.length < 2) continue;
        await lines.create(mb.PolylineAnnotationOptions(
          geometry: mb.LineString(coordinates: line.points
              .map((point) => mb.Position(point.longitude, point.latitude))
              .toList()),
          lineColor: line.color.value,
          lineWidth: line.width,
          lineJoin: mb.LineJoin.ROUND,
          lineOpacity: 1.0,
        ));
      }

      for (final place in _poiResults) {
        final latitude = (place['latitude'] as num?)?.toDouble();
        final longitude = (place['longitude'] as num?)?.toDouble();
        if (latitude == null || longitude == null) continue;
        final annotation = await circles.create(mb.CircleAnnotationOptions(
          geometry: mb.Point(coordinates: mb.Position(longitude, latitude)),
          circleRadius: 7,
          circleColor: const Color(0xFF22C7A5).value,
          circleStrokeColor: Colors.white.value,
          circleStrokeWidth: 2,
        ));
        _mapAnnotationData[annotation.id] = {'kind': 'poi', 'place': place};
      }

      final pin = _droppedPin;
      if (pin != null) {
        final annotation = await circles.create(mb.CircleAnnotationOptions(
          geometry: mb.Point(coordinates: mb.Position(pin.longitude, pin.latitude)),
          circleRadius: 9,
          circleColor: const Color(0xFFFFB547).value,
          circleStrokeColor: Colors.white.value,
          circleStrokeWidth: 2.5,
        ));
        _mapAnnotationData[annotation.id] = {'kind': 'dropped-pin'};
      }
      await _syncRiderAnnotation();
    } catch (_) {
      // A style switch can briefly invalidate native annotation managers.
    }
  }

  Future<void> _syncRiderAnnotation() async {
    final manager = _mapPointManager;
    final position = _position;
    final image = _riderMarkerImage;
    if (manager == null || position == null || !_gpsAvailable || image == null) return;
    final point = _matchedRoutePosition ?? LatLng(position.latitude, position.longitude);
    final geometry = mb.Point(coordinates: mb.Position(point.longitude, point.latitude));
    try {
      final existing = _riderAnnotation;
      if (existing == null) {
        _riderAnnotation = await manager.create(mb.PointAnnotationOptions(
          geometry: geometry,
          image: image,
          iconSize: 0.48,
          iconRotate: _effectiveHeading ?? 0,
          iconAnchor: mb.IconAnchor.CENTER,
        ));
      } else {
        existing.geometry = geometry;
        existing.iconRotate = _effectiveHeading ?? 0;
        await manager.update(existing);
      }
    } catch (_) {}
  }

  String get _activeMapStyleUri {
    final night = _mapStyleMode == 'NIGHT' ||
        (_mapStyleMode == 'AUTO' && _isNightTime);
    if (_mapLayer == 'SATELLITE') return mb.MapboxStyles.SATELLITE;
    if (_mapLayer == 'TERRAIN') return mb.MapboxStyles.OUTDOORS;
    if (_mapLayer == 'HYBRID') return mb.MapboxStyles.SATELLITE_STREETS;
    if (_trafficEnabled) {
      return night
          ? 'mapbox://styles/mapbox/traffic-night-v2'
          : 'mapbox://styles/mapbox/traffic-day-v2';
    }
    return night ? mb.MapboxStyles.DARK : mb.MapboxStyles.MAPBOX_STREETS;
  }

  Future<void> _applyMapStyle() async {
    final map = _map;
    if (map == null) return;
    try {
      await map.loadStyleURI(_activeMapStyleUri);
    } catch (error) {
      _showMessage('Could not change the Mapbox map style: $error');
    }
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
        _gpsAvailable = true;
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
    if (previous == null) return candidate.accuracy <= 45;

    final elapsed = candidate.timestamp.difference(previous.timestamp);
    if (elapsed.inMilliseconds <= 0) return false;
    if (elapsed > const Duration(seconds: 15)) {
      _gpsMovementConfirmed = false;
      _pendingMovementFix = null;
      _movementConfirmations = 0;
      _stationaryFixSamples = 0;
      _speedKmh = 0;
      return true;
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
    final previousPosition = _position;
    final resetsStalePosition =
        previousPosition != null &&
        position.timestamp.difference(previousPosition.timestamp) >
            const Duration(seconds: 15);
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
    final rawSpeed = !resetsStalePosition && position.speed.isFinite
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

    final camera = mb.CameraOptions(
      center: mb.Point(coordinates: mb.Position(target.longitude, target.latitude)),
      zoom: (_manualMapZoom ?? (_navigating ? navigationZoom : 17.0)).clamp(14.0, 21.0).toDouble(),
      pitch: _is3d ? (_navigating ? 62 : 55) : 0,
      bearing: heading,
    );
    unawaited(map.easeTo(camera, mb.MapAnimationOptions(duration: 260)).catchError((Object _) {}));
    unawaited(_syncRiderAnnotation());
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
      await _map!.easeTo(
        mb.CameraOptions(
          center: mb.Point(coordinates: mb.Position(_demoCenter.longitude, _demoCenter.latitude)),
          zoom: 15.0,
          pitch: _is3d ? 55 : 0,
        ),
        mb.MapAnimationOptions(duration: 300),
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

  Future<void> _loadElevationProfile() async {
    if (_elevationSamples.isNotEmpty) {
      _showElevationSheet();
      return;
    }
    if (_routeCoordinates.length < 2) {
      _showMessage('Plan a route before opening the elevation profile.');
      return;
    }
    if (_mapboxAccessToken.isEmpty) {
      _showMessage('Add MAPBOX_ACCESS_TOKEN to .env or pass --dart-define=ACCESS_TOKEN.');
      return;
    }
    if (_elevationLoading) return;
    setState(() => _elevationLoading = true);
    try {
      const count = 24;
      final samplePoints = List<LatLng>.generate(count, (index) {
        final routeIndex = (index * (_routeCoordinates.length - 1) / (count - 1)).round();
        return _routeCoordinates[routeIndex];
      });
      final samples = await Future.wait<double?>(samplePoints.map((point) async {
        final uri = Uri.https(
          'api.mapbox.com',
          '/v4/mapbox.mapbox-terrain-v2/tilequery/${point.longitude},${point.latitude}.json',
          {
            'layers': 'contour',
            'limit': '50',
            'access_token': _mapboxAccessToken,
          },
        );
        try {
          final response = await http.get(uri).timeout(const Duration(seconds: 12));
          if (response.statusCode != 200) return null;
          final payload = jsonDecode(response.body) as Map<String, dynamic>;
          final features = payload['features'] as List? ?? [];
          final elevations = <double>[];
          for (final raw in features) {
            if (raw is! Map) continue;
            final properties = raw['properties'] is Map
                ? Map<String, dynamic>.from(raw['properties'] as Map)
                : <String, dynamic>{};
            if (properties['ele'] is num) {
              elevations.add((properties['ele'] as num).toDouble());
            }
          }
          // Contour polygons are stacked; Mapbox recommends using the highest
          // returned contour elevation for a point.
          return elevations.isEmpty ? null : elevations.reduce((a, b) => a > b ? a : b);
        } catch (_) {
          return null;
        }
      }));
      final validSamples = samples.whereType<double>().toList();
      if (validSamples.length < 2) {
        throw Exception('Mapbox terrain elevation data is unavailable for this route.');
      }
      if (mounted) setState(() => _elevationSamples = validSamples);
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
              '${_routeDistanceLabel()} route distance · Elevation estimated from Mapbox terrain contours (10 m intervals)',
              style: const TextStyle(color: _muted, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  String _mapboxApiError(http.Response response) {
    try {
      final data = jsonDecode(response.body);
      if (data is Map) {
        return (data['message'] ?? data['error'] ?? response.body).toString();
      }
    } catch (_) {}
    return response.body.isEmpty ? 'HTTP ${response.statusCode}' : response.body;
  }

  Future<void> _searchNearbyPlaces(String type, String label) async {
    final position = _position;
    if (_mapboxAccessToken.isEmpty) {
      _showMessage('Add MAPBOX_ACCESS_TOKEN to .env or pass --dart-define=ACCESS_TOKEN.');
      return;
    }
    if (position == null) {
      _showMessage('Waiting for GPS before searching nearby places.');
      return;
    }
    const categoryMap = <String, String>{
      'gas_station': 'gas_station',
      'electric_vehicle_charging_station': 'electric_vehicle_charging_station',
      'restaurant': 'restaurant',
      'hospital': 'hospital',
      'atm': 'atm',
      'parking': 'parking',
      'motorcycle_repair_shop': 'motorcycle_repair',
    };
    final category = categoryMap[type] ?? type;
    _showMessage('Finding nearby $label…');
    try {
      final uri = Uri.https(
        'api.mapbox.com',
        '/search/searchbox/v1/category/${Uri.encodeComponent(category)}',
        {
          'proximity': '${position.longitude},${position.latitude}',
          'limit': '15',
          'country': 'IN',
          'language': 'en',
          'access_token': _mapboxAccessToken,
        },
      );
      var response = await http.get(uri).timeout(const Duration(seconds: 15));
      var features = <dynamic>[];
      if (response.statusCode == 200) {
        features = (jsonDecode(response.body)['features'] as List? ?? []);
      }
      // Category availability varies by region and category ID. Fall back to
      // Mapbox's Search Box POI search rather than leaving the nearby tool broken.
      if (response.statusCode != 200 || features.isEmpty) {
        final fallbackUri = Uri.https(
          'api.mapbox.com',
          '/search/searchbox/v1/forward',
          {
            'q': '$label near ${position.latitude},${position.longitude}',
            'proximity': '${position.longitude},${position.latitude}',
            'types': 'poi',
            'limit': '10',
            'country': 'IN',
            'language': 'en',
            'access_token': _mapboxAccessToken,
          },
        );
        response = await http.get(fallbackUri).timeout(const Duration(seconds: 15));
        if (response.statusCode != 200) {
          throw Exception(_mapboxApiError(response));
        }
        features = (jsonDecode(response.body)['features'] as List? ?? []);
      }
      final results = <Map<String, dynamic>>[];
      for (final raw in features) {
        if (raw is! Map) continue;
        final feature = Map<String, dynamic>.from(raw);
        final properties = feature['properties'] is Map
            ? Map<String, dynamic>.from(feature['properties'] as Map)
            : <String, dynamic>{};
        final geometry = feature['geometry'] is Map
            ? Map<String, dynamic>.from(feature['geometry'] as Map)
            : <String, dynamic>{};
        final coordinates = geometry['coordinates'] as List?;
        if (coordinates == null || coordinates.length < 2) continue;
        final longitude = (coordinates[0] as num).toDouble();
        final latitude = (coordinates[1] as num).toDouble();
        final name = (properties['name'] ?? label).toString();
        final address = (properties['full_address'] ?? properties['place_formatted'] ?? '').toString();
        final place = <String, dynamic>{
          'id': (properties['mapbox_id'] ?? feature['id'] ?? '').toString(),
          'name': name,
          'formattedAddress': address,
          'latitude': latitude,
          'longitude': longitude,
          'category': label,
        };
        place['distanceMeters'] = geo.Geolocator.distanceBetween(
          position.latitude, position.longitude, latitude, longitude,
        );
        results.add(place);
      }
      results.sort((a, b) => (a['distanceMeters'] as num).compareTo(b['distanceMeters'] as num));
      if (!mounted) return;
      setState(() => _poiResults = results);
      unawaited(_syncMapAnnotations());
      if (results.isEmpty) {
        _showMessage('No nearby $label found in Mapbox search results.');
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
                    final name = (place['name'] ?? 'Place').toString();
                    final distance =
                        (place['distanceMeters'] as num?)?.toDouble() ?? 0;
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
                        '${distance < 1000 ? '${distance.round()} m' : '${(distance / 1000).toStringAsFixed(1)} km'}\n${place['formattedAddress'] ?? ''}',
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
                            name,
                            id.isEmpty ? null : id,
                            destinationPoint: LatLng(
                              (place['latitude'] as num).toDouble(),
                              (place['longitude'] as num).toDouble(),
                            ),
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
    final name = (place['name'] ?? 'Selected place').toString();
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
                '${place['category'] ?? 'Place'} · ${((place['latitude'] as num?)?.toStringAsFixed(5) ?? '')}, ${((place['longitude'] as num?)?.toStringAsFixed(5) ?? '')}',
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
                      destinationPoint: LatLng((place['latitude'] as num).toDouble(), (place['longitude'] as num).toDouble()),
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
    unawaited(_syncMapAnnotations());
    _showDroppedPinActions();
  }

  void _handleMapLongPress(LatLng point) {
    setState(() {
      _droppedPin = point;
      _droppedPinAddress = null;
    });
    unawaited(_resolveDroppedPinAddress(point));
    unawaited(_syncMapAnnotations());
    _showDroppedPinActions();
  }

  Future<void> _resolveDroppedPinAddress(LatLng point) async {
    if (_mapboxAccessToken.isEmpty) return;
    try {
      final uri = Uri.https('api.mapbox.com', '/search/searchbox/v1/reverse', {
        'longitude': point.longitude.toString(),
        'latitude': point.latitude.toString(),
        'language': 'en',
        'country': 'IN',
        'limit': '1',
        'access_token': _mapboxAccessToken,
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return;
      final features = (jsonDecode(response.body)['features'] as List? ?? []);
      if (features.isEmpty) return;
      final properties = (features.first as Map)['properties'] as Map?;
      final address = (properties?['full_address'] ?? properties?['place_formatted'] ?? properties?['name'])?.toString();
      if (address != null && mounted && _droppedPin == point) {
        setState(() => _droppedPinAddress = address);
      }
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
                          unawaited(_applyMapStyle());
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
    unawaited(_applyMapStyle());
  }

  void _cycleMapStyleMode() {
    const modes = ['AUTO', 'DAY', 'NIGHT'];
    setState(
      () => _mapStyleMode =
          modes[(modes.indexOf(_mapStyleMode) + 1) % modes.length],
    );
    unawaited(_applyMapStyle());
  }

  Future<void> _resetMapNorth() async {
    final position = _position;
    final target = position == null
        ? _demoCenter
        : LatLng(position.latitude, position.longitude);
    final zoom =
        (_manualMapZoom ??
                (_navigating ? 18.5 : (position == null ? 15.0 : 17.0)))
            .clamp(14.0, 21.0)
            .toDouble();
    setState(() {
      _followRide = false;
      _is3d = false;
    });
    final map = _map;
    if (map != null) {
      try {
        await map.easeTo(
        mb.CameraOptions(
          center: mb.Point(coordinates: mb.Position(target.longitude, target.latitude)),
          zoom: zoom,
          pitch: 0,
          bearing: 0,
        ),
        mb.MapAnimationOptions(duration: 300),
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
                        final url = 'geo:${point.latitude},${point.longitude}?q=${point.latitude},${point.longitude}';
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
    if (_mapboxAccessToken.isEmpty) {
      _showMessage('Add MAPBOX_ACCESS_TOKEN to .env or pass --dart-define=ACCESS_TOKEN.');
      return;
    }

    _searchController.clear();
    _suggestions = [];
    _searchDebounce?.cancel();
    final searchSessionToken = _newMapboxSessionToken();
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
              final position = _position;
              final queryParameters = <String, String>{
                'q': query,
                'access_token': _mapboxAccessToken,
                'session_token': searchSessionToken,
                'country': 'IN',
                'language': 'en',
                'limit': '8',
                'types': 'address,street,place,locality,poi',
              };
              if (position != null) {
                queryParameters['proximity'] = '${position.longitude},${position.latitude}';
              }
              final uri = Uri.https('api.mapbox.com', '/search/searchbox/v1/suggest', queryParameters);
              final response = await http.get(uri).timeout(const Duration(seconds: 10));
              if (response.statusCode != 200) {
                throw Exception('Mapbox Search returned ${response.statusCode}: ${_mapboxApiError(response)}');
              }
              final payload = jsonDecode(response.body) as Map<String, dynamic>;
              final suggestions = <Map<String, dynamic>>[];
              for (final raw in (payload['suggestions'] as List? ?? [])) {
                if (raw is! Map) continue;
                final suggestion = Map<String, dynamic>.from(raw);
                final name = (suggestion['name'] ?? 'Place').toString();
                final fullText = (suggestion['full_address'] ?? suggestion['place_formatted'] ?? name).toString();
                final mapboxId = (suggestion['mapbox_id'] ?? '').toString();
                if (mapboxId.isEmpty) continue;
                suggestions.add({
                  'placeId': mapboxId,
                  'name': name,
                  'address': fullText == name ? '' : fullText,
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
            if (placeId.isEmpty) return;
            dialogSetState(() => _searching = true);
            try {
              final retrieveUri = Uri.https(
                'api.mapbox.com',
                '/search/searchbox/v1/retrieve/${Uri.encodeComponent(placeId)}',
                {
                  'session_token': searchSessionToken,
                  'access_token': _mapboxAccessToken,
                },
              );
              final response = await http.get(retrieveUri).timeout(const Duration(seconds: 12));
              if (response.statusCode != 200) {
                throw Exception('Could not retrieve this Mapbox result: ${_mapboxApiError(response)}');
              }
              final payload = jsonDecode(response.body) as Map<String, dynamic>;
              final features = payload['features'] as List? ?? [];
              if (features.isEmpty || features.first is! Map) {
                throw Exception('Mapbox returned no coordinates for this destination.');
              }
              final feature = Map<String, dynamic>.from(features.first as Map);
              final properties = feature['properties'] is Map
                  ? Map<String, dynamic>.from(feature['properties'] as Map)
                  : <String, dynamic>{};
              final geometry = feature['geometry'] is Map
                  ? Map<String, dynamic>.from(feature['geometry'] as Map)
                  : <String, dynamic>{};
              final coordinates = geometry['coordinates'] as List?;
              if (coordinates == null || coordinates.length < 2) {
                throw Exception('Mapbox returned an invalid destination coordinate.');
              }
              final name = (properties['name'] ?? item['name'] ?? 'Selected destination').toString();
              final address = (properties['full_address'] ?? properties['place_formatted'] ?? item['address'] ?? '').toString();
              final selectedId = (properties['mapbox_id'] ?? placeId).toString();
              if (!dialogContext.mounted) return;
              Navigator.pop(dialogContext);
              _lastRerouteAt = null;
              _offRouteSamples = 0;
              _routeProgressSegmentIndex = 0;
              await _calculateRoute(
                address.isEmpty ? name : '$name · $address',
                selectedId,
                destinationPoint: LatLng(
                  (coordinates[1] as num).toDouble(),
                  (coordinates[0] as num).toDouble(),
                ),
                previewOnly: true,
              );
            } catch (error) {
              if (dialogContext.mounted) {
                dialogSetState(() => _searching = false);
                _showMessage('Could not select destination: $error');
              }
            }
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
                            'Powered by Mapbox',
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
    if (_mapboxAccessToken.isEmpty) {
      _showMessage('Add MAPBOX_ACCESS_TOKEN to .env or pass --dart-define=ACCESS_TOKEN.');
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
      final destination = destinationPoint ?? _destinationPoint;
      if (destination == null) {
        throw Exception('Choose a destination from Mapbox search results first.');
      }
      final profile = _trafficEnabled ? 'driving-traffic' : 'driving';
      final coordinates = '${origin.longitude},${origin.latitude};${destination.longitude},${destination.latitude}';
      final query = <String, String>{
        'alternatives': 'true',
        'geometries': 'geojson',
        'overview': 'full',
        'steps': 'true',
        'annotations': _trafficEnabled ? 'maxspeed,congestion,distance,duration' : 'maxspeed,distance,duration',
        'language': 'en',
        'access_token': _mapboxAccessToken,
      };
      final excluded = <String>[];
      if (_avoidHighways) excluded.add('motorway');
      if (_avoidTolls) excluded.add('toll');
      if (excluded.isNotEmpty) query['exclude'] = excluded.join(',');
      final directionsUri = Uri.https(
        'api.mapbox.com',
        '/directions/v5/mapbox/$profile/$coordinates',
        query,
      );
      var response = await http.get(directionsUri).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200 && profile == 'driving-traffic') {
        // Traffic-aware routing is not available in every region. Fall back to
        // Mapbox's standard road-driving profile without using another provider.
        final fallbackQuery = Map<String, String>.from(query);
        // Congestion is exclusive to driving-traffic. Keep maxspeed on the
        // standard driving profile so the speed-limit HUD can still work.
        fallbackQuery['annotations'] = 'maxspeed,distance,duration';
        final fallbackUri = Uri.https(
          'api.mapbox.com',
          '/directions/v5/mapbox/driving/$coordinates',
          fallbackQuery,
        );
        response = await http.get(fallbackUri).timeout(const Duration(seconds: 20));
      }
      if (response.statusCode != 200) {
        throw Exception('Mapbox Directions returned ${response.statusCode}: ${_mapboxApiError(response)}');
      }
      final payload = jsonDecode(response.body) as Map<String, dynamic>;
      final routes = payload['routes'] as List?;
      if (routes == null || routes.isEmpty) {
        throw Exception('Mapbox did not return a route for this destination.');
      }
      final routeMaps = routes.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      if (routeMaps.isEmpty) throw Exception('Mapbox returned no route details.');
      _routeOptions = routeMaps.asMap().entries.map((entry) {
        final item = entry.value;
        final geometry = item['geometry'] is Map ? Map<String, dynamic>.from(item['geometry'] as Map) : <String, dynamic>{};
        return <String, dynamic>{
          'index': entry.key,
          'distanceMeters': (item['distance'] as num?)?.toDouble() ?? 0,
          'durationSeconds': (item['duration'] as num?)?.toDouble() ?? 0,
          'coordinates': geometry['coordinates'] ?? const [],
        };
      }).toList();
      var selectedIndex = 0;
      if (_forceAlternativeSelection && _preferredAlternativeIndex >= 0 && _preferredAlternativeIndex < routeMaps.length) {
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
      final geometry = route['geometry'] is Map ? Map<String, dynamic>.from(route['geometry'] as Map) : <String, dynamic>{};
      final rawCoordinates = geometry['coordinates'] as List? ?? [];
      final points = <LatLng>[];
      for (final raw in rawCoordinates) {
        if (raw is List && raw.length >= 2) {
          points.add(LatLng((raw[1] as num).toDouble(), (raw[0] as num).toDouble()));
        }
      }
      if (points.length < 2) throw Exception('Mapbox route geometry was missing from the response.');

      final steps = <RouteStep>[];
      for (final legRaw in (route['legs'] as List? ?? [])) {
        if (legRaw is! Map) continue;
        final leg = Map<String, dynamic>.from(legRaw);
        for (final stepRaw in (leg['steps'] as List? ?? [])) {
          if (stepRaw is! Map) continue;
          final step = Map<String, dynamic>.from(stepRaw);
          final maneuver = step['maneuver'] is Map
              ? Map<String, dynamic>.from(step['maneuver'] as Map)
              : <String, dynamic>{};
          final maneuverType = (maneuver['type'] ?? '').toString();
          if (maneuverType.toLowerCase() == 'depart' || maneuverType.toLowerCase() == 'arrive') continue;
          final location = maneuver['location'] as List?;
          if (location == null || location.length < 2) continue;
          final instruction = (maneuver['instruction'] ?? step['name'] ?? 'Continue').toString().trim();
          steps.add(RouteStep(
            instruction: instruction,
            roadName: (step['name'] ?? '').toString(),
            distanceMeters: (step['distance'] as num?)?.toDouble() ?? 0,
            location: LatLng((location[1] as num).toDouble(), (location[0] as num).toDouble()),
            type: maneuverType,
            modifier: (maneuver['modifier'] ?? '').toString(),
          ));
        }
      }

      final routeMaxSpeedsKmh = <double?>[];
      final routeLegs = route['legs'] as List? ?? [];
      final firstRouteLeg = routeLegs.isNotEmpty && routeLegs.first is Map
          ? routeLegs.first as Map
          : null;
      final routeAnnotation = firstRouteLeg?['annotation'] as Map?;
      final maxSpeedAnnotations = routeAnnotation?['maxspeed'] as List? ?? [];
      for (final rawSpeed in maxSpeedAnnotations) {
        if (rawSpeed is! Map) {
          routeMaxSpeedsKmh.add(null);
          continue;
        }
        final speedValue = rawSpeed['speed'];
        if (speedValue is! num) {
          routeMaxSpeedsKmh.add(null);
          continue;
        }
        final unit = (rawSpeed['unit'] ?? 'km/h').toString().toLowerCase();
        final speedKmh = unit == 'mph' ? speedValue.toDouble() * 1.609344 : speedValue.toDouble();
        routeMaxSpeedsKmh.add(speedKmh.isFinite && speedKmh > 0 ? speedKmh : null);
      }

      final durationSeconds = (route['duration'] as num?)?.toDouble() ?? 0;
      final distanceMeters = (route['distance'] as num?)?.toDouble();
      final cumulativeMeters = <double>[0.0];
      for (var i = 0; i < points.length - 1; i++) {
        final segmentMeters = geo.Geolocator.distanceBetween(
          points[i].latitude, points[i].longitude,
          points[i + 1].latitude, points[i + 1].longitude,
        );
        cumulativeMeters.add(cumulativeMeters.last + segmentMeters);
      }
      final stepProgressMeters = <double>[];
      var previousStepProgress = 0.0;
      for (final step in steps) {
        final progress = _routeDistanceAtPoint(step.location, points, cumulativeMeters);
        previousStepProgress = math.max(previousStepProgress, progress);
        stepProgressMeters.add(previousStepProgress);
      }
      if (durationSeconds <= 0) throw Exception('Mapbox returned a route without a valid travel time.');

      if (!mounted) return false;
      setState(() {
        _routeCoordinates = points;
        _routeCumulativeMeters = cumulativeMeters;
        _routeMaxSpeedsKmh = routeMaxSpeedsKmh;
        _speedLimitKmh = routeMaxSpeedsKmh.isNotEmpty ? routeMaxSpeedsKmh.first : null;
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
          final raw = _routeOptions[i]['coordinates'] as List? ?? [];
          final alternate = <LatLng>[];
          for (final coordinate in raw) {
            if (coordinate is List && coordinate.length >= 2) {
              alternate.add(LatLng((coordinate[1] as num).toDouble(), (coordinate[0] as num).toDouble()));
            }
          }
          if (alternate.length > 1) {
            _mapPolylines.add(_RidePolyline(
              points: alternate,
              color: const Color(0x887C9AAF),
              width: 5,
            ));
          }
        }
        _mapPolylines
          ..add(_RidePolyline(points: points, color: const Color(0xFF082B63), width: 16))
          ..add(_RidePolyline(points: points, color: const Color(0xFF0066FF), width: 9));

        // Mapbox returns congestion per route segment when the region/profile
        // supports traffic. Draw contiguous congestion segments over the route.
        if (_trafficEnabled) {
          final legs = route['legs'] as List? ?? [];
          final firstLeg = legs.isNotEmpty && legs.first is Map ? legs.first as Map : null;
          final annotation = firstLeg?['annotation'] as Map?;
          final congestion = annotation?['congestion'] as List? ?? [];
          var start = 0;
          while (start < congestion.length && start < points.length - 1) {
            final level = congestion[start].toString().toLowerCase();
            var end = start + 1;
            while (end < congestion.length && end < points.length - 1 && congestion[end].toString().toLowerCase() == level) {
              end++;
            }
            final color = level == 'severe'
                ? const Color(0xFFFF4545)
                : level == 'heavy'
                    ? const Color(0xFFFF8A3D)
                    : level == 'moderate'
                        ? const Color(0xFFFFC247)
                        : level == 'low'
                            ? const Color(0xFF4BD59A)
                            : const Color(0xFF7C9AAF);
            if (end > start) {
              _mapPolylines.add(_RidePolyline(
                points: points.sublist(start, math.min(end + 1, points.length)),
                color: color,
                width: 5,
              ));
            }
            start = end;
          }
        }
        _navigating = !previewOnly;
        _routePreviewMode = previewOnly;
        _followRide = true;
        _navigationPage = 0;
        _mapMode = true;
        _musicMode = false;
      });

      // Do not fit the entire route into the viewport here: that zooms the
      // map far out and fights the live rider-follow camera. Keep the camera
      // centred on the latest GPS fix at navigation zoom instead.
      if (_navigationPageController.hasClients) {
        _navigationPageController.jumpToPage(0);
      }
      final cameraPosition = _position ?? origin;
      _lastCameraUpdateAt = null;
      unawaited(_syncMapAnnotations());
      if (previewOnly && _map != null) {
        try {
          final middle = points[points.length ~/ 2];
          await _map!.easeTo(
            mb.CameraOptions(
              center: mb.Point(coordinates: mb.Position(middle.longitude, middle.latitude)),
              zoom: 11.5,
              pitch: 0,
            ),
            mb.MapAnimationOptions(duration: 450),
          );
        } catch (_) {
          _updateFollowCamera(cameraPosition, force: true);
        }
      } else {
        _updateFollowCamera(cameraPosition, force: true);
      }
      if (requestedTravelMode == 'TWO_WHEELER') {
        _showMessage('Mapbox road route ready. This is not a motorcycle-specific routing profile; follow road signs and ride safely.');
      } else {
        _showMessage('Mapbox driving route ready. Follow road signs and drive safely.');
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
    if (_routeProgressSegmentIndex < _routeMaxSpeedsKmh.length) {
      _speedLimitKmh = _routeMaxSpeedsKmh[_routeProgressSegmentIndex];
    } else {
      _speedLimitKmh = null;
    }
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

    // Step locations are Mapbox Directions step START locations (where the action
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
    // If The routing engine's enum is unspecified, infer only an explicit left/right action.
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
      constraints: const BoxConstraints(minHeight: 62, maxHeight: 70),
      padding: const EdgeInsets.fromLTRB(7, 6, 3, 6),
      decoration: BoxDecoration(
        color: const Color(0xF20B1720),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _accent.withValues(alpha: .7), width: 1.1),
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
            width: 42,
            height: 48,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF2189E8), Color(0xFF1252A0)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(_maneuverIcon(step), color: Colors.white, size: 27),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'NEXT TURN',
                  maxLines: 1,
                  style: TextStyle(
                    color: _accent,
                    fontWeight: FontWeight.w900,
                    fontSize: 7,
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
                    fontSize: 14,
                    height: 1.05,
                  ),
                ),
                Text(
                  detail.isEmpty ? 'FOLLOW THE HIGHLIGHTED ROUTE' : detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF9EB0BF),
                    fontSize: 7,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 5),
          Container(width: 1, height: 38, color: const Color(0xFF344957)),
          const SizedBox(width: 6),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _formatTurnDistance(distance),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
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
                  letterSpacing: .7,
                ),
              ),
            ],
          ),
          IconButton(
            tooltip: 'End navigation',
            onPressed: _stopNavigation,
            icon: const Icon(Icons.close_rounded, color: _muted, size: 17),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 26, height: 30),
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
      _routeMaxSpeedsKmh = [];
      _speedLimitKmh = null;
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
      unawaited(_syncMapAnnotations());
      _destinationName = null;
      _destinationPlaceId = null;
      _destinationPoint = null;
      _routeOptions = [];
      _droppedPin = null;
      _droppedPinAddress = null;
    });
    unawaited(_syncMapAnnotations());
    unawaited(_turnTts.stop());
  }

  double _rideNumber(Map<String, dynamic> ride, String key) {
    final value = ride[key];
    return value is num ? value.toDouble() : 0;
  }

  String _rideDurationLabel(int seconds) {
    final duration = Duration(seconds: seconds);
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    if (hours > 0) return '${hours}h ${minutes}m';
    return '${duration.inMinutes} min';
  }

  Widget _historyStat(String label, String value, {IconData? icon}) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .035),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: const Color(0xFF263947)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 12, color: _accent),
                  const SizedBox(width: 5),
                ],
                Text(
                  label,
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 8,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w900,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rideHistoryCard(BuildContext context, Map<String, dynamic> ride) {
    final date = DateTime.tryParse(ride['date']?.toString() ?? '')?.toLocal();
    final distanceKm = _rideNumber(ride, 'distanceMeters') / 1000;
    final durationSeconds = _rideNumber(ride, 'durationSeconds').round();
    final averageSpeed = _rideNumber(ride, 'averageSpeed');
    final maxSpeed = _rideNumber(ride, 'maxSpeed');
    final destination = ride['destination']?.toString().trim();

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: const Color(0xFF101A23),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF263947)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: _accent.withValues(alpha: .1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.route_rounded, color: _accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      destination == null || destination.isEmpty
                          ? 'Free ride'
                          : destination,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      date == null
                          ? 'Date unavailable'
                          : '${MaterialLocalizations.of(context).formatMediumDate(date)} · ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(date))}',
                      style: const TextStyle(color: _muted, fontSize: 10),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: () => _shareRideStats(ride),
                icon: const Icon(Icons.ios_share_rounded, size: 16),
                label: const Text('SHARE'),
                style: TextButton.styleFrom(
                  foregroundColor: _accent,
                  textStyle: const TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _historyStat(
                'DISTANCE',
                '${distanceKm.toStringAsFixed(1)} km',
                icon: Icons.route_rounded,
              ),
              const SizedBox(width: 8),
              _historyStat(
                'TIME',
                _rideDurationLabel(durationSeconds),
                icon: Icons.timer_outlined,
              ),
              const SizedBox(width: 8),
              _historyStat(
                'AVG / MAX',
                '${averageSpeed.round()} / ${maxSpeed.round()} km/h',
                icon: Icons.speed_rounded,
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _showRideHistory() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final size = MediaQuery.sizeOf(dialogContext);
        final totalDistanceKm =
            _history.fold<double>(
              0,
              (sum, ride) => sum + _rideNumber(ride, 'distanceMeters'),
            ) /
            1000;
        final totalDurationSeconds = _history.fold<int>(
          0,
          (sum, ride) => sum + _rideNumber(ride, 'durationSeconds').round(),
        );
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 18,
          ),
          child: Container(
            width: math.min(760.0, size.width - 48).toDouble(),
            height: math.min(620.0, size.height - 36).toDouble(),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: _panel,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: const Color(0xFF2D4656)),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black54,
                  blurRadius: 28,
                  offset: Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: _accent.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: const Icon(Icons.history_rounded, color: _accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'RECENT RIDES',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.3,
                            ),
                          ),
                          Text(
                            '${_history.length} saved ${_history.length == 1 ? 'ride' : 'rides'}',
                            style: const TextStyle(color: _muted, fontSize: 10),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close ride history',
                      onPressed: () => Navigator.pop(dialogContext),
                      icon: const Icon(Icons.close_rounded, color: _muted),
                    ),
                  ],
                ),
                if (_history.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      _historyStat(
                        'TOTAL DISTANCE',
                        '${totalDistanceKm.toStringAsFixed(1)} km',
                      ),
                      const SizedBox(width: 8),
                      _historyStat(
                        'TOTAL TIME',
                        _rideDurationLabel(totalDurationSeconds),
                      ),
                      const SizedBox(width: 8),
                      _historyStat('RIDES', '${_history.length}'),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Expanded(
                  child: _history.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.route_rounded,
                                size: 38,
                                color: _muted,
                              ),
                              const SizedBox(height: 10),
                              const Text(
                                'No completed rides yet',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Text(
                                'End a ride to see its stats here.',
                                style: TextStyle(color: _muted, fontSize: 11),
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.only(top: 2),
                          itemCount: _history.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, index) =>
                              _rideHistoryCard(context, _history[index]),
                        ),
                ),
                if (_history.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () async {
                        setState(() => _history.clear());
                        await _saveHistory();
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext);
                        }
                      },
                      icon: const Icon(Icons.delete_outline_rounded, size: 16),
                      label: const Text('CLEAR HISTORY'),
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFFFF8A80),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<Uint8List> _createRideStatsImage(Map<String, dynamic> ride) async {
    const width = 1200.0;
    const height = 675.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final bounds = Rect.fromLTWH(0, 0, width, height);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF17303D), Color(0xFF0A1118), Color(0xFF070B10)],
        ).createShader(bounds),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(44, 42, width - 88, height - 84),
        const Radius.circular(34),
      ),
      Paint()..color = const Color(0xE9111A23),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(44, 42, width - 88, height - 84),
        const Radius.circular(34),
      ),
      Paint()
        ..color = _accent.withValues(alpha: .45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(80, 95, 8, 58),
        const Radius.circular(4),
      ),
      Paint()..color = _accent,
    );

    void drawText(
      String text, {
      required double x,
      required double y,
      required double maxWidth,
      required double fontSize,
      required Color color,
      FontWeight fontWeight = FontWeight.w700,
      double letterSpacing = 0,
      int maxLines = 1,
    }) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontSize: fontSize,
            fontWeight: fontWeight,
            letterSpacing: letterSpacing,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: maxLines,
        ellipsis: '…',
      )..layout(maxWidth: maxWidth);
      painter.paint(canvas, Offset(x, y));
    }

    final destination = ride['destination']?.toString().trim();
    final date = DateTime.tryParse(ride['date']?.toString() ?? '')?.toLocal();
    final distanceKm = _rideNumber(ride, 'distanceMeters') / 1000;
    final durationSeconds = _rideNumber(ride, 'durationSeconds').round();
    final averageSpeed = _rideNumber(ride, 'averageSpeed');
    final maxSpeed = _rideNumber(ride, 'maxSpeed');
    final dateLabel = date == null
        ? 'RIDE RECAP'
        : '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';

    drawText(
      'RIDE TFT',
      x: 104,
      y: 82,
      maxWidth: 350,
      fontSize: 22,
      color: _accent,
      fontWeight: FontWeight.w900,
      letterSpacing: 3,
    );
    drawText(
      dateLabel,
      x: 820,
      y: 88,
      maxWidth: 270,
      fontSize: 18,
      color: _muted,
      fontWeight: FontWeight.w700,
    );
    drawText(
      destination == null || destination.isEmpty ? 'Free ride' : destination,
      x: 104,
      y: 174,
      maxWidth: 980,
      fontSize: 40,
      color: Colors.white,
      fontWeight: FontWeight.w900,
    );
    drawText(
      '${distanceKm.toStringAsFixed(1)}',
      x: 104,
      y: 250,
      maxWidth: 430,
      fontSize: 104,
      color: Colors.white,
      fontWeight: FontWeight.w900,
      letterSpacing: -3,
    );
    drawText(
      'KM',
      x: 108,
      y: 370,
      maxWidth: 160,
      fontSize: 22,
      color: _accent,
      fontWeight: FontWeight.w900,
      letterSpacing: 3,
    );

    void drawMetric(String label, String value, double y) {
      drawText(
        label,
        x: 640,
        y: y,
        maxWidth: 450,
        fontSize: 15,
        color: _muted,
        fontWeight: FontWeight.w800,
        letterSpacing: 2,
      );
      drawText(
        value,
        x: 640,
        y: y + 26,
        maxWidth: 450,
        fontSize: 32,
        color: Colors.white,
        fontWeight: FontWeight.w900,
      );
    }

    drawMetric('RIDE TIME', _rideDurationLabel(durationSeconds), 250);
    drawMetric('AVERAGE SPEED', '${averageSpeed.round()} km/h', 350);
    drawMetric('MAX SPEED', '${maxSpeed.round()} km/h', 450);

    canvas.drawLine(
      const Offset(104, 542),
      const Offset(1096, 542),
      Paint()
        ..color = const Color(0xFF304652)
        ..strokeWidth = 2,
    );
    drawText(
      'RIDE SMART. STAY SAFE.',
      x: 104,
      y: 565,
      maxWidth: 600,
      fontSize: 14,
      color: _muted,
      fontWeight: FontWeight.w800,
      letterSpacing: 2,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width.round(), height.round());
    picture.dispose();
    final ByteData? byteData;
    try {
      byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      image.dispose();
    }
    if (byteData == null) {
      throw StateError('Could not encode ride stats image.');
    }
    return byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
  }

  Future<void> _shareRideStats(Map<String, dynamic> ride) async {
    try {
      final image = await _createRideStatsImage(ride);
      final destination = ride['destination']?.toString().trim();
      final result = await SharePlus.instance.share(
        ShareParams(
          title: 'Ride stats',
          text:
              'Ride stats${destination == null || destination.isEmpty ? '' : ' · $destination'}',
          files: [XFile.fromData(image, mimeType: 'image/png')],
          fileNameOverrides: [
            'ride-stats-${DateTime.now().millisecondsSinceEpoch}.png',
          ],
        ),
      );
      if (result.status == ShareResultStatus.unavailable) {
        _showMessage('No apps are available to share the ride image.');
      }
    } catch (error) {
      _showMessage('Could not share ride stats: $error');
    }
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

  Future<void> _loadLocalSongs() async {
    if (_musicLoading) return;
    setState(() => _musicLoading = true);
    try {
      final granted =
          await _localAudioChannel.invokeMethod<bool>(
            'requestAudioPermission',
          ) ??
          false;
      if (!granted) {
        if (mounted) {
          setState(() {
            _musicPermissionDenied = true;
            _songs = [];
          });
        }
        return;
      }

      final result = await _localAudioChannel.invokeMethod<List<dynamic>>(
        'queryAudio',
      );
      final songs = (result ?? const <dynamic>[])
          .map(
            (item) =>
                LocalAudioSong.fromMap(Map<String, dynamic>.from(item as Map)),
          )
          .where((song) => song.uri.isNotEmpty)
          .toList();
      if (mounted) {
        setState(() {
          _musicPermissionDenied = false;
          _songs = songs;
        });
      }
    } catch (error) {
      _showMessage('Could not load local music: $error');
    } finally {
      if (mounted) setState(() => _musicLoading = false);
    }
  }

  Future<void> _loadMusicPlaylists() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('local_music_playlists_v1');
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is! List) {
          throw const FormatException('Saved playlists are not a list.');
        }
        final playlists = decoded
            .whereType<Map>()
            .map(
              (item) =>
                  LocalMusicPlaylist.fromMap(Map<String, dynamic>.from(item)),
            )
            .where(
              (playlist) => playlist.id.isNotEmpty && playlist.name.isNotEmpty,
            )
            .toList();
        if (mounted) setState(() => _musicPlaylists = playlists);
      }
    } catch (error) {
      _showMessage('Could not load playlists: $error');
    } finally {
      if (mounted) setState(() => _musicPlaylistsLoading = false);
    }
  }

  Future<void> _saveMusicPlaylists() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'local_music_playlists_v1',
        jsonEncode(
          _musicPlaylists.map((playlist) => playlist.toJson()).toList(),
        ),
      );
    } catch (error) {
      _showMessage('Could not save playlists: $error');
    }
  }

  List<LocalAudioSong> _songsInPlaylist(LocalMusicPlaylist playlist) {
    final songsById = {for (final song in _songs) song.id: song};
    return playlist.songIds
        .map((id) => songsById[id])
        .whereType<LocalAudioSong>()
        .toList();
  }

  Future<void> _playLocalSong(int index) => _playLocalQueue(_songs, index);

  Future<void> _playPlaylistSong(LocalMusicPlaylist playlist, int index) async {
    await _playLocalQueue(_songsInPlaylist(playlist), index);
  }

  Future<void> _playLocalQueue(List<LocalAudioSong> songs, int index) async {
    final queue = songs.where((song) => song.uri.isNotEmpty).toList();
    if (index < 0 || index >= queue.length) return;
    if (queue.isEmpty) return;
    try {
      _activeLocalQueue = queue;
      await _audioPlayer.setAudioSources(
        queue
            .map(
              (song) => AudioSource.uri(
                Uri.parse(song.uri),
                tag: MediaItem(
                  id: song.id,
                  title: song.title,
                  artist: song.artist,
                  album: song.album,
                  duration: Duration(milliseconds: song.duration),
                ),
              ),
            )
            .toList(),
        initialIndex: index,
      );
      await _audioPlayer.play();
    } catch (error) {
      _showMessage('Could not play this song: $error');
    }
  }

  Future<void> _toggleLocalPlayback() async {
    try {
      if (_audioPlayer.playing) {
        await _audioPlayer.pause();
      } else if (_audioPlayer.audioSource == null &&
          (_activeLocalQueue.isNotEmpty || _songs.isNotEmpty)) {
        await _playLocalQueue(
          _activeLocalQueue.isNotEmpty ? _activeLocalQueue : _songs,
          0,
        );
      } else {
        await _audioPlayer.play();
      }
    } catch (error) {
      _showMessage('Playback error: $error');
    }
  }

  Future<void> _cycleRepeatMode() async {
    final nextMode = switch (_audioPlayer.loopMode) {
      LoopMode.off => LoopMode.all,
      LoopMode.all => LoopMode.one,
      LoopMode.one => LoopMode.off,
    };
    try {
      await _audioPlayer.setLoopMode(nextMode);
    } catch (error) {
      _showMessage('Could not change repeat mode: $error');
    }
  }

  Future<void> _toggleShuffle() async {
    try {
      await _audioPlayer.setShuffleModeEnabled(
        !_audioPlayer.shuffleModeEnabled,
      );
    } catch (error) {
      _showMessage('Could not change shuffle mode: $error');
    }
  }

  Future<void> _createMusicPlaylist() async {
    if (_musicPlaylistsLoading) {
      _showMessage('Your playlists are still loading.');
      return;
    }
    if (_songs.isEmpty) {
      _showMessage('Load songs from your phone before creating a playlist.');
      return;
    }

    final playlist = await showDialog<LocalMusicPlaylist>(
      context: context,
      builder: (_) => _CreatePlaylistDialog(songs: _songs),
    );
    if (playlist == null || !mounted) return;
    setState(() {
      _musicPlaylists.insert(0, playlist);
      _localLibraryTab = 1;
      _selectedPlaylistId = playlist.id;
    });
    await _saveMusicPlaylists();
  }

  Future<void> _deleteMusicPlaylist(LocalMusicPlaylist playlist) async {
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _panel,
        title: const Text('DELETE PLAYLIST?'),
        content: Text('Remove "${playlist.name}" from your playlists?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('CANCEL'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('DELETE'),
          ),
        ],
      ),
    );
    if (shouldDelete != true) return;
    setState(() {
      _musicPlaylists.removeWhere((item) => item.id == playlist.id);
      if (_selectedPlaylistId == playlist.id) _selectedPlaylistId = null;
    });
    await _saveMusicPlaylists();
  }

  Future<void> _listenToExternalMedia() async {
    _mediaSubscriptions.add(
      _externalMediaService.mediaStream.listen((data) {
        if (!mounted || data == null) return;
        setState(() => _externalMedia = data.mediaInfo);
      }, onError: (_) {}),
    );
    _mediaSubscriptions.add(
      _externalMediaService.positionStream.listen((data) {
        if (!mounted || data == null) return;
        setState(() => _externalPosition = data);
      }, onError: (_) {}),
    );
    await _refreshExternalMediaPermission();
  }

  Future<void> _refreshExternalMediaPermission() async {
    try {
      final granted = await _externalMediaService.hasPermission();
      if (mounted) setState(() => _externalMediaPermission = granted);
      if (granted) {
        final media = await _externalMediaService.getCurrentMedia();
        final position = await _externalMediaService.positionStream.first
            .timeout(const Duration(seconds: 2), onTimeout: () => null);
        if (mounted) {
          setState(() {
            _externalMedia = media;
            _externalPosition = position;
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _requestExternalMediaPermission() async {
    setState(() => _externalMediaLoading = true);
    try {
      await _externalMediaService.openSettings();
      await _refreshExternalMediaPermission();
    } catch (error) {
      _showMessage('Could not open media access settings: $error');
    } finally {
      if (mounted) setState(() => _externalMediaLoading = false);
    }
  }

  void _switchMusicScreen() {
    setState(() {
      _musicMode = true;
      _mapMode = false;
    });
    if (_songs.isEmpty && !_musicPermissionDenied) unawaited(_loadLocalSongs());
    unawaited(_refreshExternalMediaPermission());
  }

  String _musicTime(Duration? duration) {
    if (duration == null || duration.isNegative) return '0:00';
    final minutes = duration.inMinutes;
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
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
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          child: _musicMode
              ? KeyedSubtree(
                  key: const ValueKey('music-screen'),
                  child: _buildMusicScreen(),
                )
              : _mapMode
              ? KeyedSubtree(
                  key: const ValueKey('map-screen'),
                  child: _buildFullMapScreen(),
                )
              : KeyedSubtree(
                  key: const ValueKey('main-tft-screen'),
                  child: _buildMainTftScreen(),
                ),
        ),
      ),
    );
  }

  // All three screens share this state, so GPS, routes, trip data and the
  // audio player remain alive while the rider changes views.
  void _switchScreen({required bool showMap}) {
    if (_mapMode == showMap && !_musicMode) return;
    setState(() {
      _mapMode = showMap;
      _musicMode = false;
    });
    if (showMap && _position != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _lastCameraUpdateAt = null;
        _updateFollowCamera(_position!, force: true);
      });
    }
  }

  Widget _screenSwitchButton({required bool showMap, bool compact = false}) {
    final label = showMap ? 'MAP' : 'RIDE';
    final icon = showMap ? Icons.map_rounded : Icons.speed_rounded;
    return Material(
      color: const Color(0xE9101D27),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: () => _switchScreen(showMap: showMap),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: compact ? 54 : 66,
          padding: EdgeInsets.symmetric(vertical: compact ? 10 : 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _accent.withValues(alpha: .55)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: _accent, size: compact ? 20 : 23),
              const SizedBox(height: 4),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _musicScreenButton({bool compact = false}) {
    return Material(
      color: const Color(0xE9101D27),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: _switchMusicScreen,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: compact ? 54 : 66,
          padding: EdgeInsets.symmetric(vertical: compact ? 10 : 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _accent.withValues(alpha: .55)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.library_music_rounded,
                color: _accent,
                size: compact ? 20 : 23,
              ),
              const SizedBox(height: 4),
              const Text(
                'MUSIC',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMainTftScreen() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final compact = h < 390 || w < 700;
        final compactHeader = w < 620;
        final speedSize = math
            .min(h * (compact ? .52 : .61), w * .255)
            .clamp(76.0, 310.0)
            .toDouble();
        final speed = _gpsAvailable ? _speedKmh.toStringAsFixed(0) : '--';
        final heading = _effectiveHeading;
        final headingText = heading == null ? '--' : '${heading.round()}°';
        final average = _rideStartedAt == null || _rideSeconds == 0
            ? '--'
            : (_tripMeters / _rideSeconds * 3.6).toStringAsFixed(0);
        final maxSpeed = _gpsAvailable ? _maxSpeedKmh.toStringAsFixed(0) : '--';

        Widget metric(String label, String value, {String? unit}) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: const TextStyle(
                  color: _muted,
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.8,
                ),
              ),
              const SizedBox(height: 5),
              RichText(
                text: TextSpan(
                  children: [
                    TextSpan(
                      text: value,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (unit != null)
                      TextSpan(
                        text: ' $unit',
                        style: const TextStyle(
                          color: _muted,
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        }

        return Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment(0, -.12),
                    radius: 1.05,
                    colors: [Color(0xFF14232E), Color(0xFF080D12), _bg],
                    stops: [0, .58, 1],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 28,
              right: 108,
              top: 18,
              child: Row(
                children: [
                  const Icon(Icons.speed_rounded, color: _accent, size: 21),
                  const SizedBox(width: 8),
                  const Text(
                    'RIDE TFT',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2.8,
                    ),
                  ),
                  const SizedBox(width: 18),
                  IconButton(
                    tooltip: 'Ride history',
                    onPressed: _showRideHistory,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    padding: EdgeInsets.zero,
                    icon: const Icon(
                      Icons.history_rounded,
                      color: _muted,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.circle,
                    size: 7,
                    color: _gpsAvailable
                        ? const Color(0xFF58D6A4)
                        : const Color(0xFFFFC36E),
                  ),
                  const SizedBox(width: 6),
                  if (!compactHeader)
                    Text(
                      _gpsAvailable
                          ? 'GPS CONNECTED'
                          : (_locationPermissionDenied
                                ? 'LOCATION PERMISSION'
                                : 'WAITING FOR GPS'),
                      style: const TextStyle(
                        color: _muted,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1,
                      ),
                    ),
                  const Spacer(),
                  if (_weatherText != null && !compactHeader) ...[
                    const Icon(Icons.cloud_rounded, color: _muted, size: 15),
                    const SizedBox(width: 5),
                    Text(
                      _weatherText!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 18),
                  ],
                  Text(
                    _clock,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              left: 30,
              top: 76,
              bottom: 76,
              width: compact ? 112 : 150,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  metric('COMPASS', headingText, unit: _cardinal(heading)),
                  metric(
                    'TRIP',
                    (_tripMeters / 1000).toStringAsFixed(1),
                    unit: 'KM',
                  ),
                  metric('AVERAGE', average, unit: 'KM/H'),
                  metric('MAX SPEED', maxSpeed, unit: 'KM/H'),
                ],
              ),
            ),
            Positioned(
              left: compact ? 125 : 190,
              right: compact ? 115 : 150,
              top: 64,
              bottom: 70,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'LIVE SPEED',
                    style: TextStyle(
                      color: _accent.withValues(alpha: .85),
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 3.2,
                    ),
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      speed,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: speedSize,
                        height: .86,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -speedSize * .055,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  const Text(
                    'KM/H',
                    style: TextStyle(
                      color: _muted,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 4,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: math.min(w * .27, 250).toDouble(),
                    child: _speedArc(),
                  ),
                ],
              ),
            ),
            Positioned(
              right: 112,
              top: 78,
              bottom: 78,
              width: compact ? 112 : 155,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  metric('FUEL', '${_fuelLevelPercent.round()}', unit: '%'),
                  metric(
                    'EST. RANGE',
                    '${_estimatedRangeKm.round()}',
                    unit: 'KM',
                  ),
                  metric(
                    'RIDE TIME',
                    _rideStartedAt == null ? '--:--' : _duration,
                  ),
                  metric(
                    'SPEED LIMIT',
                    _speedLimitKmh?.round().toString() ?? '--',
                    unit: 'KM/H',
                  ),
                ],
              ),
            ),
            Positioned(
              left: 30,
              bottom: 18,
              child: FilledButton(
                onPressed: _toggleRide,
                style: FilledButton.styleFrom(
                  backgroundColor: _rideStartedAt == null
                      ? const Color(0xFF087F70)
                      : const Color(0xFF8B3439),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                ),
                child: Text(_rideStartedAt == null ? 'START RIDE' : 'END RIDE'),
              ),
            ),
            Positioned(
              right: 18,
              top: 0,
              bottom: 0,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _screenSwitchButton(showMap: true),
                    const SizedBox(height: 12),
                    _musicScreenButton(),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildMusicScreen() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 360;
        return Container(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0, -.25),
              radius: 1.1,
              colors: [Color(0xFF142632), Color(0xFF080D12), _bg],
              stops: [0, .58, 1],
            ),
          ),
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  18,
                  compact ? 4 : 12,
                  18,
                  compact ? 2 : 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.graphic_eq_rounded,
                      color: _accent,
                      size: compact ? 20 : 23,
                    ),
                    const SizedBox(width: 9),
                    const Text(
                      'RIDE AUDIO',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 2.2,
                      ),
                    ),
                    const Spacer(),
                    _screenSwitchButton(showMap: false, compact: true),
                    const SizedBox(width: 8),
                    _screenSwitchButton(showMap: true, compact: true),
                  ],
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: compact ? 2 : 4,
                ),
                child: Row(
                  children: [
                    _musicTabButton('LOCAL LIBRARY', 0),
                    const SizedBox(width: 8),
                    _musicTabButton('PHONE MEDIA', 1),
                  ],
                ),
              ),
              Expanded(
                child: _musicTab == 0
                    ? _buildLocalLibrary()
                    : _buildExternalMedia(),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _musicTabButton(String label, int index) {
    final selected = _musicTab == index;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _musicTab = index),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(
            color: selected
                ? _accent.withValues(alpha: .13)
                : Colors.white.withValues(alpha: .035),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? _accent.withValues(alpha: .6)
                  : const Color(0xFF293B49),
            ),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: selected ? _accent : _muted,
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLocalLibrary() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 220;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 2, 18, 4),
              child: Row(
                children: [
                  Expanded(child: _localLibraryTabButton('SONGS', 0)),
                  const SizedBox(width: 8),
                  Expanded(child: _localLibraryTabButton('MY PLAYLISTS', 1)),
                  IconButton(
                    tooltip: _localLibraryTab == 0
                        ? 'Refresh local songs'
                        : 'Create playlist',
                    onPressed: _localLibraryTab == 0
                        ? _loadLocalSongs
                        : _createMusicPlaylist,
                    icon: Icon(
                      _localLibraryTab == 0
                          ? Icons.refresh_rounded
                          : Icons.add_rounded,
                      color: _accent,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _musicLoading
                  ? const Center(
                      child: CircularProgressIndicator(color: _accent),
                    )
                  : _musicPermissionDenied
                  ? _musicEmptyState(
                      Icons.folder_off_rounded,
                      'MUSIC ACCESS IS OFF',
                      'Allow audio access to show songs stored on this phone.',
                      action: 'TRY AGAIN',
                      onAction: _loadLocalSongs,
                    )
                  : _localLibraryTab == 0 && _songs.isEmpty
                  ? _musicEmptyState(
                      Icons.library_music_outlined,
                      'NO LOCAL SONGS FOUND',
                      'Add audio files to your phone, then refresh the library.',
                      action: 'REFRESH LIBRARY',
                      onAction: _loadLocalSongs,
                    )
                  : _localLibraryTab == 0
                  ? _buildLocalSongList(compact: compact)
                  : _buildPlaylistLibrary(compact: compact),
            ),
            _buildLocalNowPlaying(compact: compact),
          ],
        );
      },
    );
  }

  Widget _localLibraryTabButton(String label, int index) {
    final selected = _localLibraryTab == index;
    return InkWell(
      onTap: () => setState(() {
        _localLibraryTab = index;
        _selectedPlaylistId = null;
      }),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? _accent.withValues(alpha: .1)
              : Colors.white.withValues(alpha: .025),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? _accent.withValues(alpha: .5) : _panel2,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: selected ? _accent : _muted,
              fontSize: 9,
              fontWeight: FontWeight.w900,
              letterSpacing: .8,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLocalSongList({required bool compact}) {
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(18, compact ? 2 : 8, 18, 4),
      itemCount: _songs.length,
      itemBuilder: (context, index) {
        final song = _songs[index];
        return StreamBuilder<SequenceState?>(
          stream: _audioPlayer.sequenceStateStream,
          builder: (context, snapshot) {
            final tag = snapshot.data?.currentSource?.tag;
            final active = tag is MediaItem && tag.id == song.id;
            return ListTile(
              dense: compact,
              visualDensity: compact
                  ? VisualDensity.compact
                  : VisualDensity.standard,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 8,
                vertical: 1,
              ),
              leading: Container(
                width: compact ? 34 : 42,
                height: compact ? 34 : 42,
                decoration: BoxDecoration(
                  color: const Color(0xFF183342),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  active ? Icons.equalizer_rounded : Icons.music_note_rounded,
                  color: active ? _accent : _muted,
                  size: compact ? 19 : 24,
                ),
              ),
              title: Text(
                song.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? _accent : Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              subtitle: Text(
                '${song.artist}  ·  ${song.album}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _muted, fontSize: 10),
              ),
              trailing: Text(
                _musicTime(Duration(milliseconds: song.duration)),
                style: const TextStyle(color: _muted, fontSize: 10),
              ),
              onTap: () => _playLocalSong(index),
            );
          },
        );
      },
    );
  }

  Widget _buildPlaylistLibrary({required bool compact}) {
    LocalMusicPlaylist? foundPlaylist;
    for (final playlist in _musicPlaylists) {
      if (playlist.id == _selectedPlaylistId) {
        foundPlaylist = playlist;
        break;
      }
    }
    final selectedPlaylist = foundPlaylist;
    if (selectedPlaylist != null) {
      final songs = _songsInPlaylist(selectedPlaylist);
      return Column(
        children: [
          ListTile(
            dense: compact,
            leading: IconButton(
              tooltip: 'Back to playlists',
              onPressed: () => setState(() => _selectedPlaylistId = null),
              icon: const Icon(Icons.arrow_back_rounded, color: _muted),
            ),
            title: Text(
              selectedPlaylist.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            subtitle: Text('${songs.length} songs'),
            trailing: IconButton(
              tooltip: 'Play playlist',
              onPressed: songs.isEmpty
                  ? null
                  : () => _playPlaylistSong(selectedPlaylist, 0),
              icon: const Icon(Icons.play_circle_fill_rounded, color: _accent),
            ),
          ),
          Expanded(
            child: songs.isEmpty
                ? const Center(
                    child: Text(
                      'These songs are no longer available on this phone.',
                      style: TextStyle(color: _muted),
                      textAlign: TextAlign.center,
                    ),
                  )
                : ListView.builder(
                    itemCount: songs.length,
                    itemBuilder: (context, index) {
                      final song = songs[index];
                      return StreamBuilder<SequenceState?>(
                        stream: _audioPlayer.sequenceStateStream,
                        builder: (context, snapshot) {
                          final tag = snapshot.data?.currentSource?.tag;
                          final active = tag is MediaItem && tag.id == song.id;
                          return ListTile(
                            dense: compact,
                            leading: Icon(
                              active
                                  ? Icons.equalizer_rounded
                                  : Icons.music_note_rounded,
                              color: active ? _accent : _muted,
                            ),
                            title: Text(song.title, maxLines: 1),
                            subtitle: Text(
                              song.artist,
                              maxLines: 1,
                              style: const TextStyle(color: _muted),
                            ),
                            trailing: Text(
                              _musicTime(Duration(milliseconds: song.duration)),
                              style: const TextStyle(color: _muted),
                            ),
                            onTap: () =>
                                _playPlaylistSong(selectedPlaylist, index),
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      );
    }

    if (_musicPlaylists.isEmpty) {
      return _musicEmptyState(
        Icons.queue_music_rounded,
        'NO PLAYLISTS YET',
        'Create a playlist from songs in your local library.',
        action: 'CREATE PLAYLIST',
        onAction: _createMusicPlaylist,
      );
    }

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(18, compact ? 2 : 8, 18, 4),
      itemCount: _musicPlaylists.length,
      itemBuilder: (context, index) {
        final playlist = _musicPlaylists[index];
        final songCount = _songsInPlaylist(playlist).length;
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: ListTile(
            tileColor: const Color(0xFF111A23),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            dense: compact,
            leading: const Icon(Icons.album_rounded, color: _accent),
            title: Text(
              playlist.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text('$songCount songs'),
            onTap: () => setState(() => _selectedPlaylistId = playlist.id),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Play playlist',
                  onPressed: songCount == 0
                      ? null
                      : () => _playPlaylistSong(playlist, 0),
                  icon: const Icon(
                    Icons.play_circle_fill_rounded,
                    color: _accent,
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Playlist options',
                  onSelected: (action) {
                    if (action == 'delete') {
                      _deleteMusicPlaylist(playlist);
                    }
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: 'delete',
                      child: Text('Delete playlist'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildLocalNowPlaying({required bool compact}) {
    return Container(
      margin: EdgeInsets.fromLTRB(12, 3, 12, compact ? 6 : 12),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 14,
        vertical: compact ? 4 : 10,
      ),
      decoration: BoxDecoration(
        color: const Color(0xE9111D27),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF2B4352)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: compact ? 30 : 40,
                height: compact ? 30 : 40,
                decoration: BoxDecoration(
                  color: const Color(0xFF183342),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.album_rounded,
                  color: _accent,
                  size: compact ? 19 : 23,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: StreamBuilder<SequenceState?>(
                  stream: _audioPlayer.sequenceStateStream,
                  builder: (context, snapshot) {
                    final tag = snapshot.data?.currentSource?.tag;
                    final title = tag is MediaItem
                        ? tag.title
                        : 'Choose a song';
                    final artist = tag is MediaItem
                        ? (tag.artist ?? '')
                        : 'Your local music library';
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: compact ? 11 : 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: _muted, fontSize: 10),
                        ),
                      ],
                    );
                  },
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                constraints: BoxConstraints.tightFor(
                  width: compact ? 34 : 40,
                  height: compact ? 34 : 40,
                ),
                padding: EdgeInsets.zero,
                onPressed: () => _audioPlayer.seekToPrevious(),
                icon: Icon(
                  Icons.skip_previous_rounded,
                  size: compact ? 20 : 24,
                ),
                color: Colors.white,
              ),
              StreamBuilder<PlayerState>(
                stream: _audioPlayer.playerStateStream,
                builder: (context, snapshot) {
                  final playing = snapshot.data?.playing ?? false;
                  return IconButton(
                    visualDensity: VisualDensity.compact,
                    constraints: BoxConstraints.tightFor(
                      width: compact ? 38 : 44,
                      height: compact ? 38 : 44,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: _toggleLocalPlayback,
                    icon: Icon(
                      playing
                          ? Icons.pause_circle_filled_rounded
                          : Icons.play_circle_fill_rounded,
                      size: compact ? 31 : 38,
                    ),
                    color: _accent,
                  );
                },
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                constraints: BoxConstraints.tightFor(
                  width: compact ? 34 : 40,
                  height: compact ? 34 : 40,
                ),
                padding: EdgeInsets.zero,
                onPressed: () => _audioPlayer.seekToNext(),
                icon: Icon(Icons.skip_next_rounded, size: compact ? 20 : 24),
                color: Colors.white,
              ),
              StreamBuilder<LoopMode>(
                stream: _audioPlayer.loopModeStream,
                initialData: _audioPlayer.loopMode,
                builder: (context, snapshot) {
                  final mode = snapshot.data ?? LoopMode.off;
                  return IconButton(
                    tooltip: switch (mode) {
                      LoopMode.off => 'Repeat off',
                      LoopMode.all => 'Repeat playlist',
                      LoopMode.one => 'Repeat current song',
                    },
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: _cycleRepeatMode,
                    icon: Icon(
                      mode == LoopMode.one
                          ? Icons.repeat_one_rounded
                          : Icons.repeat_rounded,
                      size: 18,
                    ),
                    color: mode == LoopMode.off ? _muted : _accent,
                  );
                },
              ),
              StreamBuilder<bool>(
                stream: _audioPlayer.shuffleModeEnabledStream,
                initialData: _audioPlayer.shuffleModeEnabled,
                builder: (context, snapshot) {
                  final enabled = snapshot.data ?? false;
                  return IconButton(
                    tooltip: enabled ? 'Shuffle on' : 'Shuffle off',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: _toggleShuffle,
                    icon: const Icon(Icons.shuffle_rounded, size: 18),
                    color: enabled ? _accent : _muted,
                  );
                },
              ),
            ],
          ),
          if (!compact)
            StreamBuilder<Duration?>(
              stream: _audioPlayer.durationStream,
              builder: (context, durationSnapshot) {
                final duration = durationSnapshot.data ?? Duration.zero;
                return StreamBuilder<Duration>(
                  stream: _audioPlayer.positionStream,
                  builder: (context, positionSnapshot) {
                    final position = positionSnapshot.data ?? Duration.zero;
                    final maxMs = duration.inMilliseconds;
                    final value = maxMs <= 0
                        ? 0.0
                        : position.inMilliseconds.clamp(0, maxMs).toDouble();
                    return Row(
                      children: [
                        Text(
                          _musicTime(position),
                          style: const TextStyle(color: _muted, fontSize: 9),
                        ),
                        Expanded(
                          child: Slider(
                            value: value,
                            max: maxMs <= 0 ? 1 : maxMs.toDouble(),
                            onChanged: maxMs <= 0
                                ? null
                                : (next) => _audioPlayer.seek(
                                    Duration(milliseconds: next.round()),
                                  ),
                            activeColor: _accent,
                            inactiveColor: const Color(0xFF344957),
                          ),
                        ),
                        Text(
                          _musicTime(duration),
                          style: const TextStyle(color: _muted, fontSize: 9),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildExternalMedia() {
    final media = _externalMedia;
    final position = _externalPosition;
    final title = media?.title?.toString() ?? 'Nothing is playing';
    final artist =
        media?.artist?.toString() ??
        'Start playback in YouTube Music, Spotify or another media app';
    final isPlaying = media?.state?.isPlaying == true;
    final progress = ((position?.progress as num?)?.toDouble() ?? 0.0)
        .clamp(0.0, 1.0)
        .toDouble();
    final duration = position?.duration as Duration?;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 330;
        final artSize = compact ? 72.0 : 116.0;
        final gap = compact ? 5.0 : 16.0;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            18,
            compact ? 4 : 12,
            18,
            compact ? 6 : 18,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(
                0.0,
                constraints.maxHeight - (compact ? 10 : 30),
              ),
            ),
            child: !_externalMediaPermission
                ? _musicEmptyState(
                    Icons.headphones_rounded,
                    'CONNECT PHONE MEDIA',
                    'Allow notification access so RIDE TFT can read and control supported media sessions from other apps.',
                    action: _externalMediaLoading
                        ? 'OPENING SETTINGS…'
                        : 'GRANT MEDIA ACCESS',
                    onAction: _externalMediaLoading
                        ? null
                        : _requestExternalMediaPermission,
                  )
                : Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: artSize,
                        height: artSize,
                        decoration: BoxDecoration(
                          color: const Color(0xFF183342),
                          borderRadius: BorderRadius.circular(22),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: media?.albumArt != null
                            ? Image.memory(media.albumArt, fit: BoxFit.cover)
                            : Icon(
                                Icons.graphic_eq_rounded,
                                color: _accent,
                                size: compact ? 36 : 54,
                              ),
                      ),
                      SizedBox(height: gap),
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: compact ? 15 : 19,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: _muted, fontSize: 11),
                      ),
                      SizedBox(height: compact ? 2 : 8),
                      Row(
                        children: [
                          Text(
                            _musicTime(position?.position as Duration?),
                            style: const TextStyle(color: _muted, fontSize: 10),
                          ),
                          Expanded(
                            child: Slider(
                              value: progress,
                              onChanged: duration == null
                                  ? null
                                  : (v) {
                                      _externalMediaService.seekTo(
                                        Duration(
                                          milliseconds:
                                              (duration.inMilliseconds * v)
                                                  .round(),
                                        ),
                                      );
                                    },
                              activeColor: _accent,
                              inactiveColor: const Color(0xFF344957),
                            ),
                          ),
                          Text(
                            _musicTime(duration),
                            style: const TextStyle(color: _muted, fontSize: 10),
                          ),
                        ],
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            iconSize: 30,
                            visualDensity: VisualDensity.compact,
                            onPressed: () =>
                                _externalMediaService.skipToPrevious(),
                            icon: const Icon(Icons.skip_previous_rounded),
                            color: Colors.white,
                          ),
                          IconButton(
                            iconSize: compact ? 42 : 54,
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _externalMediaService.playPause(),
                            icon: Icon(
                              isPlaying
                                  ? Icons.pause_circle_filled_rounded
                                  : Icons.play_circle_fill_rounded,
                            ),
                            color: _accent,
                          ),
                          IconButton(
                            iconSize: 30,
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _externalMediaService.skipToNext(),
                            icon: const Icon(Icons.skip_next_rounded),
                            color: Colors.white,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Controls the active Android media session. Some apps may expose limited metadata or controls.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: _muted, fontSize: 9),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }

  Widget _musicEmptyState(
    IconData icon,
    String title,
    String message, {
    String? action,
    Future<void> Function()? onAction,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 180;

        return SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight.isFinite
                  ? constraints.maxHeight
                  : 0,
            ),
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(compact ? 6 : 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, color: _accent, size: compact ? 22 : 42),
                    SizedBox(height: compact ? 4 : 14),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: compact ? 9 : 13,
                        fontWeight: FontWeight.w900,
                        letterSpacing: compact ? .6 : 1.2,
                      ),
                    ),
                    SizedBox(height: compact ? 3 : 8),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: _muted,
                        fontSize: compact ? 8 : 11,
                      ),
                    ),
                    if (action != null) ...[
                      SizedBox(height: compact ? 4 : 16),
                      OutlinedButton(
                        style: compact
                            ? OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                minimumSize: const Size(0, 28),
                              )
                            : null,
                        onPressed: onAction,
                        child: Text(
                          action,
                          style: TextStyle(fontSize: compact ? 9 : 14),
                        ),
                      ),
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

  Widget _buildFullMapScreen() {
    return LayoutBuilder(
      builder: (context, constraints) {
        return Stack(
          fit: StackFit.expand,
          children: [
            if (_mapboxAccessToken.isNotEmpty)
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
                child: mb.MapWidget(
                  styleUri: _activeMapStyleUri,
                  onMapCreated: _onMapCreated,
                  onStyleLoadedListener: _onMapStyleLoaded,
                  onMapIdleListener: (_) => unawaited(_onMapCameraIdle()),
                ),
              )
            else
              const _DemoMap(),
            if (_routePreviewMode)
              Positioned(
                left: 18,
                top: 16,
                right: 104,
                child: _routePreviewBanner(),
              ),
            if (_navigating && _routeSteps.isNotEmpty)
              Positioned(
                left: 18,
                top: 16,
                right: 104,
                child: _navigationBanner(),
              ),
            if (_mapboxAccessToken.isEmpty)
              Positioned(
                left: 18,
                bottom: 22,
                child: _mapTag(
                  icon: Icons.layers_rounded,
                  title: 'MAP PREVIEW',
                  subtitle: 'ADD MAPBOX ACCESS TOKEN',
                ),
              ),
            if (!_navigating && !_routePreviewMode)
              Positioned(
                left: 18,
                top: 16,
                right: 104,
                child: Material(
                  color: const Color(0xF20C1D2A),
                  borderRadius: BorderRadius.circular(16),
                  child: InkWell(
                    onTap: _routeLoading ? null : _openDestinationSearch,
                    borderRadius: BorderRadius.circular(16),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 13,
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.search_rounded,
                            color: _accent,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _routeLoading
                                  ? 'Finding route…'
                                  : 'Search places or destinations',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const Icon(
                            Icons.mic_none_rounded,
                            color: _muted,
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              right: 16,
              top: 16,
              child: Column(
                children: [
                  _screenSwitchButton(showMap: false, compact: true),
                  const SizedBox(height: 8),
                  _musicScreenButton(compact: true),
                  const SizedBox(height: 12),
                  _mapButton(_is3d ? '3D' : '2D', _togglePerspective),
                  const SizedBox(height: 7),
                  _mapButton('TOOLS', _openMapTools),
                  if (_navigating || _routePreviewMode) ...[
                    const SizedBox(height: 7),
                    _mapButton('ROUTES', _openRouteOptions),
                  ],
                  const SizedBox(height: 7),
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
                ],
              ),
            ),
            Positioned(
              left: 18,
              bottom: 18,
              child: Row(
                children: [
                  _navigationMetricPill(
                    'SPEED',
                    _speedKmh.toStringAsFixed(0),
                    'KM/H',
                  ),
                  if (_speedLimitKmh != null) ...[
                    const SizedBox(width: 8),
                    _speedLimitBadge(),
                  ],
                ],
              ),
            ),
            if (_navigating || _routePreviewMode)
              Positioned(
                right: 18,
                bottom: 18,
                child: _navigationMetricPill(
                  'REMAINING',
                  _routeDistanceLabel(),
                  '${_routeDurationLabel()} · ETA ${_routeArrivalLabel()}',
                ),
              ),
            if (!_navigating && !_routePreviewMode)
              Positioned(
                right: 18,
                bottom: 18,
                child: FilledButton.icon(
                  onPressed: _routeLoading ? null : _openDestinationSearch,
                  icon: const Icon(Icons.route_rounded, size: 18),
                  label: const Text('PLAN RIDE'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF087F70),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 14,
                    ),
                  ),
                ),
              ),
            if (_hudMode && _navigating)
              Positioned.fill(child: _buildHudOverlay()),
          ],
        );
      },
    );
  }

  Widget _buildDashboardStrip(bool compact) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportHeight = constraints.maxHeight;
        final availableWidth = constraints.maxWidth;
        final speedWidth = (availableWidth * 0.44)
            .clamp(compact ? 154.0 : 178.0, compact ? 190.0 : 225.0)
            .toDouble();
        final telemetryWidth = (availableWidth * 0.42)
            .clamp(compact ? 148.0 : 170.0, compact ? 182.0 : 215.0)
            .toDouble();
        return Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF111D28), Color(0xFF0A121A)],
            ),
            borderRadius: BorderRadius.circular(17),
            border: Border.all(color: const Color(0xFF2A3C4B)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x55000000),
                blurRadius: 14,
                offset: Offset(0, 5),
              ),
            ],
          ),
          child: Scrollbar(
            controller: _dashboardScrollController,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _dashboardScrollController,
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.all(compact ? 6 : 8),
              child: SizedBox(
                height: math.max(0.0, viewportHeight - (compact ? 12 : 16)),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: speedWidth,
                      child: _buildSpeedPanel(compact),
                    ),
                    SizedBox(width: compact ? 7 : 9),
                    SizedBox(
                      width: telemetryWidth,
                      child: _buildTelemetryPanel(compact),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildActiveNavigationLayout(BoxConstraints constraints) {
    // Keep navigation and the dashboard visible together. The map remains
    // fixed on the left; only the instrument strip on the right scrolls.
    final compact = constraints.maxWidth < 760 || constraints.maxHeight < 460;
    final mapWidth = (constraints.maxWidth * (compact ? 0.52 : 0.54))
        .clamp(0.0, constraints.maxWidth)
        .toDouble();
    return Padding(
      padding: EdgeInsets.fromLTRB(7, compact ? 5 : 8, 7, compact ? 6 : 9),
      child: Column(
        children: [
          _buildTopBar(compact),
          SizedBox(height: compact ? 6 : 9),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: mapWidth, child: _buildMapPanel()),
                SizedBox(width: compact ? 7 : 9),
                Expanded(child: _buildDashboardStrip(compact)),
              ],
            ),
          ),
          SizedBox(height: compact ? 6 : 9),
          _buildBottomBar(compact),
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
    return Container(
      height: compact ? 36 : 40,
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF142432), Color(0xFF0D1721)],
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF263B4B)),
      ),
      child: Row(
        children: [
          const Icon(Icons.speed_rounded, color: _accent, size: 20),
          const SizedBox(width: 6),
          const Text(
            'RIDE',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              letterSpacing: 2.1,
            ),
          ),
          const Text(
            ' / TFT',
            style: TextStyle(
              fontSize: 11,
              color: _muted,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
            ),
          ),
          SizedBox(width: compact ? 8 : 13),
          Flexible(
            child: _statusPill(
              _gpsAvailable
                  ? 'GPS LOCK'
                  : (_locationPermissionDenied ? 'GPS PERM' : 'GPS SEARCH'),
              _gpsAvailable ? const Color(0xFF53D6A4) : const Color(0xFFFFC36E),
              Icons.my_location_rounded,
            ),
          ),
          const Spacer(),
          if (!compact) ...[
            _statusPill(
              'BIKE LINK OFF',
              _muted,
              Icons.bluetooth_disabled_rounded,
            ),
            const SizedBox(width: 6),
          ],
          if (_weatherText != null) ...[
            _statusPill(
              _weatherText!,
              const Color(0xFFFFC36E),
              Icons.cloud_rounded,
            ),
            const SizedBox(width: 4),
          ],
          IconButton(
            tooltip: 'Ride history',
            onPressed: _showRideHistory,
            icon: const Icon(Icons.history_rounded, size: 17, color: _muted),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero,
          ),
          SizedBox(width: compact ? 4 : 8),
          const Icon(Icons.battery_5_bar_rounded, size: 16, color: _muted),
          const SizedBox(width: 4),
          Text(
            _clock,
            style: const TextStyle(
              fontFeatures: [FontFeature.tabularFigures()],
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSpeedPanel(bool compact) {
    final speedText = _gpsAvailable ? _speedKmh.toStringAsFixed(0) : '--';
    final average = _rideStartedAt == null || _rideSeconds == 0
        ? '--'
        : (_tripMeters / _rideSeconds * 3.6).toStringAsFixed(0);
    final maximum = _gpsAvailable ? _maxSpeedKmh.toStringAsFixed(0) : '--';

    return Column(
      children: [
        Expanded(
          flex: 7,
          child: _surface(
            padding: EdgeInsets.all(compact ? 8 : 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _eyebrow('LIVE SPEED'),
                    const Spacer(),
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: _gpsAvailable ? const Color(0xFF53D6A4) : _muted,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        speedText,
                        style: TextStyle(
                          fontSize: compact ? 52 : 68,
                          height: .9,
                          fontWeight: FontWeight.w900,
                          letterSpacing: compact ? -2.5 : -3.5,
                          color: Colors.white,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
                Text(
                  'KM / H',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _muted,
                    fontSize: compact ? 8 : 10,
                    letterSpacing: 2.2,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                SizedBox(height: compact ? 6 : 9),
                _speedArc(),
                SizedBox(height: compact ? 7 : 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _miniStat('AVG', average),
                    _miniStat('MAX', maximum),
                  ],
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: compact ? 6 : 8),
        Expanded(
          flex: 3,
          child: _surface(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 9 : 12,
              vertical: compact ? 6 : 8,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _eyebrow('TRIP DISTANCE'),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '${(_tripMeters / 1000).toStringAsFixed(1)} km',
                          style: TextStyle(
                            fontSize: compact ? 21 : 25,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 1,
                  height: compact ? 32 : 38,
                  color: const Color(0xFF344957),
                  margin: const EdgeInsets.symmetric(horizontal: 7),
                ),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _eyebrow('TIME'),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.timer_outlined,
                          size: 12,
                          color: _accent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _duration,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: compact ? 11 : 13,
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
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

  Future<void> _captureMapZoom() async {
    final map = _map;
    if (map == null) return;
    try {
      final state = await map.getCameraState();
      if (state.zoom.isFinite) _manualMapZoom = state.zoom.clamp(14.0, 21.0).toDouble();
    } catch (_) {}
  }

  Future<void> _onMapCameraIdle() async {
    if (!_captureNextMapIdleZoom || _mapPointerIds.length >= 2) return;
    _captureNextMapIdleZoom = false;
    await _captureMapZoom();
  }

  Future<void> _changeMapZoom(double delta) async {
    final map = _map;
    if (map == null) return;
    try {
      final current = await map.getCameraState();
      final nextZoom = (current.zoom + delta).clamp(14.0, 21.0).toDouble();
      _manualMapZoom = nextZoom;
      final position = _position;
      if (_followRide && position != null) {
        _lastCameraUpdateAt = null;
        _updateFollowCamera(position, force: true);
      } else {
        await map.easeTo(
          mb.CameraOptions(zoom: nextZoom),
          mb.MapAnimationOptions(duration: 180),
        );
      }
    } catch (_) {
      _showMessage('Map zoom is temporarily unavailable.');
    }
  }

  Widget _mapZoomButton(IconData icon, VoidCallback onTap) {
    return Material(
      color: const Color(0xE8101C27),
      elevation: 2,
      shadowColor: Colors.black54,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 38,
          height: 36,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0x664F7187)),
          ),
          child: Icon(icon, color: Colors.white, size: 20),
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
          if (_mapboxAccessToken.isNotEmpty)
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
              child: mb.MapWidget(
                  styleUri: _activeMapStyleUri,
                  onMapCreated: _onMapCreated,
                  onStyleLoadedListener: _onMapStyleLoaded,
                  onMapIdleListener: (_) => unawaited(_onMapCameraIdle()),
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
          if (_mapboxAccessToken.isEmpty)
            Positioned(
              left: 10,
              bottom: 42,
              child: _mapTag(
                icon: Icons.layers_rounded,
                title: 'MAP PREVIEW',
                subtitle: 'ADD MAPBOX ACCESS TOKEN',
              ),
            ),
          if (!_navigating && !_routePreviewMode)
            Positioned(
              right: 10,
              bottom: 10,
              child: Material(
                color: const Color(0xF20C1D2A),
                elevation: 4,
                shadowColor: Colors.black54,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  onTap: _routeLoading ? null : _openDestinationSearch,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: _accent.withValues(alpha: .55)),
                      gradient: const LinearGradient(
                        colors: [Color(0xFF173D51), Color(0xFF102330)],
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.route_rounded,
                          color: _accent,
                          size: 17,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _routeLoading ? 'CALCULATING…' : 'PLAN A RIDE',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                            letterSpacing: .9,
                          ),
                        ),
                        const SizedBox(width: 5),
                        const Icon(
                          Icons.arrow_forward_rounded,
                          color: _accent,
                          size: 14,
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
      constraints: const BoxConstraints(minHeight: 58, maxHeight: 68),
      padding: const EdgeInsets.fromLTRB(10, 7, 5, 7),
      decoration: BoxDecoration(
        color: const Color(0xF20B1720),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _accent.withValues(alpha: .65)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: _accent.withValues(alpha: .14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.route_rounded, color: _accent, size: 19),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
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
                    fontSize: 11,
                  ),
                ),
                Text(
                  '${_routeDistanceLabel()} · ${_routeDurationLabel()} · ${_routeOptions.length} options',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 8,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          FilledButton(
            onPressed: _startNavigationFromPreview,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              minimumSize: const Size(0, 34),
              backgroundColor: const Color(0xFF087F70),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            child: const Text(
              'START',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 9),
            ),
          ),
          IconButton(
            onPressed: _stopNavigation,
            icon: const Icon(Icons.close_rounded, color: _muted, size: 17),
            tooltip: 'Cancel route preview',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 28, height: 30),
            padding: EdgeInsets.zero,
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
    return Column(
      children: [
        Expanded(
          flex: 4,
          child: _surface(
            padding: EdgeInsets.all(compact ? 8 : 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _eyebrow('COMPASS'),
                Expanded(
                  child: Center(
                    child: Transform.rotate(
                      angle: ((heading ?? 0) * math.pi / 180),
                      child: Icon(
                        Icons.navigation_rounded,
                        color: _accent,
                        size: compact ? 27 : 35,
                        shadows: const [
                          Shadow(color: Color(0x8870D7FF), blurRadius: 12),
                        ],
                      ),
                    ),
                  ),
                ),
                Text(
                  headingText,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: compact ? 15 : 18,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  _cardinal(heading),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: compact ? 8 : 9,
                    letterSpacing: 1.4,
                    color: _muted,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: compact ? 6 : 8),
        Expanded(
          flex: 5,
          child: _surface(
            padding: EdgeInsets.all(compact ? 8 : 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _eyebrow('BIKE TELEMETRY'),
                    const Spacer(),
                    const Icon(Icons.sensors_rounded, color: _accent, size: 13),
                  ],
                ),
                SizedBox(height: compact ? 3 : 6),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _telemetryLine('RPM', '—'),
                      _telemetryLine('GEAR', '—'),
                      _telemetryLine('FUEL', '${_fuelLevelPercent.round()}%'),
                      _telemetryLine(
                        'RANGE',
                        '${_estimatedRangeKm.round()} km',
                      ),
                    ],
                  ),
                ),
                Container(height: 1, color: const Color(0xFF263440)),
                SizedBox(height: compact ? 4 : 6),
                const Row(
                  children: [
                    Icon(
                      Icons.bluetooth_disabled_rounded,
                      size: 12,
                      color: _muted,
                    ),
                    SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        'NOT CONNECTED',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 8,
                          color: _muted,
                          fontWeight: FontWeight.w800,
                          letterSpacing: .5,
                        ),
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
    return Container(
      height: compact ? 54 : 62,
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 11, vertical: 5),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF172633), Color(0xFF0E1821)],
        ),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0xFF2A3D4C)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x44000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'RIDE SESSION',
                  maxLines: 1,
                  style: TextStyle(
                    color: _muted,
                    fontSize: 7,
                    letterSpacing: .9,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(
                  _rideStartedAt == null ? 'READY' : _duration,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _rideStartedAt == null
                        ? const Color(0xFF73D6B3)
                        : Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 7),
          FilledButton.icon(
            onPressed: _toggleRide,
            style: FilledButton.styleFrom(
              backgroundColor: _rideStartedAt == null
                  ? const Color(0xFF087F70)
                  : const Color(0xFF8B3439),
              foregroundColor: Colors.white,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 9 : 14,
                vertical: compact ? 9 : 11,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
              visualDensity: VisualDensity.compact,
              elevation: 0,
            ),
            icon: Icon(
              _rideStartedAt == null
                  ? Icons.play_arrow_rounded
                  : Icons.stop_rounded,
              size: 15,
            ),
            label: Text(
              _rideStartedAt == null ? 'START' : 'END',
              style: const TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w900,
                letterSpacing: .7,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mediaControl({
    required IconData icon,
    required VoidCallback onPressed,
    required double size,
    bool accent = false,
  }) {
    return IconButton(
      onPressed: onPressed,
      icon: Icon(icon, size: size),
      color: accent ? _accent : Colors.white,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 32, height: 34),
      padding: EdgeInsets.zero,
      splashRadius: 18,
    );
  }

  Widget _statusPill(String label, Color color, IconData icon) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: .28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 8,
                letterSpacing: .55,
                fontWeight: FontWeight.w900,
              ),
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
      clipBehavior: Clip.antiAlias,
      padding: padding,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1A2A37), Color(0xFF101A24)],
        ),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0xFF304657)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 8,
            offset: Offset(0, 3),
          ),
        ],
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
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: _muted,
            fontSize: 7,
            letterSpacing: 1.1,
            fontWeight: FontWeight.w900,
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.w900,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _telemetryLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: _muted,
                fontSize: 8,
                fontWeight: FontWeight.w800,
                letterSpacing: .4,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w900,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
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
      color: const Color(0xE8101C27),
      elevation: 2,
      shadowColor: Colors.black54,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 34),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0x664F7187)),
          ),
          child: Center(
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 8,
                fontWeight: FontWeight.w900,
                letterSpacing: .7,
              ),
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
        text: 'MAP PREVIEW  ·  ADD MAPBOX ACCESS TOKEN',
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
