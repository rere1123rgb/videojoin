// 업데이트 접속의 인증서 문제 대비.
// - 앱에 넣은 최상위 인증서 목록(kCaBundle)만으로 GitHub·드라이브에 접속된다
//   (인터넷이 없으면 건너뜀).
// - 인증서 오류가 나면 Windows 가 인증서를 받아 오게 한 뒤(curl.exe) 한 번 더 한다.
// - 그래도 안 되면 '보안 인증서를 확인하지 못했습니다' 로 실패한다.
// 시험 서버 인증서: testdata/tls (시험 전용 CA, 비밀 아님).
//
//   flutter test test/update_cert_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/ca_bundle.dart';
import 'package:videojoin/engine/updater.dart';

void main() {
  final tls = p.join(Directory.current.path, 'testdata', 'tls');
  late HttpServer server;
  late String base;
  final appBytes = utf8.encode('app zip bytes');

  setUpAll(() async {
    final ctx = SecurityContext()
      ..useCertificateChain(p.join(tls, 'server.pem'))
      ..usePrivateKey(p.join(tls, 'server.key'));
    server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
    base = 'https://localhost:${server.port}';
    server.listen((req) async {
      if (req.uri.path == '/version.json') {
        req.response.write(
          jsonEncode({
            'version': 300,
            'date': '2026.12.14',
            'note': '버그를 수정했습니다',
            'items': ['일부 PC에서 업데이트 확인이 안 되던 문제'],
            'app': {
              'url': '$base/app.zip',
              'size': appBytes.length,
              'sha256': sha256.convert(appBytes).toString(),
            },
            'ffmpeg': {
              'url': '$base/ff.zip',
              'size': 1,
              'sha256': 'a' * 64,
              'id': 'b' * 64,
            },
          }),
        );
      } else {
        req.response.add(appBytes);
      }
      await req.response.close();
    });
  });

  tearDownAll(() => server.close(force: true));

  SecurityContext withoutCa() => SecurityContext(withTrustedRoots: false);
  SecurityContext withCa() =>
      SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(p.join(tls, 'ca.pem'));

  Updater make({
    required SecurityContext Function() ctx,
    required List<String> primed,
  }) => Updater(
    url: '$base/version.json',
    build: 100,
    workDir: Directory.systemTemp.createTempSync('vj_cert'),
    installDir: Directory.systemTemp.createTempSync('vj_cert_inst'),
    securityContext: ctx,
    primeRoots: (u) async => primed.add(u),
  );

  test('인증서 오류면 Windows 인증서를 받아 오게 한 뒤 다시 해서 성공', () async {
    final primed = <String>[];
    var n = 0;
    final u = make(ctx: () => n++ == 0 ? withoutCa() : withCa(), primed: primed);
    final r = await u.check();
    expect(r.kind, UpdateCheck.available);
    expect(r.manifest!.items, ['일부 PC에서 업데이트 확인이 안 되던 문제']);
    expect(primed, ['$base/version.json']);
  });

  test('다시 해도 안 되면 인증서 이유로 실패하고 기록에 남긴다', () async {
    final primed = <String>[];
    final u = make(ctx: withoutCa, primed: primed);
    final r = await u.check();
    expect(r.kind, UpdateCheck.failed);
    expect(r.reason, kCertFailReason);
    expect(primed, hasLength(1));
    final log = File(p.join(u.workDir.path, 'update.log')).readAsStringSync();
    expect(log, contains('인증서 확인 실패'));
  });

  test('받기도 인증서 오류면 한 번 더, 그래도 안 되면 인증서 이유', () async {
    final m = (await make(ctx: withCa, primed: []).check()).manifest!;
    final primed = <String>[];
    var n = 0;
    final ok = make(ctx: () => n++ == 0 ? withoutCa() : withCa(), primed: primed);
    final f = await ok.download(m.app, 'a.zip');
    expect(f.readAsBytesSync(), appBytes);
    expect(primed, ['$base/app.zip']);

    final bad = make(ctx: withoutCa, primed: []);
    await expectLater(
      bad.download(m.app, 'b.zip'),
      throwsA(
        isA<UpdateException>().having((e) => e.message, 'message', kCertFailReason),
      ),
    );
  });

  test('앱에 넣은 목록만으로 GitHub·드라이브에 접속된다', () async {
    try {
      await InternetAddress.lookup('github.com');
    } on Object {
      markTestSkipped('인터넷 없음');
      return;
    }
    final only = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificatesBytes(utf8.encode(kCaBundle));
    for (final url in [
      'https://github.com/rere1123rgb/videojoin/releases/latest/download/version.json',
      'https://drive.google.com/',
    ]) {
      final c = HttpClient(context: only);
      try {
        final res = await (await c.getUrl(Uri.parse(url))).close();
        await res.drain<void>();
        expect(res.statusCode, 200, reason: url);
      } finally {
        c.close(force: true);
      }
    }
    // 빈 목록이면 같은 오류가 난다(위 성공이 목록 덕분이라는 확인).
    final none = HttpClient(context: SecurityContext(withTrustedRoots: false));
    try {
      await expectLater(
        none.getUrl(Uri.parse('https://github.com/')).then((r) => r.close()),
        throwsA(isA<HandshakeException>()),
      );
    } finally {
      none.close(force: true);
    }
  });
}
