// 여러 화면 환경(4K 100%~FHD 150%, 기본 창·최대화·최소 창)과 글자 크기
// (작게·보통·크게)마다 모든 창을 실제 글꼴로 그려 보고, 다음을 찾는다.
//   - 넘침(RenderFlex overflowed 등)
//   - 짧은 글(버튼·이름표)이 두 줄 이상으로 꺾인 곳
//   - 줄 수 제한에 걸려 글자가 잘린 곳
// 결과는 VJ_LAYOUT_DIR 아래 report.txt 와 환경별 PNG.
//
//   $env:VJ_LAYOUT_DIR='D:\vj_layout'; flutter test test/visual/layout_matrix_test.dart
//
// 샘플 영상은 D:\sample (개인 영상 아님).

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/naming.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/executor.dart';
import 'package:videojoin/engine/job_queue.dart';
import 'package:videojoin/engine/list_store.dart';
import 'package:videojoin/engine/transition_style.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/editor/clip_editor_dialog.dart';
import 'package:videojoin/ui/editor/editor_controller.dart';
import 'package:videojoin/ui/editor/parts/editor_controls.dart';
import 'package:videojoin/engine/frame_grabber.dart';
import 'package:videojoin/engine/still_finder.dart';
import 'package:videojoin/ui/home_screen.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/update_dialog.dart';
import 'package:videojoin/ui/widgets/bulk_actions.dart';
import 'package:videojoin/engine/updater.dart';

final _outDir = Platform.environment['VJ_LAYOUT_DIR'];
final _only = Platform.environment['VJ_LAYOUT_ONLY']; // 환경 이름 일부로 거르기
final _snapAll = Platform.environment['VJ_LAYOUT_SNAP'] == '1';
// 1 이면 세로를 길게 그려 화면 아래쪽(설정 칸)까지 한 장에 담는다.
final _tall = Platform.environment['VJ_LAYOUT_TALL'] == '1';
final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);
const _sample = r'D:\sample';
const _clipNames = [
  '01 호숫가 산책.mp4',
  '02 점심 식사.mp4',
  '03 전망대.mp4',
  '04 돌아오는 길.mp4',
];

/// 화면 환경 하나: 창의 안쪽 크기(논리 px)와 자동 배율.
class Env {
  final String name;
  final double w, h, auto;
  const Env(this.name, this.w, this.h, this.auto);
}

/// main.dart 의 창 계산을 따라간다. 작업표시줄 48, 제목 표시줄 32 를 뺀다.
List<Env> _envs() {
  final out = <Env>[];
  void screen(String name, double sw, double sh) {
    final auto = (sw / 1920.0).clamp(0.7, 1.6);
    final ww = sw, wh = sh - 48;
    final w = math.min(1280.0 * auto, ww * 0.92).roundToDouble();
    final h = math.min(940.0 * auto, wh * 0.92).roundToDouble();
    out.add(Env('$name-창', w, h - 32, auto));
    out.add(Env('$name-최대', ww, wh - 32, auto));
    final minW = math.min(880.0 * auto, ww * 0.7).roundToDouble();
    final minH = math.min(620.0 * auto, wh * 0.7).roundToDouble();
    out.add(Env('$name-최소', minW, minH - 32, auto));
  }

  screen('4K100', 3840, 2160);
  screen('4K150', 2560, 1440);
  screen('FHD100', 1920, 1080); // 4K 200% 도 같음
  screen('FHD125', 1536, 864);
  screen('FHD150', 1280, 720);
  return out;
}

const _boosts = {'80%': 0.8, '100%': 1.0, '135%': 1.35};

Future<void> _loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    if (File(f).existsSync()) {
      final bytes = File(f).readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
  }
  await loader.load();
}

var _fontsLoaded = false;
Future<void> _loadFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  const win = r'C:\Windows\Fonts';
  await _loadFont('Malgun Gothic', ['$win\\malgun.ttf', '$win\\malgunbd.ttf']);
  await _loadFont('FlutterTest', ['$win\\malgun.ttf', '$win\\malgunbd.ttf']);
  for (final fam in ['Roboto', 'Segoe UI']) {
    await _loadFont(fam, ['$win\\segoeui.ttf', '$win\\segoeuib.ttf']);
  }
  final flutterRoot = Platform.environment['FLUTTER_ROOT'] ??
      p.dirname(p.dirname(Platform.resolvedExecutable));
  await _loadFont('MaterialIcons', [
    p.join(flutterRoot, 'bin', 'cache', 'artifacts', 'material_fonts',
        'MaterialIcons-Regular.otf'),
  ]);
}

ThemeData _withFont(ThemeData t) => t.copyWith(
      textTheme: t.textTheme.apply(fontFamily: 'Malgun Gothic'),
      primaryTextTheme: t.primaryTextTheme.apply(fontFamily: 'Malgun Gothic'),
    );

final _report = StringBuffer();
final _errors = <String>[];

/// 화면의 모든 글 조각을 훑어서 꺾임·잘림을 모은다.
List<String> _scanText(WidgetTester tester) {
  final out = <String>{};
  void visit(RenderObject r) {
    if (r is RenderParagraph && r.hasSize && r.size.width > 0) {
      final text = r.text.toPlainText().trim();
      if (text.isNotEmpty) {
        if (r.didExceedMaxLines) out.add('잘림  "$text"');
        final lineH = r.getFullHeightForCaret(const TextPosition(offset: 0));
        final explicit = '\n'.allMatches(text).length + 1;
        if (lineH > 0) {
          final lines = (r.size.height / lineH).round();
          final words = text.split(RegExp(r'\s+')).length;
          // 줄바꿈 문자가 없는데 꺾였고, 짧은 글이거나 낱말보다 줄이 많으면.
          if (lines > explicit && (text.length <= 40 || lines > words)) {
            out.add('꺾임${lines}줄  "$text" (폭 ${r.size.width.round()})');
          }
        }
      }
    }
    r.visitChildren(visit);
  }

  for (final ro in tester.binding.renderViews) {
    visit(ro);
  }
  return out.toList()..sort();
}

Future<void> _snap(WidgetTester tester, String name) async {
  if (_outDir == null) return;
  await tester.runAsync(() async {
    final dir = Directory(p.join(_outDir!, 'png'))..createSync(recursive: true);
    final ro = tester.binding.renderViews.first;
    // ignore: invalid_use_of_protected_member
    final layer = ro.debugLayer! as OffsetLayer;
    final image = await layer.toImage(Offset.zero & ro.size);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File(p.join(dir.path, '$name.png'))
        .writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

Future<void> _settle(WidgetTester tester, {int ms = 600}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 한 화면 상태를 모든 환경·글자 크기로 그려 보고 기록한다.
/// [open] 은 그린 뒤에 대화상자 등을 띄우는 동작(없으면 그대로).
Future<void> _matrix(
  WidgetTester tester,
  String screen,
  Future<AppState> Function() makeState, {
  Future<void> Function(WidgetTester t, AppState s)? open,
  bool snapAll = false,
}) async {
  await _loadFonts();
  final envs = _envs()
      .where((e) => _only == null || e.name.contains(_only!))
      .toList();
  final state = await makeState();
  final oldOnError = FlutterError.onError;
  FlutterError.onError = (d) {
    // 어느 위젯인지: 오류 설명 안의 'lib/...dart:줄' 위치를 붙인다.
    final where = RegExp(r'lib[/\\][\w/\\]+\.dart:\d+')
        .allMatches(d.toString())
        .map((m) => m.group(0)!.replaceAll('\\', '/'))
        .toSet()
        .join(' ');
    _errors.add('${d.exceptionAsString().split('\n').first}  @ $where');
  };
  for (final env in envs) {
    for (final b in _boosts.entries) {
      final scale = env.auto * b.value;
      final tag = '$screen  ${env.name} ${env.w.round()}x${env.h.round()} '
          '배율${scale.toStringAsFixed(2)}(${b.key})';
      tester.view.physicalSize = Size(env.w, _tall ? 4200 : env.h);
      tester.view.devicePixelRatio = 1.0;
      _errors.clear();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        theme: _withFont(buildAppTheme(scale)),
        debugShowCheckedModeBanner: false,
        home: UiScale(factor: scale, child: HomeScreen(state: state)),
      ));
      await _settle(tester);
      if (open != null) {
        await open(tester, state);
        await _settle(tester, ms: 800);
      }
      final found = [..._errors.map((e) => '넘침  $e'), ..._scanText(tester)];
      final file =
          '${screen}_${env.name}_${b.key}'.replaceAll(RegExp(r'[^\w가-힣-]'), '_');
      if (found.isNotEmpty || snapAll || _snapAll) await _snap(tester, file);
      if (found.isNotEmpty) {
        _report.writeln('■ $tag  [$file.png]');
        for (final f in found) {
          _report.writeln('    $f');
        }
      } else {
        _report.writeln('○ $tag');
      }
      // 열린 대화상자 닫기
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      nav.popUntil((r) => r.isFirst);
      await tester.pump();
    }
  }
  await tester.pumpWidget(const SizedBox());
  FlutterError.onError = oldOnError;
  state.dispose();
}

Future<AppState> _base(List<String> paths, {Map<String, Object>? prefs}) async {
  SharedPreferences.setMockInitialValues({
    'askedDesktopShortcut': true,
    'outputDir': _sample,
    ...?prefs,
  });
  final state = AppState()
    ..tools = _tools
    ..initialized = true
    ..outputDir = _sample;
  if (paths.isNotEmpty) await state.addPaths(paths);
  return state;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = _outDir == null;
  final samples = [for (final n in _clipNames) p.join(_sample, n)];

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('com.alexmercerind/windows_taskbar'),
            (call) async => null);
  });
  tearDownAll(() {
    if (_outDir == null) return;
    Directory(_outDir!).createSync(recursive: true);
    File(p.join(_outDir!, 'report.txt')).writeAsStringSync(_report.toString());
  });

  Future<AppState> full(WidgetTester tester) async {
    late AppState s;
    await tester.runAsync(() async {
      s = await _base(samples);
      await s.setSmoothTransitions(true);
      await s.setTransitionStyle(TransitionStyle.dissolve);
      await s.setFadeEnds(true);
      await s.setPolish(const Polish(wind: true));
      await s.setPreventSleep(true);
      final settings = s.buildSettings()!;
      var i = 0;
      for (final st in [
        QueuedStatus.running,
        QueuedStatus.waiting,
        QueuedStatus.done,
        QueuedStatus.failed,
      ]) {
        s.queue.add(QueuedJob(
          id: 'q${i++}',
          clips: [for (final c in s.clips) c],
          settings: settings,
          plan: s.plan!,
          status: st,
        )
          ..progress = st == QueuedStatus.done ? 1 : 0.42
          ..resultPath = st == QueuedStatus.done
              ? p.join(_sample, '${settings.outputName}.mp4')
              : null
          ..notice = st == QueuedStatus.done
              ? Executor.brokenNotice({'20261224_153012_가족 모임.mp4': 83, 'b': 2})
              : null);
      }
    });
    return s;
  }

  testWidgets('빈 화면', (tester) async {
    await _matrix(tester, '빈화면', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base([]));
      return s;
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('영상 넣은 화면 + 대기열', (tester) async {
    await _matrix(tester, '메인', () => full(tester), snapAll: true);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('무손실 켠 화면', (tester) async {
    await _matrix(tester, '무손실', () async {
      late AppState s;
      await tester.runAsync(() async {
        s = await _base(samples);
        s.setLossless(true);
      });
      return s;
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  Future<AppState> naming(WidgetTester tester, {required bool auto}) async {
    late AppState s;
    await tester.runAsync(() async {
      s = await _base(samples);
      await s.setAutoNaming(auto);
      if (auto) await s.setAutoNameDate(NameDate.shot);
      if (!auto) s.setOutputName('호숫가 산책');
    });
    return s;
  }

  testWidgets('이름 날짜 붙이기 켠 화면', (tester) async {
    await _matrix(tester, '이름날짜', () => naming(tester, auto: true),
        snapAll: true);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('이름 직접 짓기 버튼 화면', (tester) async {
    await _matrix(tester, '이름버튼', () => naming(tester, auto: false),
        snapAll: true);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('이름 형식 설정 창', (tester) async {
    await _matrix(tester, '이름형식창', () => naming(tester, auto: true),
        open: (t, s) async {
      final f = find.text('형식 설정').first;
      await t.ensureVisible(f);
      await t.tap(f);
    }, snapAll: true);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('바탕화면 아이콘 질문', (tester) async {
    await _matrix(tester, '아이콘질문', () async {
      late AppState s;
      await tester.runAsync(() async =>
          s = await _base([], prefs: {'askedDesktopShortcut': false}));
      return s;
    }, open: (t, s) async {
      // 첫 그리기 뒤에 스스로 묻는다.
      await t.pump(const Duration(seconds: 2));
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('컴퓨터 끄기 질문', (tester) async {
    await _matrix(tester, '끄기질문', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base(samples));
      return s;
    }, open: (t, s) async {
      final f = find.text('다 만들어지면 컴퓨터 끄기');
      await t.ensureVisible(f);
      await t.tap(f);
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('지난번 알림', (tester) async {
    await _matrix(tester, '지난알림', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base([]));
      return s;
    }, open: (t, s) async {
      s.unseenNotices = [
        '가족 모임 (2).mp4\n${Executor.brokenNotice({'20261224_153012_가족 모임.mp4': 83, 'b': 2})}',
        '제주도 여행.mp4\n만든 영상에 소리가 들어 있지 않습니다. 재생해서 확인해 주세요.',
      ];
      // 상태가 바뀌면 업데이트를 확인하고, 그 뒤에 스스로 띄운다.
      await s.setStillMinSec(s.stillMinSec);
      await _settle(t);
      await t.pump(const Duration(seconds: 2));
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  /// 지난번 목록 파일을 만들어 둔 상태. 첫 영상은 없는 드라이브에 있었다.
  Future<AppState> lastTime(WidgetTester tester, {required bool load}) async {
    late AppState s;
    await tester.runAsync(() async {
      final made = await _base(samples);
      final c = made.clips.first;
      made.setClipEdit(c.id, const ClipEdit(volume: VolumeLevel.mute));
      final lost = [
        ClipItem(
          id: 'x',
          spec: VideoSpec.failed(
            r'X:\바디캠\2026년 12월\호숫가 산책 아침에 찍은 영상.mp4',
            '파일을 찾을 수 없습니다.',
          ),
          edit: made.clips.first.edit,
        ),
        ...made.clips.skip(1),
      ];
      final f = p.join(Directory.systemTemp.createTempSync('vj_ly').path, 'l');
      ListStore(f).save(lost, const {});
      s = await _base([]);
      s.enableListStore(f);
      if (load) {
        final settings = made.buildSettings()!;
        final plan = made.plan!;
        await s.answerList(true);
        s.queue.add(QueuedJob(
          id: 'q0',
          clips: lost,
          settings: settings,
          plan: plan,
          status: QueuedStatus.missing,
          missingFrom: QueuedStatus.waiting,
        ));
      }
      made.dispose();
    });
    return s;
  }

  testWidgets('지난번 목록 질문', (tester) async {
    await _matrix(tester, '목록질문', () => lastTime(tester, load: false),
        open: (t, s) async {
      // 앞 환경에서 창을 닫으면 버린 것이 되므로 매번 다시 만들어 둔다.
      final f = p.join(Directory.systemTemp.createTempSync('vj_ly').path, 'l');
      ListStore(f).save([
        for (final n in samples)
          ClipItem(id: n, spec: VideoSpec.failed(n, '')),
      ], const {});
      s.enableListStore(f);
      await s.setStillMinSec(s.stillMinSec);
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('원본 없음', (tester) async {
    await _matrix(tester, '원본없음', () => lastTime(tester, load: true));
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('대기열 작업 수정 질문', (tester) async {
    await _matrix(tester, '수정질문', () => full(tester), open: (t, s) async {
      final f = find.text('수정').first;
      await t.ensureVisible(f);
      await t.tap(f);
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('순서 질문', (tester) async {
    final cam = Directory(p.join(_sample, 'camera'))
        .listSync()
        .whereType<File>()
        .map((f) => f.path)
        .where((f) => f.toLowerCase().endsWith('.mp4'))
        .toList()
      ..sort();
    await _matrix(tester, '순서질문', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base(cam));
      return s;
    }, open: (t, s) async {
      final f = find.text('이름순');
      await t.ensureVisible(f);
      await t.tap(f);
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('끝내기 질문', (tester) async {
    await _matrix(tester, '끝내기질문', () => full(tester), open: (t, s) async {
      // ignore: invalid_use_of_protected_member
      t.binding.handleRequestAppExit();
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('업데이트 팝업', (tester) async {
    await _matrix(tester, '업데이트', () async {
      late AppState s;
      await tester.runAsync(() async {
        s = await _base([]);
        s.updateCheck = UpdateCheck.available;
        s.updateManifest = UpdateManifest.parse('{"version":202612011545,'
            '"date":"2026.12.01","note":"새로운 기능을 추가했습니다",'
            '"app":{"url":"x","size":1,"sha256":"${'a' * 64}"},'
            '"ffmpeg":{"url":"x","size":1,"sha256":"${'b' * 64}",'
            '"id":"${'c' * 64}"}}');
      });
      return s;
    }, open: (t, s) async {
      final ctx = t.element(find.byType(HomeScreen));
      // ignore: unawaited_futures
      showUpdateDialog(ctx, s, atStartup: true);
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('멈춘 장면 목록', (tester) async {
    await _matrix(tester, '멈춘장면', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base(samples));
      return s;
    }, open: (t, s) async {
      final c = ClipEditorController(
        state: s,
        clip: s.clips.first,
        grabber: FrameGrabber(_tools),
        createPlayer: false,
        loadAudio: false,
      );
      // 12초짜리 샘플에 맞춘 가짜 측정값: 2~6초 멈춤, 8~12초 까만 화면.
      c.stillSamples = [
        for (var i = 0; i <= 24; i++)
          StillSample(
            i * 0.5,
            (i >= 4 && i <= 12) || i >= 16 ? 0.2 : 20,
            i >= 16 ? 5 : 120,
          ),
      ];
      c.setStillMinSec(10);
      c.stillMinSec = 3; // 샘플이 짧아 기준을 낮춘다(선택지에 없는 값)
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      final ctx = t.element(find.byType(HomeScreen));
      final scale = Dim.of(ctx).scale;
      // ignore: unawaited_futures
      nav.push(MaterialPageRoute<void>(
        builder: (_) => UiScale(
          factor: scale,
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: ListenableBuilder(
                listenable: c,
                builder: (_, __) => EditorStillPanel(c),
              ),
            ),
          ),
        ),
      ));
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('모든 영상 멈춘 장면 결과 창', (tester) async {
    await _matrix(tester, '멈춘장면결과', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base(samples));
      return s;
    }, open: (t, s) async {
      // 가짜 측정값: 첫째 2곳(70초·40초 멈춤), 둘째 1곳, 셋째 없음, 넷째 못 잼.
      List<StillSample> run(List<(double, double)> still) => [
            for (var t = 0.0; t <= 200; t += 5)
              StillSample(
                t,
                still.any((r) => t >= r.$1 && t <= r.$2) ? 0.2 : 20,
                120,
              ),
          ];
      final c = s.clips;
      StillFinder.cache[StillFinder.keyOf(c[0].spec)] =
          run([(10, 80), (120, 160)]);
      StillFinder.cache[StillFinder.keyOf(c[1].spec)] = run([(0, 45)]);
      StillFinder.cache[StillFinder.keyOf(c[2].spec)] = run([]);
      StillFinder.cache.remove(StillFinder.keyOf(c[3].spec));
      final ctx = t.element(find.byType(HomeScreen));
      // ignore: unawaited_futures
      showStillResults(ctx, s);
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('편집 창', (tester) async {
    await _matrix(tester, '편집창', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base(samples));
      return s;
    }, open: (t, s) async {
      final ctx = t.element(find.byType(HomeScreen));
      // ignore: unawaited_futures
      showClipEditor(ctx, s, s.clips.first);
      await _settle(t, ms: 1500);
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('편집 창 + 구간 고름 + 처음 상태로 질문', (tester) async {
    await _matrix(tester, '편집창질문', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base(samples));
      return s;
    }, open: (t, s) async {
      final ctx = t.element(find.byType(HomeScreen));
      // ignore: unawaited_futures
      showClipEditor(ctx, s, s.clips.first);
      await _settle(t, ms: 1500);
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      for (var i = 0; i < 3; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.keyI);
      for (var i = 0; i < 4; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.keyO);
      await _settle(t, ms: 500);
      await _snap(t, 'tmp');
      final f = find.text('처음 상태로');
      if (f.evaluate().isNotEmpty) {
        // 편집이 없으면 묻지 않으니 하나 바꿔 둔다.
        final mute = find.text('끄기');
        if (mute.evaluate().isNotEmpty) await t.tap(mute.first);
        await t.pump();
        await t.tap(f.first);
      }
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('편집 창 + 구간 효과 + 오른쪽 클릭 메뉴', (tester) async {
    await _matrix(tester, '구간효과', () async {
      late AppState s;
      await tester.runAsync(() async => s = await _base(samples));
      // 1~3초 4배 빠르게, 8~11초 밝게 + 소리 끔.
      s.setClipEdit(
        s.clips.first.id,
        const ClipEdit(
          speedAt: [Span(TimeRange(1, 3), 4.0)],
          brightnessAt: [Span(TimeRange(8, 11), BrightnessLevel.brightest)],
          volumeAt: [Span(TimeRange(8, 11), VolumeLevel.mute)],
        ),
      );
      return s;
    }, open: (t, s) async {
      final ctx = t.element(find.byType(HomeScreen));
      // ignore: unawaited_futures
      showClipEditor(ctx, s, s.clips.first);
      await _settle(t, ms: 1500);
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      for (var i = 0; i < 4; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.keyI);
      for (var i = 0; i < 3; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.keyO);
      await _settle(t, ms: 300);
      final strip = find.byKey(const ValueKey('clip-editor-strip'));
      if (strip.evaluate().isNotEmpty) {
        final box = t.getRect(strip);
        // 4~7초 고른 구간의 가운데(12초 샘플).
        final at = Offset(box.left + box.width * 5.5 / 12, box.top + 10);
        await t.tapAt(at, buttons: kSecondaryButton);
      }
    });
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));
}
