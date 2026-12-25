import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RouteDb.instance.database;
  runApp(const GpsTrackerApp());
}

class GpsTrackerApp extends StatelessWidget {
  const GpsTrackerApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'GPS Трекер',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: Colors.blue, useMaterial3: true),
    home: const TrackerPage(),
  );
}

class RouteDb {
  RouteDb._();
  static final instance = RouteDb._();
  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final path = p.join(await getDatabasesPath(), 'gps_routes.db');
    _db = await openDatabase(path, version: 1, onCreate: (db, version) async {
      await db.execute('''
        CREATE TABLE routes(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          started_at TEXT NOT NULL,
          finished_at TEXT,
          distance_m REAL NOT NULL DEFAULT 0
        )
      ''');
      await db.execute('''
        CREATE TABLE route_points(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          route_id INTEGER NOT NULL,
          latitude REAL NOT NULL,
          longitude REAL NOT NULL,
          altitude REAL NOT NULL,
          speed REAL NOT NULL,
          accuracy REAL NOT NULL,
          recorded_at TEXT NOT NULL,
          FOREIGN KEY(route_id) REFERENCES routes(id)
        )
      ''');
    });
    return _db!;
  }

  Future<int> startRoute() async {
    final db = await database;
    return db.insert('routes', {'started_at': DateTime.now().toIso8601String()});
  }

  Future<void> addPoint(int routeId, Position pos) async {
    final db = await database;
    await db.insert('route_points', {
      'route_id': routeId,
      'latitude': pos.latitude,
      'longitude': pos.longitude,
      'altitude': pos.altitude,
      'speed': pos.speed,
      'accuracy': pos.accuracy,
      'recorded_at': pos.timestamp.toIso8601String(),
    });
  }

  Future<void> finishRoute(int routeId, double distance) async {
    final db = await database;
    await db.update('routes', {
      'finished_at': DateTime.now().toIso8601String(),
      'distance_m': distance,
    }, where: 'id = ?', whereArgs: [routeId]);
  }

  Future<List<Map<String, Object?>>> routes() async {
    final db = await database;
    return db.query('routes', orderBy: 'started_at DESC');
  }

  Future<List<Map<String, Object?>>> points(int routeId) async {
    final db = await database;
    return db.query('route_points', where: 'route_id = ?',
      whereArgs: [routeId], orderBy: 'recorded_at ASC');
  }
}

class TrackerPage extends StatefulWidget {
  const TrackerPage({super.key});
  @override
  State<TrackerPage> createState() => _TrackerPageState();
}

class _TrackerPageState extends State<TrackerPage> {
  GoogleMapController? map;
  StreamSubscription<Position>? subscription;
  Position? current;
  int? routeId;
  bool recording = false;
  double distanceM = 0;
  final List<LatLng> track = [];
  List<Map<String, Object?>> history = [];
  String? error;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    _loadCurrentPosition();
  }

  Future<void> _loadHistory() async {
    history = await RouteDb.instance.routes();
    if (mounted) setState(() {});
  }

  Future<bool> _ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      setState(() => error = 'Включите геолокацию на телефоне.');
      await Geolocator.openLocationSettings();
      return false;
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      setState(() => error = 'Разрешите приложению доступ к геопозиции.');
      if (permission == LocationPermission.deniedForever) {
        await Geolocator.openAppSettings();
      }
      return false;
    }
    return true;
  }

  Future<void> _loadCurrentPosition() async {
    if (!await _ensurePermission()) return;
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high));
      if (!mounted) return;
      setState(() => current = pos);
      map?.animateCamera(CameraUpdate.newLatLngZoom(
        LatLng(pos.latitude, pos.longitude), 16));
    } catch (e) {
      setState(() => error = 'Не удалось получить GPS: $e');
    }
  }

  Future<void> _start() async {
    if (!await _ensurePermission()) return;
    final id = await RouteDb.instance.startRoute();
    routeId = id;
    distanceM = 0;
    track.clear();
    setState(() { recording = true; error = null; });

    final settings = AndroidSettings(
      accuracy: LocationAccuracy.bestForNavigation,
      distanceFilter: 5,
      intervalDuration: const Duration(seconds: 5),
      foregroundNotificationConfig: const ForegroundNotificationConfig(
        notificationTitle: 'GPS Трекер активен',
        notificationText: 'Записывается ваш маршрут в фоновом режиме',
        enableWakeLock: true,
        setOngoing: true,
      ),
    );

    subscription = Geolocator.getPositionStream(
      locationSettings: settings,
    ).listen((pos) async {
      if (routeId == null) return;
      if (pos.accuracy > 50) return; // отбрасываем слишком неточные точки
      if (current != null) {
        final step = Geolocator.distanceBetween(
          current!.latitude, current!.longitude, pos.latitude, pos.longitude);
        if (step < 500) distanceM += step; // защита от GPS-скачков
      }
      current = pos;
      track.add(LatLng(pos.latitude, pos.longitude));
      await RouteDb.instance.addPoint(routeId!, pos);
      if (mounted) {
        setState(() {});
        map?.animateCamera(CameraUpdate.newLatLng(
          LatLng(pos.latitude, pos.longitude)));
      }
    }, onError: (e) {
      if (mounted) setState(() => error = 'Ошибка GPS: $e');
    });
  }

  Future<void> _stop() async {
    await subscription?.cancel();
    subscription = null;
    if (routeId != null) {
      await RouteDb.instance.finishRoute(routeId!, distanceM);
    }
    routeId = null;
    setState(() => recording = false);
    await _loadHistory();
  }

  Set<Polyline> get polylines => track.length < 2 ? {} : {
    Polyline(
      polylineId: const PolylineId('current_track'),
      points: track,
      width: 5,
      color: Colors.blue,
    )
  };

  Future<void> _showHistory() async {
    final items = await RouteDb.instance.routes();
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(height: MediaQuery.of(ctx).size.height * .65,
          child: ListView(
            children: [
              const ListTile(title: Text('История маршрутов',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
              ...items.map((r) => ListTile(
                leading: const Icon(Icons.route),
                title: Text(DateFormat('dd.MM.yyyy HH:mm').format(
                  DateTime.parse(r['started_at'] as String))),
                subtitle: Text('${((r['distance_m'] as num?) ?? 0).toStringAsFixed(0)} м'),
                onTap: () async {
                  final pts = await RouteDb.instance.points(r['id'] as int);
                  if (!mounted) return;
                  Navigator.pop(ctx);
                  setState(() {
                    track
                      ..clear()
                      ..addAll(pts.map((pt) => LatLng(
                        pt['latitude'] as double, pt['longitude'] as double)));
                  });
                  if (track.isNotEmpty) {
                    map?.animateCamera(CameraUpdate.newLatLngZoom(track.first, 14));
                  }
                },
              )),
              if (items.isEmpty)
                const ListTile(title: Text('Пока нет сохранённых маршрутов')),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    subscription?.cancel();
    map?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final start = current == null
      ? const LatLng(50.1109, 8.6821)
      : LatLng(current!.latitude, current!.longitude);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Мой GPS-маршрут'),
        actions: [IconButton(
          onPressed: _showHistory,
          icon: const Icon(Icons.history),
          tooltip: 'История',
        )],
      ),
      body: Column(children: [
        Expanded(child: GoogleMap(
          initialCameraPosition: CameraPosition(target: start, zoom: 14),
          myLocationEnabled: true,
          myLocationButtonEnabled: true,
          polylines: polylines,
          onMapCreated: (c) => map = c,
        )),
        if (error != null)
          Padding(padding: const EdgeInsets.all(8),
            child: Text(error!, style: const TextStyle(color: Colors.red))),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              _metric('Расстояние', '${(distanceM / 1000).toStringAsFixed(2)} км'),
              _metric('Скорость', current == null
                ? '—' : '${(current!.speed * 3.6).clamp(0, 300).toStringAsFixed(1)} км/ч'),
              _metric('Точек', '${track.length}'),
            ]),
            const SizedBox(height: 14),
            SizedBox(width: double.infinity, height: 52,
              child: FilledButton.icon(
                onPressed: recording ? _stop : _start,
                icon: Icon(recording ? Icons.stop : Icons.fiber_manual_record),
                label: Text(recording ? 'Завершить запись' : 'Начать запись'),
                style: FilledButton.styleFrom(
                  backgroundColor: recording ? Colors.red : Colors.green),
              )),
            const SizedBox(height: 4),
            Text(recording
              ? 'Запись продолжается в фоне. Не останавливайте приложение принудительно.'
              : 'Нажмите «Начать запись», чтобы сохранить маршрут.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall),
          ]),
        )
      ]),
    );
  }

  Widget _metric(String label, String value) => Column(children: [
    Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
    Text(label, style: const TextStyle(color: Colors.grey)),
  ]);
}
