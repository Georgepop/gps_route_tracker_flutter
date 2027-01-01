import 'dart:convert';

import 'package:http/http.dart' as http;

class PointUploader {
  PointUploader(String url, {http.Client? client})
      : endpoint = Uri.parse(url),
        client = client ?? http.Client() {
    if (endpoint.scheme != 'https' || endpoint.host.isEmpty) {
      throw ArgumentError('TRACKER_URL must be an HTTPS URL');
    }
  }

  final Uri endpoint;
  final http.Client client;

  Future<bool> send(Map<String, Object?> point) async {
    final request = http.Request('POST', endpoint)
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode(point);
    final response = await client.send(request).timeout(const Duration(seconds: 10));
    await response.stream.drain<void>().timeout(const Duration(seconds: 10));
    return response.statusCode >= 200 && response.statusCode < 300;
  }
}
