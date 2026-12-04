// 메인 창의 멈춘 장면 찾기·처음·끝 자동 다듬기를 멈출 수 있어야 한다.
// - ffmpeg 가 아무 말 없이 멈춰도(응답 없는 주소) 끝난다.
// - [중지] 를 누르면 재던 ffmpeg 를 끄고 바로 끝난다.
// - 살펴보던 영상을 목록에서 빼면 멈춘다.
//
// 응답 없는 주소: 머리만 보내고 아무것도 안 보내는 작은 http 서버.
//
//   flutter test test/bulk_stop_test.dart

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/still_finder.dart';
import 'package:videojoin/state/app_state.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

VideoSpec _spec(String path) => VideoSpec(
  path: path,
  fileSize: 1,
  fileModified: DateTime(2026),
  fileCreated: DateTime(2026),
  rawWidth: 1920,
  rawHeight: 1080,
  durationSec: 60,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  late String hang;
  final open = <HttpResponse>[];

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      // 머리만 보내고 몸은 영원히 안 보낸다.
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType('video', 'mp4')
        ..contentLength = 100000000;
      await req.response.flush();
      open.add(req.response);
    });
    hang = 'http://127.0.0.1:${server.port}/v';
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    StillFinder.cache.clear();
  });

  test('ffmpeg 가 말없이 멈추면 기다리다 끈다', () async {
    final keep = StillFinder.stallTimeout;
    StillFinder.stallTimeout = const Duration(seconds: 2);
    addTearDown(() => StillFinder.stallTimeout = keep);
    final sw = Stopwatch()..start();
    final r = await StillFinder(_tools).measure(_spec('$hang/a'));
    expect(r, isEmpty);
    expect(sw.elapsed, lessThan(const Duration(seconds: 10)));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('출력이 없어도 중지하면 바로 끝난다', () async {
    var stop = false;
    Timer(const Duration(milliseconds: 800), () => stop = true);
    final sw = Stopwatch()..start();
    final r = await StillFinder(
      _tools,
    ).measure(_spec('$hang/b'), cancelled: () => stop);
    expect(r, isEmpty);
    expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
  }, timeout: const Timeout(Duration(seconds: 30)));

  group('처음·끝 자동 다듬기', () {
    late AppState s;
    setUp(() {
      s = AppState()..tools = _tools;
      s.clips.addAll([
        ClipItem(id: 'a', spec: _spec('$hang/c')),
        ClipItem(id: 'b', spec: _spec('$hang/d')),
      ]);
    });
    tearDown(() => s.dispose());

    test('[중지] 하면 멈추고 stopped 로 알린다', () async {
      final f = s.autoTrimAll();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(s.autoTrimRunning, isTrue);
      final sw = Stopwatch()..start();
      s.cancelAutoTrimAll();
      final r = await f;
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      expect(r.stopped, isTrue);
      expect(s.autoTrimRunning, isFalse);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('살펴보던 영상을 목록에서 빼면 멈춘다', () async {
      final f = s.autoTrimAll();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final sw = Stopwatch()..start();
      s.removeClip('b');
      final r = await f;
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      expect(r.stopped, isTrue);
      expect(s.autoTrimRunning, isFalse);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('다음에 다시 하면 처음부터 한다(멈춤이 남지 않는다)', () async {
      s.cancelAutoTrimAll(); // 돌고 있지 않을 때는 아무 일 없음
      s.clips
        ..clear()
        ..add(ClipItem(id: 'z', spec: _spec('C:/nowhere/z.mp4')));
      final r = await s.autoTrimAll();
      expect(r.stopped, isFalse);
    });
  });
}
