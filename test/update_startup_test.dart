// 켤 때 업데이트 흐름: 설정 이어받기, 건너뛴 판, 시간 제한, 목록 맡기기·되살리기,
// 확인 중 화면 막기, 업데이트 창의 [이 버전 건너뛰기].
//
//   flutter test test/update_startup_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/clip_fx.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/updater.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/editor/parts/editor_chrome.dart';
import 'package:videojoin/ui/home_screen.dart';
import 'package:videojoin/ui/theme.dart';

const _build = 202611010000;

Map<String, Object?> _manifest(int version) => {
  'version': version,
  'date': '2026.12.01',
  'note': '버그를 수정했습니다',
  'app': {'url': 'http://x/app.zip', 'size': 10, 'sha256': 'a' * 64},
  'ffmpeg': {
    'url': 'http://x/ff.zip',
    'size': 10,
    'sha256': 'b' * 64,
    'id': 'c' * 64,
  },
};

/// 판 정보를 [delay] 뒤에 주는 로컬 서버. [hang] 이면 받기만 하고 끝내 답하지 않는다.
class _Server {
  late HttpServer server;
  int requests = 0;
  int version;
  Duration delay;
  bool hang;
  _Server({this.version = _build + 100, this.delay = Duration.zero, this.hang = false});

  String get url => 'http://127.0.0.1:${server.port}/latest.json';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requests++;
      if (hang) return;
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      try {
        req.response.write(jsonEncode(_manifest(version)));
        await req.response.close();
      } on Object {
        // 끊긴 연결.
      }
    });
  }

  Future<void> stop() => server.close(force: true);
}

Updater _updater(String url, Directory tmp) => Updater(
  url: url,
  build: _build,
  workDir: Directory(p.join(tmp.path, 'work'))..createSync(),
  installDir: Directory(p.join(tmp.path, 'install'))..createSync(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 테스트 바탕은 모든 HTTP 요청을 400 으로 막는다. 로컬 서버와 실제로 통신해야 한다.
  HttpOverrides.global = null;
  final testdata = p.join(Directory.current.path, 'testdata');
  late Directory tmp;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tmp = Directory.systemTemp.createTempSync('vj_upd_startup_');
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on Object {
      // 임시 폴더라 남아도 된다.
    }
  });

  Future<AppState> ready() async {
    final s = AppState();
    // 기록(update.log)이 사용자의 진짜 폴더에 쓰이지 않게 임시 폴더의 업데이터를 쓴다.
    final w = Directory.systemTemp.createTempSync('vj_upd_log_');
    addTearDown(() => w.deleteSync(recursive: true));
    s.updater = Updater(url: '', build: 1, workDir: w, installDir: w);
    await s.init();
    expect(s.fatalError, isNull);
    await s.setAutoNaming(false);
    await s.setUseGpu(false);
    return s;
  }

  group('설정 이어받기', () {
    test('옛 updateNoPopup 만 있으면 updateNoCheck 로 이어받는다', () async {
      SharedPreferences.setMockInitialValues({'updateNoPopup': true});
      final s = await ready();
      expect(s.updateNoCheck, isTrue);
    });

    test('아무 값도 없으면 꺼져 있다', () async {
      final s = await ready();
      expect(s.updateNoCheck, isFalse);
      expect(s.updateSkipVersion, isNull);
    });

    test('새 키 updateNoCheck 가 명시돼 있으면 옛 키보다 우선한다', () async {
      SharedPreferences.setMockInitialValues({
        'updateNoPopup': true,
        'updateNoCheck': false,
      });
      final s = await ready();
      expect(s.updateNoCheck, isFalse);
    });

    test('setUpdateNoCheck 는 새 키에 저장된다', () async {
      final s = await ready();
      await s.setUpdateNoCheck(true);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('updateNoCheck'), isTrue);
    });
  });

  group('이 버전 건너뛰기', () {
    test('건너뛴 버전은 묻지 않고, 더 새 버전이 나오면 다시 묻는다', () async {
      final srv = _Server(version: _build + 100);
      await srv.start();
      addTearDown(srv.stop);
      final s = await ready();
      s.updater = _updater(srv.url, tmp);

      expect(await s.checkForUpdate(), UpdateCheck.available);
      expect(s.updateWorthAsking, isTrue);

      await s.skipUpdateVersion(_build + 100);
      expect(s.updateAvailable, isTrue, reason: '건너뛰어도 새 버전이 있다는 사실은 그대로');
      expect(s.updateWorthAsking, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('updateSkipVersion'), _build + 100);

      // 다시 켠 것처럼 새 AppState: 저장된 값이 이어진다.
      final s2 = await ready();
      s2.updater = _updater(srv.url, tmp);
      expect(s2.updateSkipVersion, _build + 100);
      await s2.checkForUpdate();
      expect(s2.updateWorthAsking, isFalse);

      // 더 새 판
      srv.version = _build + 200;
      await s2.checkForUpdate();
      expect(s2.updateAvailable, isTrue);
      expect(s2.updateWorthAsking, isTrue);
    });

    test('새 버전이 없으면 묻지 않는다', () async {
      final srv = _Server(version: _build);
      await srv.start();
      addTearDown(srv.stop);
      final s = await ready();
      s.updater = _updater(srv.url, tmp);
      expect(await s.checkForUpdate(), UpdateCheck.none);
      expect(s.updateWorthAsking, isFalse);
    });
  });

  group('확인 시간 제한', () {
    test('답이 없으면 limit 안에 실패로 돌아온다', () async {
      final srv = _Server(hang: true);
      await srv.start();
      addTearDown(srv.stop);
      final s = await ready();
      s.updater = _updater(srv.url, tmp);

      final sw = Stopwatch()..start();
      final r = await s.checkForUpdate(limit: const Duration(seconds: 1));
      sw.stop();
      expect(r, UpdateCheck.failed);
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
      expect(sw.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 900)));
      expect(s.updateChecking, isFalse);
      expect(srv.requests, 1);
    });

    test('이미 찾은 새 버전은 다음 확인이 실패해도 남는다', () async {
      final srv = _Server(version: _build + 100);
      await srv.start();
      addTearDown(srv.stop);
      final s = await ready();
      s.updater = _updater(srv.url, tmp);
      expect(await s.checkForUpdate(), UpdateCheck.available);

      srv.hang = true;
      final r = await s.checkForUpdate(limit: const Duration(seconds: 1));
      expect(r, UpdateCheck.available);
      expect(s.updateAvailable, isTrue);
      expect(s.updateChecking, isFalse);
    });

    test('limit 안에 답하면 그대로 결과를 준다', () async {
      final srv = _Server(version: _build + 100, delay: const Duration(milliseconds: 200));
      await srv.start();
      addTearDown(srv.stop);
      final s = await ready();
      s.updater = _updater(srv.url, tmp);
      expect(
        await s.checkForUpdate(limit: const Duration(seconds: 5)),
        UpdateCheck.available,
      );
    });
  });

  group('목록 맡기기·되살리기', () {
    Future<AppState> withClips() async {
      final s = await ready();
      await s.addPaths([
        p.join(testdata, 'same_a.mp4'),
        p.join(testdata, 'same_b.mp4'),
      ]);
      expect(s.clips.length, 2);
      expect(s.clips.every((c) => c.spec.ok), isTrue);
      return s;
    }

    test('저장하고 되살리면 순서·편집·회전이 같다', () async {
      final path = p.join(tmp.path, 'sub', 'resume.vjlist');
      final s = await withClips();
      final c0 = s.clips[0];
      final d = c0.spec.durationSec;
      expect(d, greaterThan(3));
      s.setClipEdit(
        c0.id,
        ClipEdit(
          keep: [const TimeRange(0.5, 2.5)],
          volumeAt: [Span(const TimeRange(0.5, 1.5), VolumeLevel.mute)],
        ),
      );
      s.rotateClip(c0.id, 90);
      final edit = s.clips[0].edit;
      expect(edit.keep, isNotEmpty);
      expect(edit.volumeAt, isNotEmpty);
      final paths = s.clips.map((c) => c.spec.path).toList();

      await s.saveResumeList(path: path);
      expect(File(path).existsSync(), isTrue);

      final s2 = await ready();
      expect(await s2.restoreResumeList(path: path), 2);
      expect(s2.clips.map((c) => c.spec.path).toList(), paths);
      expect(s2.clips[0].edit, edit);
      expect(s2.clips[0].userRotation, 90);
      expect(s2.clips[1].edit.isDefault, isTrue);
      expect(s2.clips[1].userRotation, 0);
      expect(File(path).existsSync(), isFalse, reason: '한 번 쓰면 지운다');

      expect(await s2.restoreResumeList(path: path), 0);
    });

    test('하루 넘은 파일은 되살리지 않고 지운다', () async {
      final path = p.join(tmp.path, 'resume.vjlist');
      final s = await withClips();
      await s.saveResumeList(path: path);
      File(path).setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 1, hours: 1)),
      );
      final s2 = await ready();
      expect(await s2.restoreResumeList(path: path), 0);
      expect(s2.clips, isEmpty);
      expect(File(path).existsSync(), isFalse);
    });

    test('방금 저장한 것(하루 안)은 되살린다', () async {
      final path = p.join(tmp.path, 'resume.vjlist');
      final s = await withClips();
      await s.saveResumeList(path: path);
      File(path).setLastModifiedSync(
        DateTime.now().subtract(const Duration(hours: 23)),
      );
      final s2 = await ready();
      expect(await s2.restoreResumeList(path: path), 2);
    });

    test('이미 영상이 있으면 되살리지 않고 파일은 지운다', () async {
      final path = p.join(tmp.path, 'resume.vjlist');
      final s = await withClips();
      await s.saveResumeList(path: path);
      final s2 = await ready();
      await s2.addPaths([p.join(testdata, 'same_a.mp4')]);
      expect(await s2.restoreResumeList(path: path), 0);
      expect(s2.clips.length, 1);
      expect(File(path).existsSync(), isFalse);
    });

    test('없는 파일이면 0', () async {
      final s = await ready();
      expect(
        await s.restoreResumeList(path: p.join(tmp.path, 'none.vjlist')),
        0,
      );
    });

    test('영상이 없을 때 저장하면 있던 파일을 지운다', () async {
      final path = p.join(tmp.path, 'resume.vjlist');
      final s = await withClips();
      await s.saveResumeList(path: path);
      expect(File(path).existsSync(), isTrue);
      final empty = await ready();
      await empty.saveResumeList(path: path);
      expect(File(path).existsSync(), isFalse);
      // 파일이 없어도 오류 없이 지나간다.
      await empty.saveResumeList(path: path);
    });

    test('망가진 파일은 0 을 돌려주고 지운다', () async {
      final path = p.join(tmp.path, 'resume.vjlist');
      File(path).writeAsStringSync('not a list');
      final s = await ready();
      expect(await s.restoreResumeList(path: path), 0);
      expect(File(path).existsSync(), isFalse);
    });
  });

  group('화면', () {
    void bigView(WidgetTester t) {
      t.view.physicalSize = const Size(1920, 1080);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
    }

    Future<void> pumpFor(WidgetTester t, int ms) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (DateTime.now().isBefore(end)) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    Future<bool> pumpUntil(
      WidgetTester t,
      bool Function() cond, {
      int timeoutMs = 6000,
    }) async {
      final end = DateTime.now().add(Duration(milliseconds: timeoutMs));
      while (DateTime.now().isBefore(end)) {
        if (cond()) return true;
        await pumpFor(t, 50);
      }
      return cond();
    }

    Widget app(AppState s) => MaterialApp(
      theme: buildAppTheme(1.0),
      home: UiScale(factor: 1.0, child: HomeScreen(state: s)),
    );

    /// 화면을 먼저 띄운 뒤 초기화한다(실제 앱처럼 init 끝의 알림으로 시작 흐름이 돈다).
    Future<AppState> launch(
      WidgetTester t,
      _Server srv, {
      Map<String, Object> prefs = const {},
    }) async {
      bigView(t);
      // 작업표시줄 플러그인은 테스트에 없으므로 호출을 삼킨다.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.alexmercerind/windows_taskbar'),
            (call) async => null,
          );
      // 첫 실행 업데이트 창은 따로 시험한다(기본은 이미 본 것으로).
      SharedPreferences.setMockInitialValues({'updateIntroShown': true, ...prefs});
      final s = AppState();
      s.updater = _updater(srv.url, tmp);
      await t.pumpWidget(app(s));
      await t.runAsync(() async {
        await s.init();
        await s.setAutoNaming(false);
        await s.setUseGpu(false);
      });
      await t.pump();
      return s;
    }

    final overlay = find.text('새 버전이 있는지 확인하는 중…');
    final zoomPlus = find.descendant(
      of: find.byType(ZoomControl),
      matching: find.byIcon(Icons.add),
    );

    testWidgets('확인하는 동안 화면을 막고 끝나면 풀린다', (t) async {
      final srv = _Server(version: _build, delay: const Duration(milliseconds: 1500));
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(t, srv);

      expect(await pumpUntil(t, () => overlay.evaluate().isNotEmpty, timeoutMs: 3000), isTrue);
      expect(s.updateStartupChecking, isTrue);

      // 막혀 있는 동안 주 화면 단추가 눌리지 않는다.
      expect(zoomPlus, findsOneWidget);
      final before = s.uiScaleBoost;
      await t.tap(zoomPlus, warnIfMissed: false);
      await t.pump();
      expect(s.uiScaleBoost, before, reason: '확인 중에는 눌러도 반응이 없어야 한다');

      // 응답이 오면(새 판 없음) 사라진다.
      expect(await pumpUntil(t, () => overlay.evaluate().isEmpty), isTrue);
      expect(s.updateStartupChecking, isFalse);
      expect(s.updateCheck, UpdateCheck.none);
      expect(find.text('새 버전이 있습니다'), findsNothing);

      // 풀린 뒤에는 눌린다.
      await t.tap(zoomPlus);
      await t.pump();
      expect(s.uiScaleBoost, isNot(before));
    });

    testWidgets('답이 없으면 제한 시간 뒤 풀리고 조용히 넘어간다', (t) async {
      final srv = _Server(hang: true);
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(t, srv);
      expect(await pumpUntil(t, () => overlay.evaluate().isNotEmpty, timeoutMs: 3000), isTrue);
      // 8초 제한: 풀릴 때까지 기다린다.
      expect(await pumpUntil(t, () => overlay.evaluate().isEmpty, timeoutMs: 12000), isTrue);
      expect(s.updateStartupChecking, isFalse);
      expect(s.updateCheck, UpdateCheck.failed);
      expect(find.text('새 버전을 확인하지 못했습니다'), findsNothing, reason: '켤 때는 실패해도 창을 띄우지 않는다');
    }, timeout: const Timeout(Duration(seconds: 40)));

    testWidgets('켤 때 업데이트 체크하지 않기를 켜면 접속도 확인 화면도 없다', (t) async {
      final srv = _Server(delay: const Duration(milliseconds: 300));
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(t, srv, prefs: {'updateNoCheck': true});
      expect(s.updateNoCheck, isTrue);
      await pumpFor(t, 1500);
      expect(overlay, findsNothing);
      expect(s.updateStartupChecking, isFalse);
      expect(srv.requests, 0);
      expect(s.updateCheck, isNot(UpdateCheck.available));
    });

    testWidgets('옛 updateNoPopup 만 켜 둔 사용자도 켤 때 접속하지 않는다', (t) async {
      final srv = _Server();
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(t, srv, prefs: {'updateNoPopup': true});
      expect(s.updateNoCheck, isTrue);
      await pumpFor(t, 1000);
      expect(overlay, findsNothing);
      expect(srv.requests, 0);
    });

    testWidgets('첫 실행: 체크하지 않기여도 한 번은 확인하고, 새 버전이 없어도 업데이트 창(설정)을 띄운다', (t) async {
      final srv = _Server(version: _build);
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(
        t,
        srv,
        prefs: {'updateIntroShown': false, 'updateNoCheck': true},
      );
      expect(
        await pumpUntil(t, () => find.text('지금이 최신 버전입니다').evaluate().isNotEmpty),
        isTrue,
      );
      expect(srv.requests, 1);
      expect(find.text('켤 때 업데이트 확인하지 않기'), findsOneWidget);
      expect(s.updateIntroShown, isTrue);
      final prefs = await t.runAsync(SharedPreferences.getInstance);
      expect(prefs!.getBool('updateIntroShown'), isTrue);
      await t.tap(find.text('닫기'));
      await pumpFor(t, 300);
      expect(find.text('지금이 최신 버전입니다'), findsNothing);
    });

    testWidgets('첫 실행: 바탕화면 아이콘 질문은 업데이트 창을 닫은 뒤에 뜬다', (t) async {
      final srv = _Server(version: _build + 100);
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(t, srv, prefs: {'updateIntroShown': false});
      s.needAskDesktopShortcut = true;
      s.notifyListeners();
      expect(
        await pumpUntil(t, () => find.text('새 버전이 있습니다').evaluate().isNotEmpty),
        isTrue,
      );
      await pumpFor(t, 800);
      expect(find.text('바탕화면에 아이콘을 만들까요?'), findsNothing,
          reason: '업데이트 창이 떠 있는 동안에는 묻지 않는다');
      await t.tap(find.text('다음에'));
      final shown = await pumpUntil(
        t,
        () => find.text('바탕화면에 아이콘을 만들까요?').evaluate().isNotEmpty,
      );
      expect(shown, isTrue);
      await pumpFor(t, 500); // 업데이트 창이 닫히는 움직임이 끝나게
      expect(find.text('새 버전이 있습니다'), findsNothing);
    });

    testWidgets('컴퓨터를 끄느라 보지 못한 알림은 업데이트 확인이 끝난 뒤 한 번 뜬다', (t) async {
      final srv = _Server(version: _build);
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(
        t,
        srv,
        prefs: {
          'unseenNotices': ['가족 모임.mp4\n끝까지 읽지 못한 영상이 있습니다'],
        },
      );
      final title = find.text('지난번에 만든 영상을 확인해 주세요');
      expect(await pumpUntil(t, () => title.evaluate().isNotEmpty), isTrue);
      expect(overlay, findsNothing);
      // 낱말이 잘리지 않게 넣은 보이지 않는 글자(U+2060)는 빼고 견준다.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Text &&
              (w.data ?? '').replaceAll('\u2060', '').startsWith('가족 모임.mp4'),
        ),
        findsOneWidget,
      );
      await t.tap(find.text('확인'));
      expect(await pumpUntil(t, () => title.evaluate().isEmpty), isTrue);
      expect(s.unseenNotices, isEmpty);
      await pumpFor(t, 600);
      expect(title, findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('unseenNotices'), isNull);
    });

    testWidgets('켤 때 새 버전이 있으면 창에 [이 버전 건너뛰기] 가 있고 누르면 닫히고 저장된다', (t) async {
      final srv = _Server(version: _build + 100);
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(t, srv);

      expect(await pumpUntil(t, () => find.text('새 버전이 있습니다').evaluate().isNotEmpty), isTrue);
      expect(overlay, findsNothing);
      expect(find.text('이 버전 건너뛰기'), findsOneWidget);
      expect(find.text('다음에'), findsOneWidget);
      expect(find.text('지금 업데이트'), findsOneWidget);
      expect(find.text('켤 때 업데이트 확인하지 않기'), findsOneWidget);
      expect(find.text('자동으로 업데이트하기'), findsOneWidget);
      expect(find.text('알림 띄우지 않기'), findsNothing);

      await t.tap(find.text('이 버전 건너뛰기'));
      await pumpFor(t, 300);
      expect(find.text('새 버전이 있습니다'), findsNothing);
      expect(s.updateSkipVersion, _build + 100);
      expect(s.updateWorthAsking, isFalse);
      expect(s.updateAvailable, isTrue);
      final prefs = await t.runAsync(SharedPreferences.getInstance);
      expect(prefs!.getInt('updateSkipVersion'), _build + 100);
    });

    testWidgets('건너뛴 버전이면 켤 때 창이 뜨지 않는다', (t) async {
      final srv = _Server(version: _build + 100);
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      final s = await launch(
        t,
        srv,
        prefs: {'updateSkipVersion': _build + 100},
      );
      expect(await pumpUntil(t, () => srv.requests > 0, timeoutMs: 3000), isTrue);
      expect(await pumpUntil(t, () => s.updateCheck == UpdateCheck.available), isTrue);
      await pumpFor(t, 800);
      expect(find.text('새 버전이 있습니다'), findsNothing);
      expect(overlay, findsNothing);
    });

    testWidgets('버전 옆 [업데이트] 버튼으로 연 창에는 [이 버전 건너뛰기] 가 없다', (t) async {
      final srv = _Server(version: _build + 100);
      await t.runAsync(srv.start);
      addTearDown(() => t.runAsync(srv.stop));
      await launch(t, srv, prefs: {'updateNoCheck': true});
      await pumpFor(t, 300);

      final btn = find.text('업데이트');
      expect(btn, findsOneWidget);
      await t.tap(btn);
      expect(await pumpUntil(t, () => find.text('새 버전이 있습니다').evaluate().isNotEmpty), isTrue);
      expect(find.text('이 버전 건너뛰기'), findsNothing);
      expect(find.text('다음에'), findsOneWidget);
      expect(find.text('켤 때 업데이트 확인하지 않기'), findsOneWidget);
      expect(find.text('알림 띄우지 않기'), findsNothing);
    });
  });
}
