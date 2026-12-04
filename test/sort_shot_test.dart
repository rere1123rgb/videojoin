// [찍은 날짜순]: 모든 영상에 촬영 시각이 있으면 그것으로, 하나라도 없으면
// 알려 주고 수정한 날짜순으로 정렬한다.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/widgets/clip_list.dart';

VideoSpec _spec(String name, {DateTime? meta, required DateTime modified}) =>
    VideoSpec(
      path: 'C:\\nowhere\\$name.mp4',
      fileSize: 1,
      fileModified: modified,
      fileCreated: DateTime(2026, 12, 1), // 복사한 날(모두 같음)
      metaCreationTime: meta,
      rawWidth: 1920,
      rawHeight: 1080,
      durationSec: 10,
      hasAudio: true,
    );

Future<AppState> _pump(WidgetTester t, List<ClipItem> clips) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = const Size(1400, 1000);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final state = AppState();
  state.clips.addAll(clips);
  await t.pumpWidget(
    MaterialApp(
      home: UiScale(
        factor: 1.0,
        child: Scaffold(
          body: SingleChildScrollView(child: ClipList(state: state)),
        ),
      ),
    ),
  );
  await t.pump();
  return state;
}

List<String> _order(AppState s) => [for (final c in s.clips) c.id];

void main() {
  testWidgets('모두 촬영 시각이 있으면 그것으로 정렬(묻지 않음)', (t) async {
    final s = await _pump(t, [
      ClipItem(
        id: 'b',
        spec: _spec('b', meta: DateTime(2026, 11, 2), modified: DateTime(2026, 1, 1)),
      ),
      ClipItem(
        id: 'a',
        spec: _spec('a', meta: DateTime(2026, 11, 1), modified: DateTime(2026, 2, 1)),
      ),
    ]);
    await t.tap(find.text('찍은 날짜순'));
    await t.pump();
    expect(find.text('촬영 시각이 없는 영상이 있습니다'), findsNothing);
    expect(_order(s), ['a', 'b']);
  });

  testWidgets('하나라도 없으면 알리고, 누르면 수정한 날짜순', (t) async {
    final s = await _pump(t, [
      ClipItem(
        id: 'x',
        spec: _spec('x', meta: DateTime(2026, 11, 1), modified: DateTime(2026, 3, 1)),
      ),
      ClipItem(id: 'y', spec: _spec('y', modified: DateTime(2026, 2, 1))),
    ]);
    await t.tap(find.text('찍은 날짜순'));
    await t.pump();
    expect(find.text('촬영 시각이 없는 영상이 있습니다'), findsOneWidget);
    expect(find.text('· y.mp4'), findsOneWidget);
    expect(_order(s), ['x', 'y'], reason: '고르기 전에는 그대로');
    await t.tap(find.text('수정한 날짜순으로 정렬'));
    await t.pump();
    expect(_order(s), ['y', 'x']);
  });

  testWidgets('그만두면 순서 그대로', (t) async {
    final s = await _pump(t, [
      ClipItem(id: 'x', spec: _spec('x', modified: DateTime(2026, 3, 1))),
      ClipItem(id: 'y', spec: _spec('y', modified: DateTime(2026, 2, 1))),
    ]);
    await t.tap(find.text('찍은 날짜순'));
    await t.pump();
    await t.tap(find.text('그만두기'));
    await t.pump();
    expect(_order(s), ['x', 'y']);
  });
}
