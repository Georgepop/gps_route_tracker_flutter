import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_route_tracker/main.dart';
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

  test('CSV retains metadata, measurements and empty routes', () {
    const route = {
      'id': 7,
      'started_at': '2026-01-01T00:00:00',
      'distance_m': 12,
    };
    const point = {
      'recorded_at': '2026-01-01T00:00:01Z',
      'latitude': -1.25,
      'longitude': 2,
      'altitude': 3,
      'speed': 4,
      'accuracy': 5,
    };
    expect(
      routeCsv(route, [point]),
      'route_id,started_at,finished_at,distance_m,recorded_at,latitude,longitude,altitude,speed,accuracy\r\n'
      '7,2026-01-01T00:00:00,,12,2026-01-01T00:00:01Z,-1.25,2,3,4,5\r\n',
    );
    expect(
      routeCsv(route, []),
      endsWith('7,2026-01-01T00:00:00,,12,,,,,,\r\n'),
    );
  });

  test(
    'overview separates tracks, orders points and excludes the live copy',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: RouteDb.createSchema,
        ),
      );
      addTearDown(db.close);
      final store = RouteDb.forTesting(db);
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
