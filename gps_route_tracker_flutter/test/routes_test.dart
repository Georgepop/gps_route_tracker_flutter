import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_route_tracker/history.dart';
import 'package:gps_route_tracker/route_map.dart';
import 'package:gps_route_tracker/routes.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _OfflineTiles extends TileProvider {
  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      MemoryImage(TileProvider.transparentImage);
}

void main() {
  testWidgets('overview fits separate lines and a single-point marker offline',
      (tester) async {
    const tracks = [
      [LatLng(1, 1), LatLng(2, 2)],
      [LatLng(3, 4), LatLng(4, 5)],
      [LatLng(-2, -3)],
    ];
    await tester.pumpWidget(MaterialApp(
      home: RouteMap(tracks: tracks, tileProvider: _OfflineTiles()),
    ));
    await tester.pump();
    final lines = tester.widget<PolylineLayer>(
        find.byWidgetPredicate((w) => w is PolylineLayer));
    expect(lines.polylines.map((line) => line.points), tracks.take(2));
    final markers = tester.widget<MarkerLayer>(find.byType(MarkerLayer));
    expect(markers.markers.single.point, tracks.last.single);
    final camera = MapCamera.of(tester.element(find.byType(MarkerLayer)));
    for (final point in tracks.expand((route) => route)) {
      expect(camera.visibleBounds.contains(point), isTrue);
    }
  });

  test('selects Streets v12 or OpenStreetMap for an empty token', () {
    expect(
      mapTileUrlTemplate('pk.test'),
      'https://api.mapbox.com/styles/v1/mapbox/streets-v12/tiles/256/{z}/{x}/{y}@2x?access_token=pk.test',
    );
    expect(
      mapTileUrlTemplate(''),
      'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    );
  });

  testWidgets('history exports all and protects the recording from deletion',
      (tester) async {
    const saved = {'id': 1, 'started_at': '2026-01-01', 'distance_m': 20};
    const active = {'id': 2, 'started_at': '2026-01-02', 'distance_m': 0};
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    Future<HistorySelection?> open() => showModalBottomSheet<HistorySelection>(
          context: context,
          isScrollControlled: true,
          builder: (_) =>
              const HistorySheet(items: [active, saved], activeId: 2),
        );

    final export = open();
    await tester.pumpAndSettle();
    expect(find.text('Идёт запись'), findsOneWidget);
    expect(find.byTooltip('Удалить'), findsOneWidget);
    await tester.tap(find.text('Экспорт всех маршрутов в CSV'));
    await tester.pumpAndSettle();
    expect(await export, (RouteAction.csv, null));

    final removal = open();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Удалить'));
    await tester.pumpAndSettle();
    expect(await removal, (RouteAction.delete, saved));
    for (final confirm in [false, true]) {
      final result = confirmDelete(context, saved);
      await tester.pumpAndSettle();
      await tester.tap(find.text(confirm ? 'Удалить' : 'Отмена'));
      await tester.pumpAndSettle();
      expect(await result, confirm);
    }
  });

  Future<RouteDb> openStore() async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(version: 1, onCreate: RouteDb.createSchema),
    );
    addTearDown(db.close);
    return RouteDb.forTesting(db);
  }

  test(
      'one CSV shares every route in point order, including live and empty routes',
      () async {
    final store = await openStore();
    final db = await store.database;
    const header =
        'route_id,started_at,finished_at,distance_m,recorded_at,latitude,longitude,altitude,speed,accuracy\r\n';
    expect(await store.csv().join(), header);
    await db.execute('''
      INSERT INTO routes VALUES
        (1, '2026-01-01', '2026-01-02', 12),
        (2, '2026-01-03', NULL, 0),
        (3, '2026-01-04', NULL, 0)
    ''');
    await db.execute('''
      INSERT INTO route_points VALUES
        (1, 1, 2, 3, 4, 5, 6, '2026-01-01T02:00:00Z'),
        (2, 3, 7, 8, 9, 0, 1, '2026-01-04T01:00:00Z'),
        (3, 1, -1.25, 2, 3, 4, 5, '2026-01-01T01:00:00Z')
    ''');
    const first =
        '1,2026-01-01,2026-01-02,12.0,2026-01-01T01:00:00Z,-1.25,2.0,3.0,4.0,5.0\r\n'
        '1,2026-01-01,2026-01-02,12.0,2026-01-01T02:00:00Z,2.0,3.0,4.0,5.0,6.0\r\n';
    const empty = '2,2026-01-03,,0.0,,,,,,\r\n';
    const live =
        '3,2026-01-04,,17.5,2026-01-04T01:00:00Z,7.0,8.0,9.0,0.0,1.0\r\n';
    expect(await store.csv(onlyRoute: 1).join(), '$header$first');

    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late File file;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'share');
      expect(call.arguments['mimeTypes'], ['text/csv']);
      file = File((call.arguments['paths'] as List).single as String);
      expect(file.path, endsWith('/all_routes.csv'));
      expect(await file.readAsString(), '$header$first$empty$live');
      return '';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await shareCsv(
        store.csv(activeId: 3, liveDistance: 17.5), 'all_routes.csv');
    expect(await file.exists(), isFalse);
    await store.deleteRoute(1);
    expect(await store.csv(activeId: 3, liveDistance: 17.5).join(),
        '$header$empty$live');
  });

  test(
    'overview separates tracks, orders points and excludes the live copy',
    () async {
      final store = await openStore();
      final db = await store.database;
      final first = await store.startRoute();
      final second = await store.startRoute();
      expect(fitTracks(await store.tracks(null)), isNull);
      Future<void> insert(int id, int n) async {
        await db.insert('route_points', {
          'route_id': id,
          'latitude': n,
          'longitude': 0,
          'recorded_at': '2026-01-01T00:00:0${n}Z',
          'altitude': 0,
          'speed': 0,
          'accuracy': 1,
        });
      }

      await insert(first, 2);
      await insert(second, 3);
      await insert(first, 1);
      final tracks = await store.tracks(null);
      expect(tracks, hasLength(2));
      expect(tracks.first.map((p) => p.latitude), [1, 2]);
      expect(tracks.last.single.latitude, 3);
      expect(await store.tracks(second), [tracks.first]);
      await db.execute(
        "CREATE TRIGGER prevent_delete BEFORE DELETE ON routes BEGIN SELECT RAISE(ABORT, 'blocked'); END",
      );
      await expectLater(
        store.deleteRoute(first),
        throwsA(isA<DatabaseException>()),
      );
      expect(await store.points(first), hasLength(2));
      await db.execute('DROP TRIGGER prevent_delete');
      await store.deleteRoute(first);
      expect(await store.points(first), isEmpty);
      expect((await store.routes()).single['id'], second);
      expect(await store.tracks(null), [tracks.last]);
      expect(fitTracks(await store.tracks(null)), isNotNull);
    },
  );
}
