import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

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

CameraFit? fitTracks(Iterable<List<LatLng>> tracks) {
  final points = tracks.expand((track) => track).toList();
  if (points.isEmpty) return null;
  return CameraFit.coordinates(
    coordinates: points,
    maxZoom: 16,
    padding: const EdgeInsets.fromLTRB(32, 32, 32, 76),
  );
}

class RouteMap extends StatelessWidget {
  const RouteMap({
    super.key,
    required this.tracks,
    this.controller,
    this.tileProvider,
    this.locate,
    this.current,
  });
  final List<List<LatLng>> tracks;
  final MapController? controller;
  final TileProvider? tileProvider;
  final LatLng? current;
  final VoidCallback? locate;

  @override
  Widget build(BuildContext context) {
    final overview = controller == null;
    final colors = [
      Colors.blue,
      Colors.red,
      Colors.green,
      Colors.deepPurple,
      Colors.orange,
    ];
    Color color(int i) => colors[i % colors.length];
    return FlutterMap(
      // flutter_map applies initialCameraFit only on first layout. Fit again
      // when the first live fix arrives on a previously empty overview.
      key: overview ? ValueKey(tracks.isEmpty) : null,
      mapController: controller,
      options: MapOptions(
        initialCenter: current ?? const LatLng(50.1109, 8.6821),
        initialZoom: 14,
        initialCameraFit: overview ? fitTracks(tracks) : null,
        maxZoom: 20,
      ),
      children: [
        _BaseTiles(provider: tileProvider),
        PolylineLayer(
          polylines: [
            for (var i = 0; i < tracks.length; i++)
              if (tracks[i].length > 1)
                Polyline(points: tracks[i], strokeWidth: 5, color: color(i)),
          ],
        ),
        MarkerLayer(
          markers: [
            for (var i = 0; i < tracks.length; i++)
              if (tracks[i].length == 1)
                Marker(
                  point: tracks[i].first,
                  child: Icon(Icons.place, color: color(i)),
                ),
            if (current != null)
              Marker(
                point: current!,
                child: const Icon(Icons.my_location, color: Colors.indigo),
              ),
          ],
        ),
        if (overview && tracks.isEmpty)
          const Align(
            alignment: Alignment.topCenter,
            child: Card(
              child: Padding(
                padding: EdgeInsets.all(8),
                child: Text('Нет записанных точек'),
              ),
            ),
          ),
        if (!overview)
          Align(
            alignment: Alignment.topRight,
            child: Card(
              child: IconButton(
                tooltip: 'Моё местоположение',
                icon: const Icon(Icons.my_location),
                onPressed: locate,
              ),
            ),
          ),
        Align(
          alignment: Alignment.bottomLeft,
          child: Material(
            color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.9),
            child:
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (mapboxApiKey.isNotEmpty)
                ColoredBox(
                  color: Colors.black87,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Image.asset('assets/mapbox_logo_icon.png',
                        width: 85, height: 21, semanticLabel: 'Mapbox'),
                  ),
                ),
              if (mapboxApiKey.isNotEmpty)
                _credit('© Mapbox', 'https://www.mapbox.com/about/maps/'),
              _credit('© OpenStreetMap contributors',
                  'https://www.openstreetmap.org/copyright'),
              if (mapboxApiKey.isNotEmpty)
                _credit(
                    'Improve this map', 'https://www.mapbox.com/map-feedback/'),
            ]),
          ),
        ),
      ],
    );
  }

  Widget _credit(String text, String url) => InkWell(
        onTap: () => launchUrl(Uri.parse(url)),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Text(text,
              style: const TextStyle(
                  fontSize: 11, decoration: TextDecoration.underline)),
        ),
      );
}

// Keep the tile provider and its HTTP client alive across GPS updates.
class _BaseTiles extends StatefulWidget {
  const _BaseTiles({this.provider});
  final TileProvider? provider;

  @override
  State<_BaseTiles> createState() => _BaseTilesState();
}

class _BaseTilesState extends State<_BaseTiles> {
  late final tiles = TileLayer(
    tileProvider: widget.provider,
    urlTemplate: mapTileUrlTemplate(mapboxApiKey),
    userAgentPackageName: 'com.example.gps_route_tracker',
    maxNativeZoom: mapboxApiKey.isEmpty ? 19 : 20,
  );

  @override
  Widget build(BuildContext context) => tiles;
}
