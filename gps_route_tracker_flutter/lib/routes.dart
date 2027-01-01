import 'dart:async';

import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'upload.dart';

typedef RowData = Map<String, Object?>;

LatLng coordinate(RowData row) => LatLng(
      (row['latitude'] as num).toDouble(),
      (row['longitude'] as num).toDouble(),
    );

class RouteDb {
  static PointUploader? _configuredUploader() {
    const url = String.fromEnvironment('TRACKER_URL');
    return url.isEmpty ? null : PointUploader(url);
  }

  RouteDb._() : uploader = _configuredUploader();
  RouteDb.forTesting(Database database, {this.uploader}) : _db = database;
  static final instance = RouteDb._();

  final PointUploader? uploader;
  bool _sending = false;
  bool _requested = false;
  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final path = p.join(await getDatabasesPath(), 'gps_routes.db');
    _db = await openDatabase(path,
        version: 2, onCreate: createSchema, onUpgrade: upgrade);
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
          speed ${version == 1 ? "REAL" : "INTEGER"} NOT NULL,
          accuracy REAL NOT NULL,
          recorded_at TEXT NOT NULL,
          FOREIGN KEY(route_id) REFERENCES routes(id)
        )
      ''');
    if (version >= 2) await upgrade(db, 1, version);
  }

  static Future<void> upgrade(Database db, int oldVersion, int version) async {
    await db.execute('CREATE TABLE installation (device_id TEXT NOT NULL)');
    await db.execute('INSERT INTO installation VALUES (lower(hex(randomblob(16))))');
    await db.execute('CREATE TABLE pending (point_id INTEGER PRIMARY KEY, endpoint TEXT NOT NULL)');
  }

  Future<int> startRoute() async {
    final db = await database;
    return db.insert('routes', {
      'started_at': DateTime.now().toIso8601String(),
    });
  }

  Future<void> addPoint(int routeId, Position pos) async {
    final db = await database;
    final point = {
      'route_id': routeId,
      'latitude': pos.latitude,
      'longitude': pos.longitude,
      'altitude': pos.altitude,
      'speed': pos.speed.round(),
      'accuracy': pos.accuracy,
      'recorded_at': pos.timestamp.toIso8601String(),
    };
    await db.transaction((txn) async {
      final id = await txn.insert('route_points', point);
      if (uploader != null) {
        await txn.insert('pending', {
          'point_id': id,
          'endpoint': uploader!.endpoint.toString(),
        });
      }
    });
    unawaited(flush());
  }

  // Only queue new fixes recorded with an endpoint configured. Keep offline
  // points until acknowledged, without holding a transaction during network IO.
  Future<void> flush() async {
    final target = uploader;
    if (target == null) return;
    if (_sending) {
      _requested = true;
      return;
    }
    _sending = true;
    try {
      final db = await database;
      do {
        _requested = false;
        final rows = await db.rawQuery('''
          SELECT device_id, point_id, route_id, recorded_at, latitude, longitude,
                 altitude, CAST(ROUND(speed) AS INTEGER) AS speed, accuracy
          FROM pending JOIN route_points ON route_points.id = point_id
          CROSS JOIN installation WHERE endpoint = ? ORDER BY point_id LIMIT 1
        ''', [target.endpoint.toString()]);
        if (rows.isEmpty) continue;
        if (!await target.send(rows.single)) return;
        await db.delete('pending',
            where: 'point_id = ?', whereArgs: [rows.single['point_id']]);
        _requested = true;
      } while (_requested);
    } on Exception catch (error) {
      if (const bool.fromEnvironment('TRACE_UPLOAD')) {
        print('Point upload deferred (${error.runtimeType})');
      }
    } finally {
      _sending = false;
    }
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

  Future<List<RowData>> routes() async {
    final db = await database;
    return db.query('routes', orderBy: 'started_at DESC');
  }

  Future<List<RowData>> points(int routeId) async {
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
    final cursor = await db.queryCursor(
      'route_points',
      columns: ['route_id', 'latitude', 'longitude'],
      where: activeId == null ? null : 'route_id != ?',
      whereArgs: activeId == null ? null : [activeId],
      orderBy: 'route_id, recorded_at, id',
    );
    final tracks = <int, List<LatLng>>{};
    try {
      while (await cursor.moveNext()) {
        final row = cursor.current;
        (tracks[row['route_id'] as int] ??= []).add(coordinate(row));
      }
    } finally {
      await cursor.close();
    }
    return tracks.values.toList();
  }

  // Read one snapshot in batches. A LEFT JOIN keeps routes with no GPS fix.
  Stream<String> csv({int? onlyRoute}) async* {
    const fields = [
      'route_id',
      'device_id',
      'recorded_at',
      'latitude',
      'longitude',
      'altitude',
      'speed',
      'accuracy',
    ];
    yield '${fields.join(',')}\r\n';
    final db = await database;
    final cursor = await db.rawQueryCursor('''
      SELECT r.id AS route_id, device_id,
             p.recorded_at, p.latitude, p.longitude, p.altitude, CAST(ROUND(p.speed) AS INTEGER) AS speed, p.accuracy
      FROM routes r CROSS JOIN installation LEFT JOIN route_points p ON p.route_id = r.id
      ${onlyRoute == null ? '' : 'WHERE r.id = ?'}
      ORDER BY r.id, p.recorded_at, p.id
    ''', onlyRoute == null ? null : [onlyRoute]);
    try {
      while (await cursor.moveNext()) {
        final row = cursor.current;
        final values = fields.map((key) => row[key] ?? '');
        yield '${values.join(',')}\r\n';
      }
    } finally {
      await cursor.close();
    }
  }

  Future<void> deleteRoute(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('pending',
          where: 'point_id IN (SELECT id FROM route_points WHERE route_id = ?)',
          whereArgs: [id]);
      await txn.delete('route_points', where: 'route_id = ?', whereArgs: [id]);
      await txn.delete('routes', where: 'id = ?', whereArgs: [id]);
    });
  }
}
