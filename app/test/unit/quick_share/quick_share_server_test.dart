import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/quick_share/quick_share_html.dart';
import 'package:localsend_app/quick_share/quick_share_server.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('M2 QuickShareServer & HTML security', () {
    late Directory tempDir;
    late QuickShareServer server;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('linksend_qs_test_');
      server = QuickShareServer();
    });

    tearDown(() async {
      await server.stop(notify: false);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('rejects missing or invalid 128-bit token with 403', () async {
      final f = File(p.join(tempDir.path, 'sample.txt'))..writeAsStringSync('hello');
      final port = await server.start(mode: QuickShareMode.download, sharedFiles: [f]);
      expect(server.token.length, greaterThanOrEqualTo(20));

      final client = HttpClient();
      try {
        final badReq = await client.getUrl(Uri.parse('http://127.0.0.1:$port/s/wrong_token'));
        final badRes = await badReq.close();
        expect(badRes.statusCode, HttpStatus.forbidden);
        await badRes.drain<void>();

        final rootReq = await client.getUrl(Uri.parse('http://127.0.0.1:$port/'));
        final rootRes = await rootReq.close();
        expect(rootRes.statusCode, HttpStatus.forbidden);
        await rootRes.drain<void>();
      } finally {
        client.close(force: true);
      }
    });

    test('downloads 0-byte file with 200 OK and Content-Length 0', () async {
      final emptyFile = File(p.join(tempDir.path, 'empty.bin'))..writeAsBytesSync(const []);
      final port = await server.start(mode: QuickShareMode.download, sharedFiles: [emptyFile]);

      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port/s/${server.token}/dl/0'));
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-10');
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        expect(res.contentLength, 0);
        final body = await res.fold<List<int>>([], (acc, chunk) => acc..addAll(chunk));
        expect(body, isEmpty);
      } finally {
        client.close(force: true);
      }
    });

    test('supports Range partial download (206) and rejects out-of-bounds Range (416)', () async {
      final data = List<int>.generate(100, (i) => i);
      final file = File(p.join(tempDir.path, 'chunked.bin'))..writeAsBytesSync(data);
      final port = await server.start(mode: QuickShareMode.download, sharedFiles: [file]);

      final client = HttpClient();
      try {
        // Valid range bytes=10-29 (20 bytes)
        final req1 = await client.getUrl(Uri.parse('http://127.0.0.1:$port/s/${server.token}/dl/0'));
        req1.headers.set(HttpHeaders.rangeHeader, 'bytes=10-29');
        final res1 = await req1.close();
        expect(res1.statusCode, HttpStatus.partialContent);
        expect(res1.headers.value(HttpHeaders.contentRangeHeader), 'bytes 10-29/100');
        final body1 = await res1.fold<List<int>>([], (acc, c) => acc..addAll(c));
        expect(body1, data.sublist(10, 30));

        // Out-of-bounds range bytes=100-120 -> 416
        final req2 = await client.getUrl(Uri.parse('http://127.0.0.1:$port/s/${server.token}/dl/0'));
        req2.headers.set(HttpHeaders.rangeHeader, 'bytes=100-120');
        final res2 = await req2.close();
        expect(res2.statusCode, HttpStatus.requestedRangeNotSatisfiable);
        expect(res2.headers.value(HttpHeaders.contentRangeHeader), 'bytes */100');
        await res2.drain<void>();

        // Malformed range -> 416
        final req3 = await client.getUrl(Uri.parse('http://127.0.0.1:$port/s/${server.token}/dl/0'));
        req3.headers.set(HttpHeaders.rangeHeader, 'bytes=abc-def');
        final res3 = await req3.close();
        expect(res3.statusCode, HttpStatus.requestedRangeNotSatisfiable);
        await res3.drain<void>();
      } finally {
        client.close(force: true);
      }
    });

    test('uploads RFC 5987 Chinese filename and strips path traversal', () async {
      final uploadDir = Directory(p.join(tempDir.path, 'uploads'));
      final uploaded = <File>[];
      final port = await server.start(
        mode: QuickShareMode.upload,
        uploadDir: uploadDir,
        onUploaded: uploaded.add,
      );

      const boundary = '----LinkSendBoundary12345';
      final encodedName = Uri.encodeComponent('../../测试 相册原图.jpg');
      final body = '--$boundary\r\n'
          'Content-Disposition: form-data; name="file"; filename="fallback.jpg"; filename*=UTF-8\'\'$encodedName\r\n'
          'Content-Type: image/jpeg\r\n\r\n'
          'JPEG_BYTES_PAYLOAD\r\n'
          '--$boundary--\r\n';

      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port/s/${server.token}/upload'));
        req.headers.set(HttpHeaders.contentTypeHeader, 'multipart/form-data; boundary=$boundary');
        req.add(utf8.encode(body));
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        final jsonText = await utf8.decodeStream(res);
        final decoded = jsonDecode(jsonText) as Map<String, dynamic>;
        expect(decoded['ok'], true);
        expect(decoded['files'], ['测试 相册原图.jpg']);
      } finally {
        client.close(force: true);
      }

      expect(uploaded.length, 1);
      expect(p.dirname(uploaded.first.path), uploadDir.path);
      expect(p.basename(uploaded.first.path), '测试 相册原图.jpg');
      expect(uploaded.first.readAsStringSync(), 'JPEG_BYTES_PAYLOAD');
    });

    test('cleans up temporary .part file when upload stream is aborted mid-transfer', () async {
      final uploadDir = Directory(p.join(tempDir.path, 'aborted_uploads'));
      final port = await server.start(
        mode: QuickShareMode.upload,
        uploadDir: uploadDir,
      );

      const boundary = '----AbortBoundary999';
      final partialPayload = '--$boundary\r\n'
          'Content-Disposition: form-data; name="file"; filename="broken_video.mp4"\r\n'
          'Content-Type: application/octet-stream\r\n\r\n'
          'PARTIAL_DATA_WITHOUT_CLOSING_BOUNDARY';

      final socket = await Socket.connect('127.0.0.1', port);
      final rawHttp = 'POST /s/${server.token}/upload HTTP/1.1\r\n'
          'Host: 127.0.0.1:$port\r\n'
          'Content-Type: multipart/form-data; boundary=$boundary\r\n'
          'Content-Length: ${partialPayload.length + 50000}\r\n'
          '\r\n'
          '$partialPayload';
      socket.add(utf8.encode(rawHttp));
      await socket.flush();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      socket.destroy();

      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (await uploadDir.exists()) {
        final leftovers = uploadDir.listSync();
        expect(leftovers.where((e) => e.path.endsWith('.part')), isEmpty);
        expect(leftovers.where((e) => p.basename(e.path) == 'broken_video.mp4'), isEmpty);
      }
    });

    test('escapes </script> breakout and HTML entities in embedded Quick Share page', () {
      final html = buildQuickShareHtml(
        mode: 'download',
        token: 'abc123token',
        files: [
          {
            'index': 0,
            'name': '</script><img src=x onerror=alert(1)>&"\'test.png',
            'size': 2048,
          },
        ],
      );

      expect(html.contains('</script><img'), isFalse);
      expect(html.contains(r'<\/script>'), isTrue);
      expect(escapeHtmlEntities('<&>"\''), '&lt;&amp;&gt;&quot;&#39;');
    });

    test('releases bound port immediately on stop() and filters virtual IPs', () async {
      final port = await server.start(mode: QuickShareMode.download);
      expect(server.isRunning, isTrue);
      await server.stop();
      expect(server.isRunning, isFalse);

      // Re-binding the exact same port must succeed immediately.
      final rebound = await HttpServer.bind(InternetAddress.anyIPv4, port);
      await rebound.close(force: true);

      final filtered = filterQuickShareIps([
        '100.64.12.3',
        '100.127.0.5',
        '198.18.0.1',
        '169.254.1.2',
        '127.0.0.1',
        '192.168.1.88',
        '10.0.0.15',
      ]);
      expect(filtered, ['192.168.1.88', '10.0.0.15']);
    });
  });
}
