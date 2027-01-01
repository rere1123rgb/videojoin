// 편집 창의 구간 효과(소리·밝기·속도·회전) 컨트롤러와 화면.
//
//   flutter test test/editor_fx_test.dart

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/frame_grabber.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/still_finder.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/editor/editor_controller.dart';
import 'package:videojoin/ui/editor/editor_fx_actions.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/widgets/clip_editor.dart';

VideoSpec _spec(double dur) => VideoSpec(
  path: r'C:\nowhere\a.mp4',
  fileSize: 1,
  fileModified: DateTime(2026),
  fileCreated: DateTime(2026),
  rawWidth: 1920,
  rawHeight: 1080,
  durationSec: dur,
  hasAudio: true,
);

void main() {
  group('컨트롤러', () {
    late AppState state;
    late ClipEditorController c;

    ClipEditorController make(double dur, {ClipEdit edit = ClipEdit.none}) {
      SharedPreferences.setMockInitialValues({});
      state = AppState();
      final clip = ClipItem(id: 'x', spec: _spec(dur), edit: edit);
      state.clips.add(clip);
      final grabber = FrameGrabber(
        const FFTools(ffmpegPath: r'C:\nowhere\ffmpeg.exe', ffprobePath: ''),
      );
      return ClipEditorController(
        state: state,
        clip: clip,
        grabber: grabber,
        createPlayer: false,
        loadAudio: false,
      );
    }

    void select(double a, double b) {
      c.selA = a;
      c.selB = b;
    }

    setUp(() => c = make(100));
    tearDown(() {
      c.dispose();
      state.dispose();
    });

    test('구간을 안 고르면 영상 전체 값이 바뀐다', () {
      expect(c.fxTargets, isNull);
      expect(c.fxBlocked, isFalse);
      c.setVolume(VolumeLevel.mute);
      c.setBrightness(BrightnessLevel.brightest);
      c.setFxSpeed(4);
      expect(c.fx.volume, VolumeLevel.mute);
      expect(c.fx.brightness, BrightnessLevel.brightest);
      expect(c.fx.speed, 4);
      expect(c.fx.volumeAt, isEmpty);
      expect(c.fx.speedAt, isEmpty);
      expect(c.shownVolume, VolumeLevel.mute);
      expect(c.shownSpeed, 4);
      expect(c.isEdited, isTrue);
    });

    test('구간을 영상 전체 값으로 되돌리면 구간 효과(띠 글자)가 사라진다', () {
      select(10, 20);
      c.setFxSpeed(4);
      c.setBrightness(BrightnessLevel.brightest);
      expect(c.fxLabels, isNotEmpty);
      c.setFxSpeed(1);
      expect(c.fx.speedAt, isEmpty);
      c.setBrightness(BrightnessLevel.normal);
      expect(c.fx.brightnessAt, isEmpty);
      expect(c.fxLabels, isEmpty);
      // 회전도 한 바퀴 돌아오면 사라진다.
      for (var i = 0; i < 4; i++) {
        c.rotateBy(90);
      }
      expect(c.fx.rotationAt, isEmpty);
      // 영상 전체를 구간과 같은 값으로 바꾸면 겹친 구간 효과도 없어진다.
      c.setVolume(VolumeLevel.mute);
      expect(c.fx.volumeAt, hasLength(1));
      c.selA = c.selB = null;
      c.setVolume(VolumeLevel.mute);
      expect(c.fx.volumeAt, isEmpty);
      expect(c.fx.volume, VolumeLevel.mute);
    });

    test('속도는 0.25 ~ 100 으로 맞춘다', () {
      c.setFxSpeed(500);
      expect(c.fx.speed, kMaxSpeed);
      c.setFxSpeed(0.01);
      expect(c.fx.speed, kMinSpeed);
    });

    test('같은 값을 또 걸면 되돌리기 칸이 늘지 않는다', () {
      c.setVolume(VolumeLevel.normal);
      expect(c.canUndo, isFalse);
    });

    test('구간을 고르면 그 구간에만 걸린다', () {
      select(20, 40);
      expect(c.fxTargets, const [TimeRange(20, 40)]);
      c.setVolume(VolumeLevel.mute);
      c.setFxSpeed(4);
      c.setBrightness(BrightnessLevel.darker);
      expect(c.fx.volume, VolumeLevel.normal, reason: '전체 값은 그대로');
      expect(c.fx.speed, 1.0);
      expect(c.fx.volumeAt.map((s) => s.range), const [TimeRange(20, 40)]);
      expect(c.fx.volumeAt.single.value, VolumeLevel.mute);
      expect(c.fx.speedAt.single.value, 4);
      expect(c.fx.brightnessAt.single.value, BrightnessLevel.darker);
      expect(c.fxAt(30).volume, VolumeLevel.mute);
      expect(c.fxAt(30).speed, 4);
      expect(c.fxAt(10).volume, VolumeLevel.normal);
      expect(c.fxAt(10).speed, 1.0);
    });

    test('구간 효과만 걸어도 편집한 것으로 본다', () {
      select(20, 40);
      c.setVolume(VolumeLevel.mute);
      expect(c.isEdited, isTrue);
      expect(c.currentEdit.volumeAt.length, 1);
      expect(c.currentEdit.isDefault, isFalse);
    });

    test('currentEdit 에 구간 효과와 속도가 들어 있다', () {
      c.setFxSpeed(2);
      select(10, 20);
      c.setFxSpeed(8);
      final e = c.currentEdit;
      expect(e.speed, 2);
      expect(e.speedAt.single.range, const TimeRange(10, 20));
      expect(e.speedAt.single.value, 8);
      expect(e.keep, isEmpty);
    });

    test('빠진 구간을 걸친 선택은 남은 곳 둘로만 걸린다', () {
      select(40, 45);
      c.applySelection(false); // 40~45 뺌
      select(30, 60);
      final t = c.fxTargets!;
      expect(t, const [TimeRange(30, 40), TimeRange(45, 60)]);
      c.setVolume(VolumeLevel.mute);
      expect(c.fx.volumeAt.map((s) => s.range), const [
        TimeRange(30, 40),
        TimeRange(45, 60),
      ]);
      expect(c.fxAt(42).volume, VolumeLevel.normal);
    });

    test('고른 구간이 전부 빠진 곳이면 막히고 아무것도 안 바뀐다', () {
      select(40, 60);
      c.applySelection(false);
      select(45, 55);
      expect(c.fxTargets, isEmpty);
      expect(c.fxBlocked, isTrue);
      expect(c.shownVolume, isNull);
      expect(c.shownSpeed, isNull);
      final undoBefore = c.canUndo;
      final before = c.fx;
      c.setVolume(VolumeLevel.mute);
      c.setBrightness(BrightnessLevel.brightest);
      c.setFxSpeed(4);
      c.rotateBy(90);
      expect(identical(c.fx, before), isTrue);
      expect(c.rotation, 0);
      expect(c.canUndo, undoBefore);
      expect(c.fx.volumeAt, isEmpty);
      expect(c.fx.speedAt, isEmpty);
      expect(c.fx.rotationAt, isEmpty);
    });

    test('shown* 은 섞여 있으면 null, 한 값이면 그 값', () {
      select(10, 20);
      c.setVolume(VolumeLevel.mute);
      // 10~20 만 보면 한 값
      expect(c.shownVolume, VolumeLevel.mute);
      // 0~30 은 안 바뀐 곳과 섞임
      select(0, 30);
      expect(c.shownVolume, isNull);
      // 영상 전체를 고르지 않으면 전체 값
      c.clearSelection();
      expect(c.shownVolume, VolumeLevel.normal);
      // 다른 항목은 섞이지 않음
      select(0, 30);
      expect(c.shownBrightness, BrightnessLevel.normal);
      expect(c.shownSpeed, 1.0);
      expect(c.shownRotation, 0);
    });

    test('rotateBy: 전체는 더하고 360 에서 돌아온다', () {
      c.rotateBy(90);
      expect(c.rotation, 90);
      c.rotateBy(270);
      expect(c.rotation, 0);
      c.rotateBy(270);
      expect(c.rotation, 270);
      expect(c.shownRotation, 270);
    });

    test('rotateBy: 구간 안 회전이 섞여 있으면 각자 돌린다', () {
      select(10, 20);
      c.rotateBy(90); // 10~20 = 90
      select(10, 30);
      expect(c.shownRotation, isNull, reason: '10~20 은 90, 20~30 은 0');
      c.rotateBy(90);
      expect(c.fxAt(15).rotation, 180);
      expect(c.fxAt(25).rotation, 90);
      expect(c.fxAt(5).rotation, 0);
      expect(c.rotation, 0, reason: '영상 전체 회전은 그대로');
    });

    test('clearSelectionFx 는 고른 구간 효과만 지운다', () {
      select(10, 20);
      c.setVolume(VolumeLevel.mute);
      select(50, 60);
      c.setVolume(VolumeLevel.high);
      select(5, 25);
      expect(c.selHasFx, isTrue);
      c.clearSelectionFx();
      expect(c.fxAt(15).volume, VolumeLevel.normal);
      expect(c.fxAt(55).volume, VolumeLevel.high);
      expect(c.selHasFx, isFalse);
      // 효과 없는 곳에서는 되돌리기 칸이 늘지 않는다
      final u = c.canUndo;
      c.clearSelectionFx();
      expect(c.canUndo, u);
    });

    test('되돌리기는 효과와 회전을 되살린다', () {
      c.rotateBy(90);
      select(10, 20);
      c.setVolume(VolumeLevel.mute);
      c.setFxSpeed(4);
      expect(c.fx.volumeAt, isNotEmpty);
      c.undo();
      expect(c.fx.speedAt, isEmpty);
      expect(c.fx.volumeAt, isNotEmpty);
      c.undo();
      expect(c.fx.volumeAt, isEmpty);
      expect(c.rotation, 90);
      c.undo();
      expect(c.rotation, 0);
      expect(c.isEdited, isFalse);
    });

    test('구간 회전도 되돌린다', () {
      select(10, 20);
      c.rotateBy(180);
      expect(c.fxAt(15).rotation, 180);
      c.undo();
      expect(c.fxAt(15).rotation, 0);
      expect(c.fx.rotationAt, isEmpty);
    });

    test('resetAll 은 효과·회전·자르기를 모두 지운다(되돌리기는 가능)', () {
      select(10, 20);
      c.setVolume(VolumeLevel.mute);
      c.setFxSpeed(4);
      c.rotateBy(90);
      c.applySelection(false);
      c.resetAll();
      expect(c.isEdited, isFalse);
      expect(c.fx.isDefault, isTrue);
      expect(c.rotation, 0);
      expect(c.currentEdit.isDefault, isTrue);
      expect(c.sel, isNull);
      c.undo();
      expect(c.isEdited, isTrue);
    });

    test('outputLength: 10초 영상의 2~6초를 4배 → 7초', () {
      c.dispose();
      state.dispose();
      c = make(10);
      expect(c.outputLength, closeTo(10, 1e-9));
      select(2, 6);
      c.setFxSpeed(4);
      expect(c.outputLength, closeTo(7, 1e-9)); // 2 + 4/4 + 4
    });

    test('outputLength: 전체 속도와 구간 속도, 빠진 곳', () {
      c.dispose();
      state.dispose();
      c = make(10);
      c.setFxSpeed(2); // 10 → 5
      expect(c.outputLength, closeTo(5, 1e-9));
      select(2, 4);
      c.applySelection(false); // 8초 남음 → 4
      expect(c.outputLength, closeTo(4, 1e-9));
      select(5, 9);
      c.setFxSpeed(0.5); // 4초가 8초가 된다
      // 남은 0~2, 4~5 (3초/2=1.5) + 5~9 (4/0.5=8) + 9~10 (0.5) = 10
      expect(c.outputLength, closeTo(10, 1e-9));
    });

    test('fxLabels: 구간 효과만, 이름은 중점으로 잇는다', () {
      expect(c.fxLabels, isEmpty);
      c.setFxSpeed(2); // 영상 전체 값은 띠에 적지 않는다
      expect(c.fxLabels, isEmpty);
      select(20, 40);
      c.setFxSpeed(4);
      c.setVolume(VolumeLevel.mute);
      final l = c.fxLabels;
      expect(l.length, 1);
      expect(l.single.range, const TimeRange(20, 40));
      expect(l.single.text, '4배 빠르게 · 소리 끔');
      expect(l.single.short, '4배 · 소리 끔');
    });

    test('fxLabels: 같은 말이 이어지면 한 칸으로 합친다', () {
      select(10, 20);
      c.setFxSpeed(4);
      select(20, 30);
      c.setFxSpeed(4);
      var l = c.fxLabels;
      expect(l.length, 1, reason: '$l');
      expect(l.single.range.start, closeTo(10, 1e-9));
      expect(l.single.range.end, closeTo(30, 1e-9));
      // 말이 다르면 따로
      select(30, 40);
      c.setFxSpeed(8);
      l = c.fxLabels;
      expect(l.map((x) => x.text), ['4배 빠르게', '8배 빠르게']);
    });

    test('fxLabels: 빠진 곳에는 적지 않는다', () {
      select(10, 50);
      c.setFxSpeed(4);
      select(20, 30);
      c.applySelection(false);
      final l = c.fxLabels;
      for (final x in l) {
        expect(x.range.start >= 20 && x.range.end <= 30, isFalse);
      }
      expect(l.map((x) => (x.range.start, x.range.end)), [
        (10.0, 20.0),
        (30.0, 50.0),
      ]);
    });

    test('selectFxAt: 효과가 같은 칸 전체를 고른다', () {
      select(20, 40);
      c.setFxSpeed(4);
      c.clearSelection();
      expect(c.sel, isNull);
      expect(c.selectFxAt(10), isFalse);
      expect(c.sel, isNull);
      expect(c.selectFxAt(30), isTrue);
      expect(c.sel!.lo, closeTo(20, 1e-9));
      expect(c.sel!.hi, closeTo(40, 1e-9));
    });

    test('speedUpStills: 남긴 곳만 8배, 빠진 곳은 건너뛰고 되돌리기', () {
      select(30, 40);
      c.applySelection(false);
      c.clearSelection();
      const stills = [StillSpan(20, 35), StillSpan(60, 70)];
      c.speedUpStills(stills);
      expect(c.fx.speedAt.map((s) => (s.range.start, s.range.end)), [
        (20.0, 30.0),
        (60.0, 70.0),
      ]);
      expect(c.fx.speedAt.every((s) => s.value == kStillSpeedUp), isTrue);
      expect(c.stillSpeed(stills[0]), kStillSpeedUp); // 가운데 27.5 는 남은 곳
      expect(c.fxAt(32).speed, 1.0, reason: '빠진 30~40 쪽은 건드리지 않음');
      c.undo();
      expect(c.fx.speedAt, isEmpty);
    });

    test('speedUpStills 되돌리기와 stillSpeed', () {
      const st = StillSpan(60, 70);
      expect(c.stillSpeed(st), isNull);
      c.speedUpStills(const [st]);
      expect(c.stillSpeed(st), kStillSpeedUp);
      expect(c.hint, contains('8배'));
      c.undo();
      expect(c.stillSpeed(st), isNull);
      expect(c.fx.speedAt, isEmpty);
    });

    test('speedUpStills: 전부 빠진 장면이면 아무 일도 없다', () {
      select(20, 50);
      c.applySelection(false);
      c.clearSelection();
      final u = c.canUndo;
      c.speedUpStills(const [StillSpan(25, 45)]);
      expect(c.fx.speedAt, isEmpty);
      expect(c.canUndo, u);
    });
  });

  group('화면', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<(AppState, ClipItem)> open(
      WidgetTester tester, {
      Size size = const Size(1600, 1000),
      double scale = 1.0,
      ClipEdit edit = ClipEdit.none,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final state = AppState();
      final clip = ClipItem(id: 'x', spec: _spec(100), edit: edit);
      state.clips.add(clip);
      final grabber = FrameGrabber(
        const FFTools(ffmpegPath: 'nowhere-ffmpeg.exe', ffprobePath: ''),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: UiScale(
            factor: scale,
            child: Scaffold(
              body: ClipEditorDialog(state: state, clip: clip, grabber: grabber),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      return (state, clip);
    }

    Rect strip(WidgetTester tester) =>
        tester.getRect(find.byKey(const ValueKey('clip-editor-strip')));

    /// 띠를 [from]~[to] 비율로 끌어 구간을 고른다.
    Future<void> drag(WidgetTester tester, double from, double to) async {
      await tester.ensureVisible(find.byKey(const ValueKey('clip-editor-strip')));
      await tester.pump();
      final r = strip(tester);
      final g = await tester.startGesture(
        Offset(r.left + r.width * from, r.center.dy),
      );
      await g.moveBy(const Offset(20, 0));
      await tester.pump();
      await g.moveTo(Offset(r.left + r.width * to, r.center.dy));
      await tester.pump();
      await g.up();
      await tester.pump();
    }

    Future<void> rightClick(WidgetTester tester, Offset p) async {
      final g = await tester.startGesture(
        p,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pump();
    }

    Future<void> tapText(WidgetTester tester, String t) async {
      await tester.ensureVisible(find.text(t).first);
      await tester.pump();
      await tester.tap(find.text(t).first);
      await tester.pump();
    }

    testWidgets('적용 대상 글이 구간을 고르면 바뀐다', (tester) async {
      final (state, _) = await open(tester);
      expect(find.text('영상 전체에 적용'), findsOneWidget);
      await drag(tester, 0.30, 0.50);
      expect(find.text('영상 전체에 적용'), findsNothing);
      expect(find.textContaining('선택한 구간 '), findsWidgets);
      expect(find.textContaining('에 적용'), findsOneWidget);
      await tester.tap(find.text('선택 취소').first);
      await tester.pump();
      expect(find.text('영상 전체에 적용'), findsOneWidget);
      // 아래 효과 줄 옆의 [고르기 취소] 로도 풀린다.
      await drag(tester, 0.30, 0.50);
      expect(find.text('선택 취소'), findsNWidgets(2));
      await tester.ensureVisible(find.text('선택 취소').last);
      await tester.pump();
      await tester.tap(find.text('선택 취소').last);
      await tester.pump();
      expect(find.text('영상 전체에 적용'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('구간을 고르고 [4배 빠르게] → 띠에 4배 이름, 아래에 만들면', (tester) async {
      final (state, _) = await open(tester);
      expect(find.textContaining('만들면'), findsNothing);
      await drag(tester, 0.30, 0.50);
      await tapText(tester, '4배 빠르게');
      expect(find.textContaining('4배'), findsWidgets);
      // 띠의 이름: 4배 빠르게 가 속도 줄 버튼과 띠 둘 이상 나온다
      expect(find.text('4배 빠르게').evaluate().length, greaterThanOrEqualTo(2));
      expect(find.textContaining('만들면'), findsOneWidget);
      expect(find.text('이 구간 효과 지우기'), findsOneWidget);
      await tester.tap(find.text('이 구간 효과 지우기'));
      await tester.pump();
      expect(find.textContaining('만들면'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('빠진 구간만 고르면 안내가 뜨고 효과가 안 걸린다', (tester) async {
      final (state, _) = await open(
        tester,
        edit: const ClipEdit(keep: [TimeRange(0, 40), TimeRange(60, 100)]),
      );
      await drag(tester, 0.45, 0.55);
      expect(find.text('빠진 구간이라 효과를 걸 수 없습니다'), findsOneWidget);
      await tester.ensureVisible(find.text('4배 빠르게'));
      await tester.tap(find.text('4배 빠르게'), warnIfMissed: false);
      await tester.pump();
      expect(find.textContaining('만들면'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('직접 입력: 30 → [바꾸기] 로 30배, 500 은 안내', (tester) async {
      final (state, clip) = await open(tester);
      final field = find.byType(TextField);
      expect(field, findsOneWidget);
      await tester.ensureVisible(field);
      await tester.enterText(field, '30');
      await tester.pump();
      await tester.tap(find.text('바꾸기'));
      await tester.pump();
      expect(find.textContaining('30배 빠르게'), findsWidgets, reason: '지금: 30배 빠르게');
      await tester.enterText(field, '500');
      await tester.pump();
      await tester.tap(find.text('바꾸기'));
      await tester.pump();
      expect(find.text('0.25 ~ 100 사이'), findsOneWidget);
      // 적용하면 저장된다
      await tester.ensureVisible(find.text('적용'));
      await tester.tap(find.text('적용'));
      await tester.pump();
      expect(clip.edit.speed, 30);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('직접 입력은 구간에도 걸린다(shownSpeed)', (tester) async {
      final (state, clip) = await open(tester);
      await drag(tester, 0.30, 0.50);
      final field = find.byType(TextField);
      await tester.ensureVisible(field);
      await tester.enterText(field, '30');
      await tester.pump();
      await tester.tap(find.text('바꾸기'));
      await tester.pump();
      await tester.ensureVisible(find.text('적용'));
      await tester.tap(find.text('적용'));
      await tester.pump();
      expect(clip.edit.speed, 1.0);
      expect(clip.edit.speedAt.single.value, 30);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('구간 안을 오른쪽 클릭하면 메뉴, [밝게] 를 누르면 적용되고 닫힌다', (tester) async {
      final (state, clip) = await open(tester);
      await drag(tester, 0.30, 0.50);
      final r = strip(tester);
      await rightClick(tester, Offset(r.left + r.width * 0.40, r.center.dy));
      expect(find.textContaining('선택한 구간 '), findsWidgets);
      expect(find.text('빼기'), findsOneWidget);
      expect(find.text('밝게'), findsWidgets);
      // 메뉴 안의 [밝게] (마지막으로 그려진 것)
      await tester.tap(find.text('밝게').last);
      await tester.pump();
      expect(find.text('빼기'), findsNothing, reason: '메뉴가 닫혔다');
      await tester.ensureVisible(find.text('적용'));
      await tester.tap(find.text('적용'));
      await tester.pump();
      expect(clip.edit.brightnessAt.single.value, BrightnessLevel.brightest);
      expect(clip.edit.brightness, BrightnessLevel.normal);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('효과도 Ctrl+Z·[되돌리기] 로 하나씩 되돌아간다', (tester) async {
      final (state, clip) = await open(tester);
      await drag(tester, 0.30, 0.50);
      await tapText(tester, '4배 빠르게');
      final r = strip(tester);
      await rightClick(tester, Offset(r.left + r.width * 0.40, r.center.dy));
      await tester.tap(find.text('밝게').last);
      await tester.pump();
      expect(find.textContaining('4배 빠르게 · 밝게'), findsOneWidget);
      // Ctrl+Z 한 번: 밝게만 사라진다.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.textContaining('4배 빠르게 · 밝게'), findsNothing);
      expect(find.textContaining('만들면'), findsOneWidget, reason: '4배는 남음');
      // [되돌리기] 로 4배도.
      await tapText(tester, '되돌리기');
      expect(find.textContaining('만들면'), findsNothing);
      await tester.ensureVisible(find.text('적용'));
      await tester.tap(find.text('적용'));
      await tester.pump();
      expect(clip.edit.hasRangeFx, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('메뉴의 [빼기] 는 구간을 뺀다', (tester) async {
      final (state, _) = await open(tester);
      await drag(tester, 0.30, 0.50);
      final r = strip(tester);
      await rightClick(tester, Offset(r.left + r.width * 0.40, r.center.dy));
      await tester.tap(find.text('빼기'));
      await tester.pump();
      expect(find.text('빠짐'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('효과 없는 곳을 구간 밖에서 오른쪽 클릭하면 아무 일도 없다', (tester) async {
      final (state, _) = await open(tester);
      await drag(tester, 0.30, 0.50);
      final r = strip(tester);
      await rightClick(tester, Offset(r.left + r.width * 0.80, r.center.dy));
      expect(find.text('빼기'), findsNothing);
      expect(find.text('효과 지우기'), findsNothing);
      // 구간 선택은 그대로
      expect(find.textContaining('선택한 구간: '), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    testWidgets('아무것도 안 고른 채 오른쪽 클릭해도 메뉴가 없다', (tester) async {
      final (state, _) = await open(tester);
      final r = strip(tester);
      await rightClick(tester, Offset(r.left + r.width * 0.5, r.center.dy));
      expect(find.text('빼기'), findsNothing);
      expect(tester.takeException(), isNull);
      state.dispose();
    });

    testWidgets('효과 띠를 오른쪽 클릭하면 그 칸이 골라지고 메뉴가 뜬다', (tester) async {
      final (state, _) = await open(
        tester,
        edit: ClipEdit(
          speedAt: const [Span(TimeRange(20, 40), 4.0)],
        ),
      );
      expect(find.textContaining('선택한 구간: '), findsNothing);
      final r = strip(tester);
      await rightClick(tester, Offset(r.left + r.width * 0.30, r.center.dy));
      expect(find.textContaining('선택한 구간: '), findsOneWidget);
      expect(find.text('효과 지우기'), findsOneWidget);
      await tester.tap(find.text('효과 지우기'));
      await tester.pump();
      expect(find.textContaining('만들면'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      state.dispose();
    });

    for (final (size, scale) in const [
      (Size(1600, 1000), 1.0),
      (Size(1280, 720), 1.0),
      (Size(1280, 940), 2.16),
      (Size(880, 620), 1.35),
    ]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()} 배율 $scale '
          '효과·메뉴가 넘치지 않는다', (tester) async {
        final (state, _) = await open(tester, size: size, scale: scale);
        expect(tester.takeException(), isNull);
        await drag(tester, 0.30, 0.50);
        expect(tester.takeException(), isNull);
        await tapText(tester, '4배 빠르게');
        await tapText(tester, '소리 끄기');
        expect(tester.takeException(), isNull);
        expect(find.textContaining('만들면'), findsOneWidget);
        await tester.ensureVisible(find.byKey(const ValueKey('clip-editor-strip')));
        await tester.pump();
        final r = strip(tester);
        await rightClick(tester, Offset(r.left + r.width * 0.40, r.center.dy));
        expect(tester.takeException(), isNull);
        expect(find.text('빼기'), findsOneWidget);
        await tester.tapAt(const Offset(2, 2)); // 바깥을 눌러 닫는다
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 5));
        state.dispose();
      });
    }
  });
}
