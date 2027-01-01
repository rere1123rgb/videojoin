// 업데이트: 판 정보 읽기, 받기·검증(로컬 HTTP 서버), 실제 설치·되돌리기.
// 설치 시험은 가짜 프로그램(csc 로 만든 작은 exe)을 실제로 덮어쓰고 다시
// 켜 본다(관리자 권한 없이 쓸 수 있는 임시 폴더라 확인 창은 뜨지 않는다).
//
//   flutter test test/updater_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/release_history.dart';
import 'package:videojoin/engine/updater.dart';

String _sha(List<int> b) => sha256.convert(b).toString();

Map<String, Object?> _manifest({
  int version = 202612011200,
  String note = '버그를 수정했습니다',
  String appUrl = 'http://x/app.zip',
  int appSize = 10,
  String appSha = '',
  String ffUrl = 'http://x/ff.zip',
  int ffSize = 10,
  String ffSha = '',
  String ffId = '',
}) =>
    {
      'version': version,
      'date': '2026.12.01',
      'note': note,
      'app': {
        'url': appUrl,
        'size': appSize,
        'sha256': appSha.isEmpty ? 'a' * 64 : appSha,
      },
      'ffmpeg': {
        'url': ffUrl,
        'size': ffSize,
        'sha256': ffSha.isEmpty ? 'b' * 64 : ffSha,
        'id': ffId.isEmpty ? 'c' * 64 : ffId,
      },
    };

Future<void> _zipDir(String dir, String zip) async {
  final r = await Process.run('powershell.exe', [
    '-NoProfile',
    '-Command',
    'Add-Type -AssemblyName System.IO.Compression.FileSystem; '
        "[IO.Compression.ZipFile]::CreateFromDirectory('$dir', '$zip')",
  ]);
  expect(r.exitCode, 0, reason: '${r.stderr}');
}

/// 실행되면 이름과 인자를 VJ_FAKE_LOG 에 적고 [code] 로 끝나는 가짜 프로그램.
Future<void> _fakeExe(String out, String name, int code) async {
  final src = File('$out.cs')
    ..writeAsStringSync('''
using System; using System.IO;
class P { static int Main(string[] a) {
  File.AppendAllText(Environment.GetEnvironmentVariable("VJ_FAKE_LOG"),
    "$name " + string.Join(" ", a) + "\\n");
  return $code; } }
''');
  final r = await Process.run(
    r'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe',
    ['/nologo', '/out:$out', src.path],
  );
  expect(r.exitCode, 0, reason: '${r.stdout}');
}

void main() {
  group('판 정보', () {
    test('읽기와 새 버전 판단', () {
      final m = UpdateManifest.parse(jsonEncode(_manifest()))!;
      expect(m.version, 202612011200);
      expect(m.isNewerThan(202611281000), isTrue);
      expect(m.isNewerThan(202612011200), isFalse);
      expect(m.isNewerThan(0), isFalse, reason: '개발용 빌드는 업데이트하지 않는다');
    });

    test('정해진 문구가 아니면 첫 문구로', () {
      final m = UpdateManifest.parse(jsonEncode(_manifest(note: '아무거나')))!;
      expect(m.note, UpdateManifest.notes.first);
    });

    test('배포 도구의 알림 문구를 앱이 모두 안다', () {
      final tool = File('tool/pack_update.ps1').readAsStringSync();
      final block = RegExp(r'\$notes = @\{(.*?)\n\}', dotAll: true)
          .firstMatch(tool)!
          .group(1)!;
      final notes = [
        for (final m in RegExp(r"= '([^']+)'").allMatches(block)) m.group(1)!,
      ];
      expect(notes, hasLength(6));
      expect(UpdateManifest.notes.toSet(), notes.toSet());
      for (final n in notes) {
        expect(UpdateManifest.parse(jsonEncode(_manifest(note: n)))!.note, n);
      }
    });

    test('업데이트 내역은 최근 것부터이고 정해진 문구만 쓴다', () {
      final dates = [for (final r in kReleaseHistory) r.date];
      expect(dates, [...dates]..sort((a, b) => b.compareTo(a)));
      for (final r in kReleaseHistory) {
        expect(UpdateManifest.notes, contains(r.note));
      }
    });

    test('빠진 값·이상한 값은 받지 않는다', () {
      expect(UpdateManifest.parse('not json'), isNull);
      final bad = _manifest()..remove('app');
      expect(UpdateManifest.parse(jsonEncode(bad)), isNull);
      expect(UpdateManifest.parse(jsonEncode(_manifest(appSha: 'abc'))),
          isNull);
    });
  });

  group('받기·검증 (로컬 서버)', () {
    late HttpServer server;
    late Directory tmp;
    final files = <String, List<int>>{};
    late String base;

    setUpAll(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((req) {
        final body = files[req.uri.path];
        if (body == null) {
          req.response.statusCode = 404;
        } else {
          req.response.add(body);
        }
        req.response.close();
      });
    });
    tearDownAll(() => server.close(force: true));
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('vj_upd_');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    Updater updater(int build) => Updater(
          url: '$base/version.json',
          build: build,
          workDir: Directory(p.join(tmp.path, 'work')),
          installDir: Directory(p.join(tmp.path, 'install'))..createSync(),
        );

    test('새 버전 확인 → 받기 → 같은 ffmpeg 면 받지 않음', () async {
      final app = utf8.encode('app-package' * 1000);
      final ff = utf8.encode('ffmpeg-package' * 1000);
      final ffExe = utf8.encode('ffmpeg-exe');
      files['/app.zip'] = app;
      files['/ff.zip'] = ff;
      files['/version.json'] = utf8.encode(jsonEncode(_manifest(
        appUrl: '$base/app.zip',
        appSize: app.length,
        appSha: _sha(app),
        ffUrl: '$base/ff.zip',
        ffSize: ff.length,
        ffSha: _sha(ff),
        ffId: _sha(ffExe),
      )));

      final u = updater(202611281000);
      final r = await u.check();
      expect(r.kind, UpdateCheck.available);
      final m = r.manifest!;

      // 설치된 ffmpeg 가 없으면 받아야 하고, 같으면 받지 않는다.
      expect(await u.needsFfmpeg(m), isTrue);
      File(p.join(u.installDir.path, 'ffmpeg.exe')).writeAsBytesSync(ffExe);
      File(p.join(u.installDir.path, 'ffprobe.exe')).writeAsStringSync('x');
      expect(await u.needsFfmpeg(m), isFalse);
      File(p.join(u.installDir.path, 'ffmpeg.exe')).writeAsStringSync('old');
      expect(await u.needsFfmpeg(m), isTrue);

      var last = 0;
      final f = await u.download(m.app, 'a.zip', onProgress: (n) => last = n);
      expect(f.readAsBytesSync(), app);
      expect(last, app.length);

      expect((await updater(202612011200).check()).kind, UpdateCheck.none);
    });

    test('SHA 가 다르면 받은 파일을 버린다', () async {
      final app = utf8.encode('tampered' * 100);
      files['/app.zip'] = app;
      final u = updater(1);
      final pkg = UpdatePackage(
          url: '$base/app.zip', size: app.length, sha256: 'd' * 64);
      await expectLater(u.download(pkg, 'a.zip'),
          throwsA(isA<UpdateException>()));
      expect(File(p.join(u.workDir.path, 'a.zip')).existsSync(), isFalse);
      expect(File(p.join(u.workDir.path, 'a.zip.part')).existsSync(), isFalse);
    });

    test('인터넷이 안 되면 failed, 주소가 없으면 disabled', () async {
      final u = Updater(
        url: 'http://127.0.0.1:1/none.json',
        build: 1,
        workDir: Directory(p.join(tmp.path, 'w')),
        installDir: tmp,
      );
      expect((await u.check()).kind, UpdateCheck.failed);
      final off = Updater(
          url: '', build: 1, workDir: tmp, installDir: tmp);
      expect((await off.check()).kind, UpdateCheck.disabled);
    });
  });

  group('실제 설치·되돌리기', () {
    late Directory tmp;
    late File runLog;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('vj_inst_');
      runLog = File(p.join(tmp.path, 'run.log'));
    });
    tearDown(() {
      if (Platform.environment['VJ_KEEP'] == '1') {
        // ignore: avoid_print
        print('kept ${tmp.path}');
        return;
      }
      try {
        tmp.deleteSync(recursive: true);
      } on Object {
        // 시험 폴더는 남아도 된다.
      }
    });

    /// 설치 폴더(옛 판 A)와 새 판 zip 을 만들고 도우미를 띄운 뒤, 다시 켜진
    /// 프로그램이 기록을 남길 때까지 기다린다.
    Future<(Directory, List<String>)> run({
      required int newExitCode,
      bool corrupt = false,
    }) async {
      final install = Directory(p.join(tmp.path, '설치 폴더'))..createSync();
      await _fakeExe(p.join(install.path, 'videojoin.exe'), 'A', 0);
      File(p.join(install.path, 'data.txt')).writeAsStringSync('old');
      File(p.join(install.path, 'ffmpeg.exe')).writeAsStringSync('ff');

      final pkg = Directory(p.join(tmp.path, 'pkg'))..createSync();
      await _fakeExe(p.join(pkg.path, 'videojoin.exe'), 'B', newExitCode);
      File(p.join(pkg.path, 'data.txt')).writeAsStringSync('new');
      File(p.join(pkg.path, '바로가기 만들기.bat')).writeAsStringSync('rem');
      for (final f in pkg.listSync()) {
        if (f.path.endsWith('.cs')) f.deleteSync();
      }
      final zip = File(p.join(tmp.path, 'app.zip'));
      if (corrupt) {
        zip.writeAsStringSync('not a zip');
      } else {
        await _zipDir(pkg.path, zip.path);
      }

      // 이미 끝난 프로세스 번호(도우미가 기다리지 않게).
      final gone = await Process.start('cmd', ['/c', 'exit']);
      await gone.exitCode;

      final u = Updater(
        url: 'x',
        build: 1,
        workDir: Directory(p.join(tmp.path, 'work')),
        installDir: install,
      );
      // 다시 켜진 가짜 프로그램이 적을 곳(도우미에게 환경 변수로 넘어간다).
      await u.launchInstaller(
        appZip: zip,
        waitPid: gone.pid,
        exePath: p.join(install.path, 'videojoin.exe'),
        environment: {'VJ_FAKE_LOG': runLog.path},
      );
      final lines = <String>[];
      for (var i = 0; i < 120; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (runLog.existsSync()) {
          lines
            ..clear()
            ..addAll(runLog.readAsLinesSync().where((l) => l.isNotEmpty));
          final done = lines.any((l) => l.contains('--update-failed')) ||
              (newExitCode == 0 && lines.any((l) => l.contains('--updated')));
          if (done) break;
        }
      }
      // 되돌리기까지 마칠 시간을 조금 더 준다.
      await Future<void>.delayed(const Duration(seconds: 2));
      return (install, lines);
    }

    test('정상: 새 버전으로 바뀌고 --updated 로 다시 켜진다', () async {
      final (install, lines) = await run(newExitCode: 0);
      expect(lines, contains('B --updated'));
      expect(File(p.join(install.path, 'data.txt')).readAsStringSync(), 'new');
      expect(File(p.join(install.path, '바로가기 만들기.bat')).existsSync(),
          isTrue, reason: '한글 파일 이름');
      expect(File(p.join(install.path, 'ffmpeg.exe')).readAsStringSync(), 'ff',
          reason: 'ffmpeg 묶음이 없으면 그대로');
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('새 버전이 켜지자마자 죽으면 이전 버전으로 되돌린다', () async {
      final (install, lines) = await run(newExitCode: 3);
      expect(lines.first, 'B --updated');
      expect(lines.last, 'A --update-failed');
      expect(File(p.join(install.path, 'data.txt')).readAsStringSync(), 'old');
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('zip 이 깨졌으면 설치하지 않고 이전 버전을 켠다', () async {
      final (install, lines) = await run(newExitCode: 0, corrupt: true);
      expect(lines, ['A --update-failed']);
      expect(File(p.join(install.path, 'data.txt')).readAsStringSync(), 'old');
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
