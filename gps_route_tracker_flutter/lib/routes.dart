import 'package:latlong2/latlong.dart';

typedef RowData = Map<String, Object?>;

const mapboxApiKey = String.fromEnvironment(
  'MAPBOX_ACCESS_TOKEN',
  defaultValue:
      'pk.eyJ1IjoiZ2VvcmdlcG9wMTIzIiwiYSI6ImNrNjltMTN5aDAzeXQza21zM25xYnN4bjYifQ.ucBvn3KqtT6rTwYGsF5FYg',
);

String mapTileUrlTemplate(String mapboxAccessToken) {
  if (mapboxAccessToken.isNotEmpty) {
    return 'https://api.mapbox.com/styles/v1/mapbox/streets-v12/tiles/256/{z}/{x}/{y}@2x?access_token=$mapboxAccessToken';
  }
  return 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
}

LatLng coordinate(RowData row) => LatLng(
      (row['latitude'] as num).toDouble(),
      (row['longitude'] as num).toDouble(),
    );

Map<int, List<LatLng>> groupTracks(Iterable<RowData> rows) {
  final tracks = <int, List<LatLng>>{};
  for (final row in rows) {
    (tracks[row['route_id'] as int] ??= []).add(coordinate(row));
  }
  return tracks;
}

// SQLite stores only numbers and ISO timestamps in these columns.
String routeCsv(RowData route, List<RowData> points) {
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
  final csv = StringBuffer('${fields.join(',')}\r\n');
  for (final point in points.isEmpty ? [<String, Object?>{}] : points) {
    final row = {...route, ...point, 'route_id': route['id']};
    csv.write(fields.map((key) => row[key] ?? '').join(','));
    csv.write('\r\n');
  }
  return csv.toString();
}
