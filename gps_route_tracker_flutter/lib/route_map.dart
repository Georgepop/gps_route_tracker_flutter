import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'routes.dart';

CameraFit? fitTracks(Iterable<List<LatLng>> tracks) {
  final points = tracks.expand((track) => track).toList();
  if (points.isEmpty) return null;
  return CameraFit.coordinates(
    coordinates: points,
    maxZoom: 16,
    padding: const EdgeInsets.fromLTRB(32, 32, 32, 76),
  );
}

class RouteMap extends StatefulWidget {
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
  State<RouteMap> createState() => _RouteMapState();
}

class _RouteMapState extends State<RouteMap> {
  // Reuse the tile cache and HTTP client across GPS updates.
  late final tiles = TileLayer(
    tileProvider: widget.tileProvider,
    urlTemplate: mapTileUrlTemplate(mapboxApiKey),
    userAgentPackageName: 'com.example.gps_route_tracker',
    maxNativeZoom: mapboxApiKey.isEmpty ? 19 : 20,
  );

  @override
  Widget build(BuildContext context) {
    final tracks = widget.tracks;
    final current = widget.current;
    final overview = widget.controller == null;
    final colors = [
      Colors.blue,
      Colors.red,
      Colors.green,
      Colors.deepPurple,
      Colors.orange,
    ];
    Color color(int i) => colors[i % colors.length];
    return FlutterMap(
      mapController: widget.controller,
      options: MapOptions(
        initialCenter: current ?? const LatLng(50.1109, 8.6821),
        initialZoom: 14,
        initialCameraFit: overview ? fitTracks(tracks) : null,
        maxZoom: 20,
      ),
      children: [
        tiles,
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
                onPressed: widget.locate,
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
