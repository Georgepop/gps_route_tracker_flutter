import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';

import 'route_map.dart';
import 'routes.dart';

enum RouteAction { view, csv, delete }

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
  RouteDb.forTesting(Database database) : _db = database;
  static final instance = RouteDb._();
  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final path = p.join(await getDatabasesPath(), 'gps_routes.db');
    _db = await openDatabase(path, version: 1, onCreate: createSchema);
    return _db!;
  }

  static Future<void> createSchema(Database db, int version) async {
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
  }

  Future<int> startRoute() async {
    final db = await database;
    return db.insert('routes', {
      'started_at': DateTime.now().toIso8601String(),
    });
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
    await db.update(
      'routes',
      {'finished_at': DateTime.now().toIso8601String(), 'distance_m': distance},
      where: 'id = ?',
      whereArgs: [routeId],
    );
  }

  Future<List<Map<String, Object?>>> routes() async {
    final db = await database;
    return db.query('routes', orderBy: 'started_at DESC');
  }

  Future<List<Map<String, Object?>>> points(int routeId) async {
    final db = await database;
    return db.query(
      'route_points',
      where: 'route_id = ?',
      whereArgs: [routeId],
      orderBy: 'recorded_at ASC, id ASC',
    );
  }

  Future<List<List<LatLng>>> tracks(int? activeId) async {
    final db = await database;
    final rows = await db.query(
      'route_points',
      columns: ['route_id', 'latitude', 'longitude'],
      where: activeId == null ? null : 'route_id != ?',
      whereArgs: activeId == null ? null : [activeId],
      orderBy: 'route_id, recorded_at, id',
    );
    return groupTracks(rows).values.toList();
  }

  Future<void> deleteRoute(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('route_points', where: 'route_id = ?', whereArgs: [id]);
      await txn.delete('routes', where: 'id = ?', whereArgs: [id]);
    });
  }
}

class TrackerPage extends StatefulWidget {
  const TrackerPage({super.key});
  @override
  State<TrackerPage> createState() => _TrackerPageState();
}

class _TrackerPageState extends State<TrackerPage> {
  final map = MapController();
  int? displayedId;
  Future<List<List<LatLng>>>? overview;
  StreamSubscription<Position>? subscription;
  Position? current;
  int? routeId;
  bool get recording => routeId != null;
  bool changingRecording = false;
  double distanceM = 0;
  final List<LatLng> track = [];
  String? error;

  @override
  void initState() {
    super.initState();
    _loadCurrentPosition();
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

  Future<void> _loadCurrentPosition({bool recenter = false}) async {
    if (recording && current != null) {
      map.move(LatLng(current!.latitude, current!.longitude), 16);
      return;
    }
    if (!await _ensurePermission()) return;
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      );
      if (!mounted || recording) return;
      setState(() => current = pos);
      if (recenter || displayedId == null)
        map.move(LatLng(pos.latitude, pos.longitude), 16);
    } catch (e) {
      setState(() => error = 'Не удалось получить GPS: $e');
    }
  }

  Future<void> _toggleRecording() async {
    setState(() => changingRecording = true);
    try {
      await (recording ? _stop() : _start());
    } finally {
      if (mounted) setState(() => changingRecording = false);
    }
  }

  Future<void> _start() async {
    if (!await _ensurePermission()) return;
    final id = await RouteDb.instance.startRoute();
    if (!mounted) return;
    routeId = id;
    displayedId = id;
    distanceM = 0;
    track.clear();
    setState(() => error = null);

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

    subscription =
        Geolocator.getPositionStream(locationSettings: settings).listen(
      (pos) async {
        if (routeId == null) return;
        if (pos.accuracy > 50) return; // отбрасываем слишком неточные точки
        if (current != null) {
          final step = Geolocator.distanceBetween(
            current!.latitude,
            current!.longitude,
            pos.latitude,
            pos.longitude,
          );
          if (step < 500) distanceM += step; // защита от GPS-скачков
        }
        current = pos;
        track.add(LatLng(pos.latitude, pos.longitude));
        await RouteDb.instance.addPoint(routeId!, pos);
        if (mounted) {
          setState(() {});
          map.move(LatLng(pos.latitude, pos.longitude), map.camera.zoom);
        }
      },
      onError: (e) {
        if (mounted) setState(() => error = 'Ошибка GPS: $e');
      },
    );
  }

  Future<void> _stop() async {
    await subscription?.cancel();
    subscription = null;
    if (routeId != null) {
      await RouteDb.instance.finishRoute(routeId!, distanceM);
    }
    if (mounted) setState(() => routeId = null);
  }

  Future<void> _handleRoute(RowData route, RouteAction action) async {
    final id = route['id'] as int;
    try {
      if (action == RouteAction.delete) {
        if (id == routeId) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Удалить маршрут и все его точки?'),
            content: Text(route['started_at'] as String),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Удалить'),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted || id == routeId) return;
        await RouteDb.instance.deleteRoute(id);
        if (!mounted) return;
        setState(() {
          if (displayedId == id) {
            displayedId = null;
            track.clear();
            distanceM = 0;
          }
          if (overview != null) overview = RouteDb.instance.tracks(routeId);
        });
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Маршрут удалён')));
        return;
      }
      final points = await RouteDb.instance.points(id);
      if (!mounted) return;
      if (action == RouteAction.csv) {
        final name = 'route_$id.csv';
        await SharePlus.instance.share(
          ShareParams(
            files: [
              XFile.fromData(
                utf8.encode(routeCsv(route, points)),
                mimeType: 'text/csv',
              ),
            ],
            fileNameOverrides: [name],
          ),
        );
      } else if (!recording) {
        setState(() {
          overview = null;
          displayedId = id;
          distanceM = (route['distance_m'] as num).toDouble();
          track
            ..clear()
            ..addAll(points.map(coordinate));
        });
        final fit = fitTracks([track]);
        if (fit != null) map.fitCamera(fit);
      }
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка обработки маршрута: $e')),
        );
    }
  }

  Future<void> _showHistory() async {
    final items = await RouteDb.instance.routes();
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        void select(RowData route, RouteAction action) {
          Navigator.pop(ctx);
          _handleRoute(route, action);
        }

        return SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(ctx).height * .65,
            child: ListView(
              children: [
                const ListTile(
                  title: Text(
                    'История маршрутов',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                ),
                for (final r in items)
                  ListTile(
                    title: Text(
                      DateFormat('dd.MM.yyyy HH:mm')
                          .format(DateTime.parse(r['started_at'] as String)),
                    ),
                    subtitle: Text(
                      r['id'] == routeId
                          ? 'Идёт запись'
                          : '${(r['distance_m'] as num).toStringAsFixed(0)} м',
                    ),
                    onTap: recording ? null : () => select(r, RouteAction.view),
                    trailing: r['id'] == routeId
                        ? null
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Экспорт CSV',
                                icon: const Icon(Icons.share),
                                onPressed: () => select(r, RouteAction.csv),
                              ),
                              IconButton(
                                tooltip: 'Удалить',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => select(r, RouteAction.delete),
                              ),
                            ],
                          ),
                  ),
                if (items.isEmpty)
                  const ListTile(title: Text('Пока нет сохранённых маршрутов')),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    subscription?.cancel();
    map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Мой GPS-маршрут'),
        actions: [
          IconButton(
            onPressed: changingRecording ? null : _showHistory,
            icon: const Icon(Icons.history),
            tooltip: 'История',
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: overview == null ? 0 : 1,
        onDestinationSelected: (index) => setState(() {
          overview = index == 0 ? null : RouteDb.instance.tracks(routeId);
        }),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.route), label: 'Трекер'),
          NavigationDestination(icon: Icon(Icons.map), label: 'Все маршруты'),
        ],
      ),
      body: IndexedStack(
        index: overview == null ? 0 : 1,
        children: [
          Column(
            children: [
              Expanded(
                child: RouteMap(
                  controller: map,
                  locate: () => _loadCurrentPosition(recenter: true),
                  tracks: [List.of(track)],
                  current: current == null
                      ? null
                      : LatLng(current!.latitude, current!.longitude),
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    error!,
                    style: const TextStyle(color: Colors.red),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _metric(
                          'Расстояние',
                          '${(distanceM / 1000).toStringAsFixed(2)} км',
                        ),
                        _metric(
                          'Скорость',
                          current == null
                              ? '—'
                              : '${(current!.speed * 3.6).clamp(0, 300).toStringAsFixed(1)} км/ч',
                        ),
                        _metric('Точек', '${track.length}'),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: changingRecording ? null : _toggleRecording,
                        icon: Icon(
                          recording ? Icons.stop : Icons.fiber_manual_record,
                        ),
                        label: Text(
                          recording ? 'Завершить запись' : 'Начать запись',
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor:
                              recording ? Colors.red : Colors.green,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      recording
                          ? 'Запись продолжается в фоне. Не останавливайте приложение принудительно.'
                          : 'Нажмите «Начать запись», чтобы сохранить маршрут.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (overview != null)
            FutureBuilder<List<List<LatLng>>>(
              future: overview,
              builder: (context, snapshot) {
                if (snapshot.hasError)
                  return const Center(child: Text('Ошибка загрузки маршрутов'));
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                final tracks = [
                  ...snapshot.data!,
                  if (recording && track.isNotEmpty) List<LatLng>.of(track),
                ];
                return RouteMap(
                  tracks: tracks,
                  current: tracks.isEmpty && current != null
                      ? LatLng(current!.latitude, current!.longitude)
                      : null,
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _metric(String label, String value) => Column(
        children: [
          Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
          ),
          Text(label, style: const TextStyle(color: Colors.grey)),
        ],
      );
}
