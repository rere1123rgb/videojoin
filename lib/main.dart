import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'state/app_state.dart';
import 'ui/home_screen.dart';
import 'ui/theme.dart';
import 'ui/editor/editor_debug.dart';
import 'ui/widgets/signature.dart';

/// 창 제목. 진단 모드로 띄운 것은 따로 녹화할 수 있게 '(진단)' 을 붙인다
/// (평소 쓰는 창과 제목이 같으면 녹화 도구가 어느 창인지 모른다).
String get _windowTitle {
  final base = kReleaseTag.isEmpty ? '영상 합치기' : '영상 합치기 ($kReleaseTag)';
  return editorDebugEnabled ? '$base (진단)' : base;
}

/// [args] 로 영상 경로가 들어오면 시작하자마자 목록에 올린다.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();

  final plan = await _planWindow();

  final options = WindowOptions(
    size: plan.size,
    minimumSize: plan.minimumSize,
    center: true,
    title: _windowTitle,
    titleBarStyle: TitleBarStyle.normal,
  );
  await windowManager.waitUntilReadyToShow(options, () async {
    await windowManager.show();
    await windowManager.focus();
  });

  await _keepWindowOnScreen();

  final state = AppState();
  // 업데이트 도우미가 다시 켤 때 붙이는 표시. 영상 파일 목록이 아니다.
  if (args.contains('--updated')) state.updateLaunchNote = 'updated';
  if (args.contains('--update-failed')) state.updateLaunchNote = 'failed';
  args = args.where((a) => !a.startsWith('--update')).toList();
  runApp(VideoJoinApp(state: state));
  _listenForSecondLaunch(state);
  // 대기열에 올리기 전이던 목록. 업데이트 뒤에는 준비가 끝나자마자 불러오므로
  // init 보다 먼저 읽어 둔다.
  state.enableListStore();
  // 지난번에 끝내지 못한 대기열이 있으면 이어서 할지 물어보게 된다. init 은
  // 그래픽카드를 확인하느라 몇 초 걸리는데, 그사이 올린 작업도 저장돼야 한다.
  state.enableQueueStore();
  await state.init();

  if (args.isNotEmpty) {
    await state.addPaths(args);
  }

  unawaited(state.checkShortcutsOnStartup());
}

/// 화면에 맞는 창 크기를 계산한다.
///
/// 창 크기는 논리 픽셀 단위이고 논리 화면 크기는 배율이 올라갈수록 작아진다
/// (4K + 250% → 1536 × 864). 고정 크기는 창이 화면보다 커져 제목 표시줄이
/// 잘릴 수 있으므로 언제나 화면에서 역산한다.
Future<({Size size, Size minimumSize})> _planWindow() async {
  final work = await _workAreaSize();

  // 화면 글자·버튼이 자동 배율만큼 커지므로 창도 같이 키운다.
  final k = autoUiScale();

  // 8% 는 창 그림자와 작업표시줄 여유.
  final w = math.min(1280.0 * k, work.width * 0.92);
  final h = math.min(940.0 * k, work.height * 0.92);

  // 최소 크기도 화면보다 크면 작은 화면에서 창이 갇힌다.
  final minW = math.min(880.0 * k, work.width * 0.7);
  final minH = math.min(620.0 * k, work.height * 0.7);

  return (
    size: Size(w.roundToDouble(), h.roundToDouble()),
    minimumSize: Size(minW.roundToDouble(), minH.roundToDouble()),
  );
}

/// 작업표시줄을 뺀 화면 크기(논리 픽셀).
/// 화면 정보를 못 읽으면 보수적인 값으로 물러선다.
Future<Size> _workAreaSize() async {
  try {
    final d = await screenRetriever.getPrimaryDisplay();
    final s = d.visibleSize ?? d.size;
    if (s.width > 200 && s.height > 200) return s;
  } on Object {
    // 아래 폴백으로 간다.
  }

  try {
    final view = ui.PlatformDispatcher.instance.views.first;
    final dpr = view.display.devicePixelRatio;
    if (dpr > 0) {
      final s = view.display.size;
      // 작업표시줄 몫으로 세로 6% 를 빼둔다.
      return Size(s.width / dpr, s.height / dpr * 0.94);
    }
  } on Object {
    // 아래 폴백으로 간다.
  }

  return const Size(1024, 700);
}

/// 창이 화면 밖으로 나갔거나 화면보다 크면 되돌린다.
///
/// 앞의 계산이 맞더라도 window_manager 나 OS 가 크기를 다르게 잡을 수 있다.
/// 여기서 한 번 더 확인해야 사용자가 창을 잡을 수 없는 상태에 빠지지 않는다.
Future<void> _keepWindowOnScreen() async {
  try {
    final d = await screenRetriever.getPrimaryDisplay();
    final work = d.visibleSize ?? d.size;
    final origin = d.visiblePosition ?? Offset.zero;

    final b = await windowManager.getBounds();

    final w = math.min(b.width, work.width);
    final h = math.min(b.height, work.height);
    final maxX = origin.dx + work.width - w;
    final maxY = origin.dy + work.height - h;
    final x = b.left.clamp(origin.dx, math.max(origin.dx, maxX)).toDouble();
    final y = b.top.clamp(origin.dy, math.max(origin.dy, maxY)).toDouble();

    const eps = 1.0;
    final needsFix =
        (w - b.width).abs() > eps ||
        (h - b.height).abs() > eps ||
        (x - b.left).abs() > eps ||
        (y - b.top).abs() > eps;

    if (needsFix) {
      await windowManager.setBounds(Rect.fromLTWH(x, y, w, h));
    }
  } on Object {
    // 보정에 실패해도 앱은 떠야 한다.
  }
}

class VideoJoinApp extends StatelessWidget {
  final AppState state;

  const VideoJoinApp({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final scale = autoUiScale() * state.uiScaleBoost;
        return MaterialApp(
          title: _windowTitle,
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(scale),
          home: UiScale(
            factor: scale,
            child: HomeScreen(state: state),
          ),
        );
      },
    );
  }
}

/// 이미 켜져 있을 때 또 실행하면(아이콘을 두 번 누르거나 영상을 아이콘에 끌어다
/// 놓음) 새 창 대신 이 창이 앞으로 오고, 넘겨받은 영상은 목록에 넣는다.
/// 두 번째 실행을 알아채고 파일을 넘기는 일은 windows/runner(main.cpp)가 한다.
void _listenForSecondLaunch(AppState state) {
  const MethodChannel('videojoin/instance').setMethodCallHandler((call) async {
    if (call.method != 'activate') return;
    final files = [
      for (final f in (call.arguments as List?) ?? const [])
        if (f is String) f,
    ];
    try {
      if (await windowManager.isMinimized()) await windowManager.restore();
      await windowManager.show();
      await windowManager.focus();
    } on Object {
      // 창을 앞으로 못 가져와도 파일은 넣는다.
    }
    // 막 켜져서 아직 준비 중이면 준비가 끝난 뒤에 넣는다.
    for (var i = 0; i < 100 && !state.initialized; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (files.isNotEmpty && state.initialized) await state.addPaths(files);
  });
}
