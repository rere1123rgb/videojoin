// 업데이트한 뒤 처음 켤 때 바뀐 내용 보여 주기.
// - 판 정보의 items(바뀐 것)를 읽는다(빈 줄 빼고 10개까지, 없어도 된다).
// - 새 판으로 바꾸기 직전에 적어 두고, 그 판이 켜지면 읽고 지운다(다른 판이면 버림).
// - 창에 알림 문구·바뀐 것·되살린 목록이 보이고, 체크박스로 끌 수 있다(기본 켬, 기억).
//
//   flutter test test/whats_new_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/updater.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/update_dialog.dart';

Map<String, Object?> manifestJson({Object? items}) => {
  'version': 202612141200,
  'date': '2026.12.14',
  'note': '버그를 수정했습니다',
  'items': ?items,
  'app': {'url': 'https://x/app.zip', 'size': 10, 'sha256': 'a' * 64},
  'ffmpeg': {
    'url': 'https://x/ff.zip',
    'size': 10,
    'sha256': 'a' * 64,
    'id': 'b' * 64,
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('판 정보의 바뀐 것: 빈 줄 빼고 10개까지, 없으면 빈 목록', () {
    final m = UpdateManifest.parse(
      jsonEncode(
        manifestJson(
          items: ['  인증서 문제  ', '', 3, ...List.generate(12, (i) => '줄$i')],
        ),
      ),
    )!;
    expect(m.items.first, '인증서 문제');
    expect(m.items, hasLength(UpdateManifest.maxItems));
    expect(UpdateManifest.parse(jsonEncode(manifestJson()))!.items, isEmpty);
  });

  test('적어 둔 바뀐 내용은 그 판에서만 한 번 읽히고 지워진다', () async {
    final dir = Directory.systemTemp.createTempSync('vj_wn');
    final path = p.join(dir.path, 'whatsnew.json');
    final s = AppState();
    final m = UpdateManifest.parse(
      jsonEncode(manifestJson(items: ['인증서 문제'])),
    )!;

    s.saveWhatsNew(m, path: path);
    final wn = s.takeWhatsNew(path: path, build: m.version)!;
    expect(wn.note, '버그를 수정했습니다');
    expect(wn.items, ['인증서 문제']);
    expect(File(path).existsSync(), isFalse);
    expect(s.takeWhatsNew(path: path, build: m.version), isNull);

    // 되돌린 옛 판으로 켜졌으면 보이지 않고 지운다.
    s.saveWhatsNew(m, path: path);
    expect(s.takeWhatsNew(path: path, build: 1), isNull);
    expect(File(path).existsSync(), isFalse);
    s.dispose();
  });

  testWidgets('창: 문구·바뀐 것·되살린 목록, 체크를 끄면 기억된다', (t) async {
    t.view.physicalSize = const Size(1400, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    late AppState s;
    await t.runAsync(() async {
      s = AppState();
      await s.init();
    });
    expect(s.updateShowNotes, isTrue);
    await t.pumpWidget(
      MaterialApp(
        home: UiScale(
          factor: 1.0,
          child: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () => showWhatsNewDialog(
                  ctx,
                  s,
                  const WhatsNew(
                    note: '버그를 수정했습니다',
                    items: ['일부 PC에서 업데이트 확인이 안 되던 문제'],
                  ),
                  restored: 3,
                  version: '2026.12.14',
                ),
                child: const Text('열기'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    expect(find.textContaining('업데이트했습니다'), findsOneWidget);
    expect(find.text('버그를 수정했습니다'), findsOneWidget);
    expect(find.text('일부 PC에서 업데이트 확인이 안 되던 문제'), findsOneWidget);
    expect(find.textContaining('영상 3개'), findsOneWidget);

    await t.tap(find.text('업데이트한 뒤 바뀐 내용 보여 주기'));
    await t.pump();
    expect(s.updateShowNotes, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('updateShowNotes'), isFalse);

    await t.tap(find.text('확인'));
    await t.pumpAndSettle();
    expect(find.text('버그를 수정했습니다'), findsNothing);
    s.dispose();
  });
}
