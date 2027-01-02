// 대기열의 [문제 보고] 는 원인을 모르는 실패에만 뜬다.
// 직접 [중지] 한 작업은 "중지됨" 으로 보이고 [문제 보고] 가 없다.
//
//   flutter test test/queue_report_test.dart

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/job_queue.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/widgets/queue_panel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final testdata = p.join(Directory.current.path, 'testdata');

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<AppState> withJob(
    WidgetTester t,
    QueuedStatus status, {
    bool reportable = false,
  }) async {
    t.view.physicalSize = const Size(1400, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    late AppState s;
    await t.runAsync(() async {
      s = AppState();
      await s.init();
      await s.setAutoNaming(false);
      await s.addPaths([p.join(testdata, 'same_a.mp4')]);
    });
    s.queue.add(
      QueuedJob(
        id: 'j',
        clips: List.of(s.clips),
        settings: s.buildSettings()!,
        plan: s.plan!,
        status: status,
      )
        ..reportable = reportable
        ..errorMessage = '무슨 일',
    );
    await t.pumpWidget(
      MaterialApp(
        home: UiScale(
          factor: 1.0,
          child: Scaffold(
            body: SingleChildScrollView(child: QueuePanel(state: s)),
          ),
        ),
      ),
    );
    await t.pump();
    return s;
  }

  testWidgets('원인을 모르는 실패: [문제 보고] 와 안내 줄이 뜬다', (t) async {
    final s = await withJob(t, QueuedStatus.failed, reportable: true);
    expect(find.text('문제 보고'), findsOneWidget);
    expect(find.textContaining('기록 폴더가 열립니다'), findsOneWidget);
    s.dispose();
  });

  testWidgets('고칠 수 있는 실패: [문제 보고] 없이 [다시 시도]·[수정]', (t) async {
    final s = await withJob(t, QueuedStatus.failed);
    expect(find.text('문제 보고'), findsNothing);
    expect(find.textContaining('기록 폴더가 열립니다'), findsNothing);
    expect(find.text('다시 시도'), findsOneWidget);
    s.dispose();
  });

  testWidgets('직접 중지한 작업: "중지됨", [문제 보고] 없음', (t) async {
    final s = await withJob(t, QueuedStatus.skipped, reportable: true);
    expect(find.text('중지됨'), findsOneWidget);
    expect(find.text('건너뜀'), findsNothing);
    expect(find.text('문제 보고'), findsNothing);
    s.dispose();
  });

  testWidgets('만드는 중에 [다시 시도]를 누르면 언제 만들지 묻는다', (t) async {
    final s = await withJob(t, QueuedStatus.skipped);
    final j = s.queue.single;
    s.queue.add(
      QueuedJob(
        id: 'r',
        clips: j.clips,
        settings: j.settings,
        plan: j.plan,
        status: QueuedStatus.running,
      ),
    );
    await t.tap(find.text('다시 시도'));
    await t.pumpAndSettle();
    expect(find.text('지금 바로 만들기'), findsOneWidget);
    expect(find.text('이 영상이 끝나면 만들기'), findsOneWidget);
    await t.tap(find.text('취소'));
    await t.pumpAndSettle();
    expect(j.status, QueuedStatus.skipped, reason: '취소하면 그대로');
    s.dispose();
  });
}
