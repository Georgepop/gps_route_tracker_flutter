import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_route_tracker/upload.dart';
import 'package:http/io_client.dart';

void main() {
  test('send a synthetic point to a local HTTPS server', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final cert = '${dir.path}/cert.pem';
    final key = '${dir.path}/key.pem';
    final result = await Process.run('openssl', [
      'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
      '-keyout', key, '-out', cert, '-days', '1',
      '-subj', '/CN=localhost', '-addext', 'subjectAltName=IP:127.0.0.1',
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());

    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(key),
    );
    addTearDown(() => server.close(force: true));
    final client = IOClient(HttpClient(
      context: SecurityContext()..setTrustedCertificates(cert),
    )..findProxy = (_) => 'DIRECT');
    addTearDown(client.close);
    final uploader = PointUploader(
      'https://127.0.0.1:${server.port}/points',
      client: client,
    );
    const point = {'device_id': 'test', 'point_id': 1, 'speed': 6};
    final received = server.first.then((request) async {
      final body = await utf8.decoder.bind(request).join();
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
      expect(request.method, 'POST');
      expect(request.uri.path, '/points');
      expect(request.headers.contentType?.mimeType, 'application/json');
      expect(jsonDecode(body), point);
    });
    await Future.wait([received, expectLater(uploader.send(point), completion(true))]);
  });
}
