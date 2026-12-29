import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

typedef RowData = Map<String, Object?>;

LatLng coordinate(RowData row) => LatLng(
      (row['latitude'] as num).toDouble(),
      (row['longitude'] as num).toDouble(),
    );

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
  Stream<String> csv(
      {int? onlyRoute, int? activeId, double? liveDistance}) async* {
    const fields = [
      'route_id',
      'started_at',
      'finished_at',
      'distance_m',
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
      SELECT r.id AS route_id, r.started_at, r.finished_at, r.distance_m,
             p.recorded_at, p.latitude, p.longitude, p.altitude, p.speed, p.accuracy
      FROM routes r LEFT JOIN route_points p ON p.route_id = r.id
      ${onlyRoute == null ? '' : 'WHERE r.id = ?'}
      ORDER BY r.id, p.recorded_at, p.id
    ''', onlyRoute == null ? null : [onlyRoute]);
    try {
      while (await cursor.moveNext()) {
        final row = cursor.current;
        // All stored values are numbers or ISO 8601 timestamps.
        final values = fields.map((key) {
          if (key == 'distance_m' && row['route_id'] == activeId) {
            return liveDistance ?? row[key];
          }
          return row[key] ?? '';
        });
        yield '${values.join(',')}\r\n';
      }
    } finally {
      await cursor.close();
    }
  }

  Future<void> deleteRoute(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('route_points', where: 'route_id = ?', whereArgs: [id]);
      await txn.delete('routes', where: 'id = ?', whereArgs: [id]);
    });
  }
}
