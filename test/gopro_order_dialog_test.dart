// [이름순]: 고프로 이름이면 '녹화별로 묶기'를 위에 두고 묻는다.
//
//   flutter test test/gopro_order_dialog_test.dart

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/widgets/clip_list.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('녹화별로 묶기를 고르면 녹화 번호 순으로 놓인다', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1280, 900);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);

    final dir = Directory.systemTemp.createTempSync('vj_gopro');
    late AppState s;
    await t.runAsync(() async {
      s = AppState();
      await s.init();
      final files = <String>[];
      for (final n in ['GX010139', 'GX010140', 'GX020139']) {
        final f = p.join(dir.path, '$n.MP4');
        File(p.join('testdata', 'same_a.mp4')).copySync(f);
        files.add(f);
      }
      await s.addPaths(files);
    });
    await t.pumpWidget(
      MaterialApp(
        home: UiScale(
          factor: 1,
          child: Scaffold(
            body: SingleChildScrollView(child: ClipList(state: s)),
          ),
        ),
      ),
    );
    await t.pump();
    await t.tap(find.text('이름순'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));

    expect(find.textContaining('날짜별로 묶기'), findsNothing);
    expect(
      t.getTopLeft(find.text('녹화별로 묶기 (고프로 방식)')).dy,
      lessThan(t.getTopLeft(find.text('이름 그대로')).dy),
    );
    await t.tap(find.text('녹화별로 묶기 (고프로 방식)'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(
      [for (final c in s.clips) c.spec.fileName],
      ['GX010139.MP4', 'GX020139.MP4', 'GX010140.MP4'],
    );
    s.dispose();
    await t.runAsync(() async {
      try {
        dir.deleteSync(recursive: true);
      } on Object {
        // 아직 읽는 중이면 임시 폴더에 남는다.
      }
    });
  });
}
