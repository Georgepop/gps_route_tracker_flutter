import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'history.dart';
import 'route_map.dart';
import 'routes.dart';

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

class TrackerPage extends StatefulWidget {
  const TrackerPage({super.key, this.store, this.tileProvider});

  final RouteDb? store;
  final TileProvider? tileProvider;

  @override
  State<TrackerPage> createState() => _TrackerPageState();
}

class _TrackerPageState extends State<TrackerPage> {
  late final store = widget.store ?? RouteDb.instance;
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
      if (!mounted) return false;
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
      if (!mounted) return false;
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
      if (recenter || displayedId == null) {
        map.move(LatLng(pos.latitude, pos.longitude), 16);
      }
    } catch (e) {
      if (mounted) setState(() => error = 'Не удалось получить GPS: $e');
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
    final id = await store.startRoute();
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
        await store.addPoint(routeId!, pos);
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
      await store.finishRoute(routeId!, distanceM);
    }
    if (mounted) setState(() => routeId = null);
  }

  Future<void> _showHistory() async {
    try {
      final items = await store.routes();
      if (!mounted) return;
      final selection = await showModalBottomSheet<HistorySelection>(
        context: context,
        isScrollControlled: true,
        builder: (_) => HistorySheet(items: items, activeId: routeId),
      );
      if (!mounted || selection == null) return;
      final (action, route) = selection;
      final id = route?['id'] as int?;
      if (action == RouteAction.csv) {
        await shareCsv(
          store.csv(onlyRoute: id, activeId: routeId, liveDistance: distanceM),
          id == null ? 'all_routes.csv' : 'route_$id.csv',
        );
        return;
      }
      if (id == null || id == routeId) return;
      if (action == RouteAction.delete) {
        final confirmed = await confirmDelete(context, route!);
        if (!confirmed || !mounted || id == routeId) return;
        await store.deleteRoute(id);
        if (!mounted) return;
        setState(() {
          if (displayedId == id) {
            displayedId = null;
            track.clear();
            distanceM = 0;
          }
          if (overview != null) overview = store.tracks(routeId);
        });
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Маршрут удалён')));
        return;
      }
      final points = await store.points(id);
      if (!mounted) return;
      final saved = points.map(coordinate).toList();
      if (recording) {
        // Inspect an earlier trip without replacing the recording in progress.
        await Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                appBar: AppBar(title: Text(routeTitle(route!))),
                body: RouteMap(
                  tileProvider: widget.tileProvider,
                  tracks: saved.isEmpty ? [] : [saved],
                ),
              ),
            ));
        return;
      }
      setState(() {
        overview = null;
        displayedId = id;
        distanceM = (route!['distance_m'] as num).toDouble();
        track
          ..clear()
          ..addAll(saved);
      });
      final fit = fitTracks([track]);
      if (fit != null) map.fitCamera(fit);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка обработки маршрута: $e')),
        );
      }
    }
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
        onDestinationSelected: changingRecording
            ? null
            : (index) => setState(() {
                  overview = index == 0 ? null : store.tracks(routeId);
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
                  tileProvider: widget.tileProvider,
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
                if (snapshot.hasError) {
                  return const Center(child: Text('Ошибка загрузки маршрутов'));
                }
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                final tracks = [
                  ...snapshot.data!,
                  if (recording && track.isNotEmpty) List<LatLng>.of(track),
                ];
                return RouteMap(
                  tileProvider: widget.tileProvider,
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
