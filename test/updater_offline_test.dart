// 인터넷이 안 되거나 받다가 끊길 때: 확인은 조용히 실패하고, 받기는 기다리지
// 않고 실패(또는 바로 그만)하며, 받다 만 파일이 남거나 설치되지 않는다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/updater.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('vj_upd_off_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Updater updater(String url, {Duration stall = const Duration(seconds: 2)}) =>
      Updater(
        url: url,
        build: 1,
        workDir: Directory(p.join(tmp.path, 'work')),
        installDir: Directory(p.join(tmp.path, 'install'))..createSync(),
        stallTimeout: stall,
      );

  test('이름을 찾을 수 없는 주소(인터넷 없음과 같음): failed, 빨리 끝남', () async {
    final sw = Stopwatch()..start();
    final r = await updater('https://nonexistent.invalid/version.json').check();
    expect(r.kind, UpdateCheck.failed);
    expect(sw.elapsed, lessThan(const Duration(seconds: 25)));
  });

  test('접속은 되는데 답이 없으면 20초쯤에 failed(무한히 기다리지 않음)', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final held = <Socket>[];
    server.listen(held.add); // 받기만 하고 아무 답도 안 한다
    addTearDown(() async {
      for (final s in held) {
        s.destroy();
      }
      await server.close();
    });
    final sw = Stopwatch()..start();
    final r = await updater('http://127.0.0.1:${server.port}/v.json').check();
    expect(r.kind, UpdateCheck.failed);
    expect(sw.elapsed, lessThan(const Duration(seconds: 30)));
  }, timeout: const Timeout(Duration(seconds: 60)));

  group('받다가 끊김', () {
    late ServerSocket server;
    late String url;
    final body = List<int>.generate(200000, (i) => i % 251);
    final sha = sha256.convert(body).toString();
    // 'drop': 절반 보내고 끊기, 'stall': 절반 보내고 멈춤
    var mode = 'drop';
    final held = <Socket>[];

    setUp(() async {
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      url = 'http://127.0.0.1:${server.port}/app.zip';
      server.listen((sock) {
        held.add(sock);
        sock.listen((_) {
          sock.add(utf8.encode(
            'HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\n\r\n',
          ));
          sock.add(body.sublist(0, body.length ~/ 2));
          if (mode == 'drop') sock.destroy();
        });
      });
    });
    tearDown(() async {
      for (final s in held) {
        s.destroy();
      }
      held.clear();
      await server.close();
    });

    UpdatePackage pkg() =>
        UpdatePackage(url: url, size: body.length, sha256: sha);

    void noLeftovers(Updater u) {
      expect(File(p.join(u.workDir.path, 'a.zip')).existsSync(), isFalse);
      expect(File(p.join(u.workDir.path, 'a.zip.part')).existsSync(), isFalse);
    }

    test('연결이 끊기면 실패하고 받다 만 파일을 지운다', () async {
      mode = 'drop';
      final u = updater('');
      await expectLater(u.download(pkg(), 'a.zip'), throwsA(anything));
      noLeftovers(u);
    });

    test('데이터가 멈추면 정한 시간 뒤 실패(무한히 기다리지 않음)', () async {
      mode = 'stall';
      final u = updater('');
      final sw = Stopwatch()..start();
      await expectLater(
        u.download(pkg(), 'a.zip'),
        throwsA(isA<UpdateException>()),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 10)));
      noLeftovers(u);
    });

    test('멈춘 중에 [그만 받기] 를 누르면 바로 그만', () async {
      mode = 'stall';
      final u = updater('', stall: const Duration(seconds: 60));
      var cancel = false;
      Timer(const Duration(seconds: 1), () => cancel = true);
      final sw = Stopwatch()..start();
      await expectLater(
        u.download(pkg(), 'a.zip', cancelled: () => cancel),
        throwsA(isA<UpdateCancelled>()),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      noLeftovers(u);
    });
  });
}
