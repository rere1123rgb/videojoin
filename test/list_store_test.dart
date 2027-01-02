// 현재 목록(대기열에 올리기 전)과 대기열이 꺼졌다 켜도 편집까지 남는지.
//
//   flutter test test/list_store_test.dart

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/job_queue.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/transition_style.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/home_screen.dart';
import 'package:videojoin/ui/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late String list, queue;
  late List<String> paths;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.alexmercerind/windows_taskbar'),
          (_) async => null,
        );
    dir = Directory.systemTemp.createTempSync('vj_목록');
    list = p.join(dir.path, 'state', 'list.json');
    queue = p.join(dir.path, 'state', 'queue.json');
    paths = [
      for (final n in ['가 나.mp4', '다.mp4', '라.mp4'])
        File(p.join('testdata', 'same_a.mp4')).copySync(p.join(dir.path, n)).path,
    ];
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on Object {
      // 아직 읽는 중이면 임시 폴더에 남는다.
    }
  });

  Future<AppState> start({bool withQueue = false}) async {
    final s = AppState()..enableListStore(list);
    await s.init();
    if (withQueue) s.enableQueueStore(queue);
    return s;
  }

  List<Object> items(Iterable<ClipItem> l) => [
    for (final c in l) (c.spec.path, c.userRotation, c.edit),
  ];

  List<Object?> choices(AppState s) {
    final o = s.buildSettings()!;
    return [
      o.lossless, o.width, o.height, o.frameRate, o.videoBitrate, o.codec, //
      o.fitMode, o.smoothTransitions, o.transitionStyle, o.transitionLength,
      o.fadeEnds, o.polish.toJson().toString(), o.outputDir, o.outputName,
      s.autoNaming, s.useCustomResolution, s.useCustomFps, s.useCustomBitrate,
    ];
  }

  Future<void> fill(AppState s) async {
    await s.addPaths(paths);
    final d = s.clips.first.spec.durationSec;
    s.setClipEdit(
      s.clips[0].id,
      ClipEdit(
        keep: [TimeRange(d * .1, d * .37), TimeRange(d * .5, d * .9)],
        volume: VolumeLevel.values.last,
        brightness: BrightnessLevel.values.last,
        speed: 2.5,
        volumeAt: [Span(TimeRange(d * .1, d * .2), VolumeLevel.mute)],
        brightnessAt: [
          Span(TimeRange(d * .2, d * .3), BrightnessLevel.values.first),
        ],
        speedAt: [Span(TimeRange(d * .5, d * .6), 8.0)],
        rotationAt: [Span(TimeRange(d * .6, d * .7), 180)],
      ),
    );
    s.rotateClip(s.clips[1].id, 90);
    s.reverseOrder();
    await s.setSmoothTransitions(true);
    await s.setTransitionStyle(TransitionStyle.values.last);
    await s.setTransitionLength(TransitionLength.long);
    await s.setFadeEnds(true);
    await s.setPolish(const Polish(loudness: true, wind: true));
    s.setCodec(CodecChoice.values.last);
    s.setFitMode(FitMode.crop);
    s.setResolution(s.plan!.resolutions.last);
    s.setUseCustomBitrate(true);
    s.setCustomBitrate(7.3);
    s.setUseCustomFps(true);
    s.setCustomFps(29.97);
    await s.setAutoNaming(false);
    s.setOutputName('직접 지은 이름');
    await s.setOutputDir(dir.path);
  }

  /// 정전처럼 닫는 절차 없이 꺼진 셈 친다: 저장된 파일만 남긴다.
  Future<void> crash(AppState s) async {
    await Future<void>.delayed(const Duration(milliseconds: 900));
    final l = File(list).existsSync() ? File(list).readAsBytesSync() : null;
    final q = File(queue).existsSync() ? File(queue).readAsBytesSync() : null;
    s.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    for (final (f, b) in [(list, l), (queue, q)]) {
      if (b == null) {
        if (File(f).existsSync()) File(f).deleteSync();
      } else {
        File(f).writeAsBytesSync(b);
      }
    }
    // 설정 파일에 남은 값 덕에 통과하는 일이 없게 비운다.
    SharedPreferences.setMockInitialValues({});
  }

  // 맨 앞에 둔다: 그래픽카드 확인 결과는 한 번 재면 남는다.
  test('켜자마자 올린 작업도 저장되고, 그래픽카드를 확인한 뒤에 만든다', () async {
    final s = AppState()
      ..enableListStore(list)
      ..enableQueueStore(queue);
    final ready = s.init();
    for (var i = 0; i < 100 && !s.initialized; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(s.encoders.anyGpu, isFalse, reason: '아직 확인 중');
    await s.addPaths([paths.first]);
    s.setLossless(false);
    await s.setOutputDir(dir.path);
    await s.setAutoNaming(false);
    s.setOutputName('켜자마자');
    expect(s.enqueueCurrent(), isNull);
    expect(File(queue).existsSync(), isTrue);
    final early = s.encoders.anyGpu;
    await ready;
    if (!early) {
      expect(s.queue.single.settings.useGpu, isTrue, reason: '고른 대로 둔다');
    }
    for (var i = 0; i < 300 && !s.queue.single.isFinished; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(s.queue.single.status, QueuedStatus.done);
    await s.prepareForExit();
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('갑자기 꺼져도 순서·편집·저장 설정이 모두 살아난다', () async {
    final s = await start();
    await fill(s);
    final want = items(s.clips), wantC = choices(s);
    await crash(s);

    final a = await start();
    expect(a.pendingListCount, 3);
    expect(a.clips, isEmpty, reason: '묻기 전에는 올리지 않는다');
    a.notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(File(list).existsSync(), isTrue, reason: '대답 전에는 덮어쓰지 않는다');
    expect(await a.answerList(true), (restored: 3, missing: 0));
    expect(items(a.clips), want);
    expect(choices(a), wantC);

    // 불러온 뒤 아무것도 안 하고 또 꺼져도 남는다.
    await crash(a);
    final b = await start();
    await b.answerList(true);
    expect(items(b.clips), want);
    expect(choices(b), wantC);
    b.clearAll();
    b.flushList();
    expect(File(list).existsSync(), isFalse, reason: '비우면 다음에 묻지 않는다');
    b.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('버리면 지워지고 다시 묻지 않는다', () async {
    final s = await start();
    await s.addPaths(paths);
    await crash(s);
    final a = await start();
    await a.answerList(false);
    expect(a.clips, isEmpty);
    expect(File(list).existsSync(), isFalse);
    a.dispose();
  });

  test('깨진 파일은 없는 것으로 친다', () async {
    File(list)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{"clips": [');
    File(queue).writeAsStringSync('{"jobs": [');
    final a = await start(withQueue: true);
    expect(a.pendingListCount, 0);
    expect(a.pendingRestoreCount, 0);
    await a.addPaths([paths.first]);
    a.flushList();
    a.clearFinished();
    // 지우지 않고 옆에 남긴다.
    expect(File('$list.bak').readAsStringSync(), '{"clips": [');
    expect(File('$queue.bak').readAsStringSync(), '{"jobs": [');
    a.dispose();
  });

  for (final all in [true, false]) {
    test('원본을 ${all ? '전부' : '일부'} 못 찾아도 편집과 설정이 남고, 찾으면 돌아온다', () async {
      final s = await start();
      await fill(s);
      final want = items(s.clips), wantC = choices(s);
      await crash(s);

      final gone = all ? paths : [paths[0]];
      for (final f in gone) {
        File(f).renameSync('$f.x');
      }
      // 못 찾은 채로 두 번 껐다 켜도 잃지 않는다.
      for (var k = 0; k < 2; k++) {
        final a = await start();
        expect(await a.answerList(true), (restored: 3, missing: gone.length));
        expect(items(a.clips), want);
        expect(a.missingClipCount, gone.length);
        expect(a.blockingIssue, isNotNull);
        expect(a.enqueueCurrent(), isNotNull, reason: '빠진 채로 만들지 않는다');
        expect(await a.findClipsAgain(), gone.length);
        await crash(a);
      }

      final b = await start();
      await b.answerList(true);
      for (final f in gone) {
        File('$f.x').renameSync(f);
      }
      expect(await b.findClipsAgain(), 0);
      expect(items(b.clips), want);
      expect(choices(b), wantC);
      expect(b.blockingIssue, isNull);
      b.dispose();
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  test('못 찾던 영상을 다시 끌어다 놓으면 그 자리에서 편집까지 살아난다', () async {
    final s = await start();
    await fill(s);
    final want = items(s.clips);
    await crash(s);
    for (final f in paths) {
      File(f).renameSync('$f.x');
    }
    final a = await start();
    await a.answerList(true);
    expect(a.missingClipCount, 3);
    expect(a.plan?.warnings, isEmpty, reason: '영상마다 경고를 늘어놓지 않는다');
    for (final f in paths) {
      File('$f.x').renameSync(f);
    }
    await a.addPaths(paths);
    expect(items(a.clips), want);
    expect(a.duplicateSkipped, 0);
    expect(a.missingClipCount, 0);
    expect(a.outputName, '직접 지은 이름');
    a.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('대기열에서 [수정]으로 꺼낸 작업도 꺼졌다 켜면 목록으로 남는다', () async {
    final s = await start(withQueue: true);
    await s.addPaths([p.join('testdata', 'uhd_4k.mp4')]);
    await s.setUseGpu(false);
    s.setLossless(false);
    await s.setOutputDir(dir.path);
    await s.setAutoNaming(false);
    s.setOutputName('앞');
    expect(s.enqueueCurrent(), isNull);
    expect(File(list).existsSync(), isFalse, reason: '올린 것은 목록에 남지 않는다');
    await fill(s);
    final want = items(s.clips);
    expect(s.enqueueCurrent(), isNull);
    expect(s.queue.length, 2);
    expect(s.editQueued(s.queue[1].id), isNull);
    expect(File(list).existsSync(), isTrue, reason: '꺼내는 즉시 적는다');
    await s.prepareForExit();
    s.dispose();
    await Future<void>.delayed(const Duration(seconds: 1));

    final a = await start(withQueue: true);
    await a.answerList(true);
    expect(items(a.clips), want);
    expect(a.outputName, '직접 지은 이름');
    a.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('원본 없는 대기열 작업은 남아 있다가, 찾으면 원래 상태로 돌아온다', () async {
    final s = await start(withQueue: true);
    await fill(s);
    final want = items(s.clips);
    expect(s.enqueueCurrent(), isNull);
    await s.cancelRunning();
    for (var i = 0; i < 100 && s.queueActive; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(s.queue.single.status, QueuedStatus.skipped);
    await s.prepareForExit();
    s.dispose();
    await Future<void>.delayed(const Duration(seconds: 1));
    File(paths[1]).renameSync('${paths[1]}.x');

    for (var k = 0; k < 2; k++) {
      final a = await start(withQueue: true);
      expect(a.pendingRestoreCount, 1, reason: '$k번째');
      expect(await a.answerRestore(true), 1);
      expect(a.queue.single.status, QueuedStatus.missing);
      expect(items(a.queue.single.clips), want);
      expect(a.queueActive, isFalse);
      a.clearFinished();
      expect(a.queue.length, 1, reason: '[끝난 작업 지우기]에 지워지지 않는다');
      expect(await a.findJobAgain(a.queue.single.id), isFalse);
      await a.prepareForExit();
      a.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }

    final b = await start(withQueue: true);
    await b.answerRestore(true);
    File('${paths[1]}.x').renameSync(paths[1]);
    // 두 번 눌러도 못 찾았다고 하지 않는다.
    expect(
      await Future.wait([
        for (var i = 0; i < 2; i++) b.findJobAgain(b.queue.single.id),
      ]),
      [true, true],
    );
    expect(b.queue.single.status, QueuedStatus.skipped);
    expect(items(b.queue.single.clips), want);
    expect(b.queue.single.settings.outputName, '직접 지은 이름');
    b.removeQueued(b.queue.single.id);
    await b.prepareForExit();
    b.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('손상된 영상이 든 작업은 읽을 수 없다고 알리고, [수정]으로 빼고 만들 수 있다', () async {
    final s = await start(withQueue: true);
    await fill(s);
    expect(s.enqueueCurrent(), isNull);
    await s.cancelRunning();
    for (var i = 0; i < 100 && s.queueActive; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final want = items(s.queue.single.clips);
    await s.prepareForExit();
    s.dispose();
    await Future<void>.delayed(const Duration(seconds: 1));
    File(paths[1]).writeAsStringSync('깨진 파일');

    final a = await start(withQueue: true);
    expect(await a.answerRestore(true), 1);
    final j = a.queue.single;
    expect(j.statusLabel, '읽을 수 없음');
    expect(j.summaryLine, contains('읽을 수 없습니다'));
    expect(j.summaryLine, contains(paths[1]));
    expect(await a.findJobAgain(j.id), isFalse);
    expect(a.editQueued(a.queue.single.id), isNull);
    expect(items(a.clips), want);
    a.removeClip(a.clips.firstWhere((c) => !c.spec.ok).id);
    expect(a.blockingIssue, isNull);
    expect(a.outputName, '직접 지은 이름');
    a.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('못 찾아서 켠 직접 입력은 다음 목록까지 이어지지 않는다', () async {
    final uhd = File(
      p.join('testdata', 'uhd_4k.mp4'),
    ).copySync(p.join(dir.path, '큰 영상.mp4')).path;
    final s = await start();
    await s.addPaths([uhd, paths[0]]);
    expect(s.effectiveWidth, 3840);
    await crash(s);
    File(uhd).renameSync('$uhd.x');

    final a = await start();
    await a.answerList(true);
    expect(a.useCustomResolution, isTrue);
    expect(a.effectiveWidth, 3840, reason: '고른 크기는 지킨다');
    File('$uhd.x').renameSync(uhd);
    await a.findClipsAgain();
    expect(a.useCustomResolution, isFalse);
    expect(a.effectiveWidth, 3840);
    await crash(a);
    File(uhd).renameSync('$uhd.x');

    final b = await start();
    await b.answerList(true);
    expect(b.useCustomResolution, isTrue);
    b.clearAll();
    expect(b.useCustomResolution, isFalse);
    await b.addPaths([paths[0]]);
    expect(b.effectiveWidth, lessThan(3840));
    b.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  Future<void> settle(WidgetTester t, bool Function() ok) async {
    for (var i = 0; i < 100 && !ok(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('켜면 묻고, 못 찾은 영상은 빨간 줄과 [다시 찾기]로 보인다', (t) async {
    t.view.physicalSize = const Size(1280, 1600);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      final s = await start();
      await fill(s);
      await crash(s);
    });
    File(paths[0]).renameSync('${paths[0]}.x');

    final s = AppState()..enableListStore(list);
    await t.pumpWidget(
      MaterialApp(
        home: UiScale(factor: 1, child: HomeScreen(state: s)),
      ),
    );
    await t.runAsync(s.init);
    final ask = find.text('지난번에 하던 목록이 있습니다');
    await settle(t, () => ask.evaluate().isNotEmpty);
    expect(ask, findsOneWidget);
    await t.tap(find.text('불러오기'));
    await settle(t, () => s.clips.length == 3 && !s.loading);
    await t.pump(const Duration(seconds: 1));
    expect(ask, findsNothing);
    expect(find.textContaining('원본 없음'), findsOneWidget);
    expect(find.text('편집 내역 있음'), findsOneWidget);

    File('${paths[0]}.x').renameSync(paths[0]);
    await t.ensureVisible(find.text('다시 찾기'));
    await t.tap(find.text('다시 찾기'));
    await settle(t, () => s.missingClipCount == 0);
    await t.pump();
    expect(find.text('다시 찾기'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      s.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump(const Duration(seconds: 10));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
