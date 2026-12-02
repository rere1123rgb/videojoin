// 더 다듬기 설정 칸과 "모든 영상에서" 줄 검증.
//
//   flutter test test/polish_ui_test.dart

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/still_finder.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/editor/clip_editor_dialog.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/widgets/bulk_actions.dart';
import 'package:videojoin/ui/widgets/clip_list.dart';
import 'package:videojoin/ui/widgets/settings_panel.dart';

VideoSpec _spec(String path) => VideoSpec(
  path: path,
  fileSize: 1000000,
  fileModified: DateTime(2024, 1, 1),
  fileCreated: DateTime(2024, 1, 1),
  rawWidth: 1920,
  rawHeight: 1080,
  durationSec: 90,
  videoCodec: 'h264',
  pixFmt: 'yuv420p',
  hasAudio: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final testdata = p.join(Directory.current.path, 'testdata');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    StillFinder.cache.clear();
  });

  Future<AppState> ready() async {
    final s = AppState();
    await s.init();
    expect(s.fatalError, isNull);
    await s.setAutoNaming(false);
    await s.setUseGpu(false);
    await s.addPaths([
      p.join(testdata, 'same_a.mp4'),
      p.join(testdata, 'same_b.mp4'),
    ]);
    return s;
  }

  Widget host(AppState s, Widget Function() child) => MaterialApp(
    theme: buildAppTheme(1.0),
    home: UiScale(
      factor: 1.0,
      child: Scaffold(
        body: ListenableBuilder(
          listenable: s,
          builder: (_, _) => SingleChildScrollView(child: child()),
        ),
      ),
    ),
  );

  void bigView(WidgetTester t) {
    t.view.physicalSize = const Size(1200, 1600);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
  }

  group('더 다듬기 칸', () {
    testWidgets('접고 펴기가 저장된다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async => s = await ready());
      await tester.pumpWidget(host(s, () => SettingsPanel(state: s)));
      expect(find.text('소리 크기 맞추기'), findsOneWidget);
      expect(find.text('필요할 때만 켜세요'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('polish-header')));
      await tester.pump();
      expect(s.polishOpen, isFalse);
      expect(find.text('소리 크기 맞추기'), findsNothing);

      await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('polishOpen'), isFalse);
        final again = AppState();
        await again.init();
        expect(again.polishOpen, isFalse);
        again.dispose();
      });

      await tester.tap(find.byKey(const ValueKey('polish-header')));
      await tester.pump();
      expect(s.polishOpen, isTrue);
      expect(find.text('흔들림 줄이기'), findsOneWidget);
      s.dispose();
    });

    testWidgets('체크하면 setPolish 가 불리고 무손실이 꺼진다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async => s = await ready());
      expect(s.useLossless, isTrue);
      await tester.pumpWidget(host(s, () => SettingsPanel(state: s)));
      expect(find.text('더 다듬기를 켜면 다시 만들어야 합니다.'), findsNothing);

      await tester.tap(find.text('바람 소리 줄이기'));
      await tester.pump();
      expect(s.polish, const Polish(wind: true));
      expect(s.useLossless, isFalse);
      expect(s.plan!.losslessBlockedReason, '더 다듬기를 켜면 다시 만들어야 합니다.');
      expect(find.text('더 다듬기를 켜면 다시 만들어야 합니다.'), findsOneWidget);

      await tester.tap(find.text('바람 소리 줄이기'));
      await tester.pump();
      expect(s.polish.any, isFalse);
      expect(s.plan!.losslessPossible, isTrue);
      await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('polishWind'), isFalse);
      });
      s.dispose();
    });

    testWidgets('접으면 켠 것이 제목 옆에 요약으로 보인다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async => s = await ready());
      await s.setPolish(const Polish(loudness: true, stabilize: true));
      await tester.pumpWidget(host(s, () => SettingsPanel(state: s)));
      expect(find.text('소리 크기 · 흔들림 켬'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('polish-header')));
      await tester.pump();
      expect(find.text('소리 크기 · 흔들림 켬'), findsOneWidget);
      expect(find.text('바람 소리 줄이기'), findsNothing);
      s.dispose();
    });
  });

  group('모든 영상에서', () {
    List<StillSample> still(double len) => [
      for (var t = 0.0; t <= len; t += 5) StillSample(t, 0.2, 120),
    ];

    testWidgets('멈춘 장면 결과 창: 미리 채운 캐시만으로 개수를 보여 주고 열기가 편집 창을 연다', (tester) async {
      bigView(tester);
      // ffmpeg 를 쓰지 않도록 없는 파일·없는 실행 파일로 꾸민다.
      final s = AppState()
        ..tools = const FFTools(
          ffmpegPath: 'C:/nowhere/ffmpeg.exe',
          ffprobePath: 'C:/nowhere/ffprobe.exe',
        );
      s.clips.addAll([
        ClipItem(id: 'a', spec: _spec('C:/v/a.mp4')),
        ClipItem(id: 'b', spec: _spec('C:/v/b.mp4')),
      ]);
      // 첫째: 60초 멈춤 → 1곳. 둘째: 계속 움직임 → 없음.
      StillFinder.cache[StillFinder.keyOf(s.clips[0].spec)] = still(60);
      StillFinder.cache[StillFinder.keyOf(s.clips[1].spec)] = [
        for (var t = 0.0; t <= 60; t += 5) StillSample(t, 30, 120),
      ];
      await tester.pumpWidget(host(s, () => ClipList(state: s)));
      expect(find.text('모든 영상에서: '), findsOneWidget);

      await tester.tap(find.text('멈춘 장면 찾기'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('멈춘 장면 찾기 결과'), findsOneWidget);
      expect(find.text('멈춘 장면 1곳 (합계 1:00)'), findsOneWidget);
      expect(find.text('없음'), findsOneWidget);
      expect(find.text('열기'), findsOneWidget);

      await tester.tap(find.text('열기'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('멈춘 장면 찾기 결과'), findsNothing);
      expect(find.byType(ClipEditorDialog), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 100));
      s.dispose();
    });

    testWidgets('영상이 없으면 줄이 보이지 않는다', (tester) async {
      bigView(tester);
      final s = AppState();
      await tester.pumpWidget(host(s, () => BulkActionsRow(state: s)));
      expect(find.text('멈춘 장면 찾기'), findsNothing);
      s.dispose();
    });
  });
}
