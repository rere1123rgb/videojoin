// 업데이트 뒤 '바뀐 내용' 창과 업데이트 창을 실제 한글 글꼴로 그려 PNG 로 남긴다.
// 눈으로 확인하기 위한 것이라 평소 테스트에서는 건너뛴다.
//
//   $env:VJ_SNAPSHOT_DIR = 'C:\some\dir'; flutter test test/visual/whats_new_snapshot_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/updater.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/update_dialog.dart';

final _outDir = Platform.environment['VJ_SNAPSHOT_DIR'];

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
  for (final fam in ['Malgun Gothic', 'FlutterTest', 'Roboto', 'Segoe UI']) {
    await _loadFont(fam, ['$win\\malgun.ttf', '$win\\malgunbd.ttf']);
  }
  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ??
      p.dirname(p.dirname(Platform.resolvedExecutable));
  await _loadFont('MaterialIcons', [
    p.join(flutterRoot, 'bin', 'cache', 'artifacts', 'material_fonts',
        'MaterialIcons-Regular.otf'),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = _outDir == null ? 'VJ_SNAPSHOT_DIR 가 없어서 건너뜀' : null;

  for (final (w, h, scale, tag) in const [
    (1600.0, 1000.0, 1.0, 'normal'),
    (1280.0, 720.0, 1.0, 'small'),
  ]) {
    for (final which in ['whatsnew', 'available']) {
      testWidgets('스냅샷 $which $tag', (t) async {
        SharedPreferences.setMockInitialValues({});
        await _loadFonts();
        t.view.physicalSize = Size(w, h);
        t.view.devicePixelRatio = 1.0;
        addTearDown(t.view.reset);
        late AppState s;
        await t.runAsync(() async {
          s = AppState();
          await s.init();
        });
        s.updateCheck = UpdateCheck.available;
        s.updateManifest = UpdateManifest.parse(jsonEncode({
          'version': 202612141200,
          'date': '2026.12.14',
          'note': '버그를 수정했습니다',
          'items': ['일부 PC에서 새 버전 확인이 되지 않던 문제'],
          'app': {'url': 'https://x/a.zip', 'size': 10, 'sha256': 'a' * 64},
          'ffmpeg': {
            'url': 'https://x/f.zip', 'size': 10, 'sha256': 'a' * 64,
            'id': 'b' * 64,
          },
        }));
        final key = GlobalKey();
        await t.pumpWidget(RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: (() {
              final t = buildAppTheme(scale);
              return t.copyWith(
                textTheme: t.textTheme.apply(fontFamily: 'Malgun Gothic'),
              );
            })(),
            debugShowCheckedModeBanner: false,
            home: UiScale(
              factor: scale,
              child: Builder(
                builder: (ctx) => Scaffold(
                  backgroundColor: AppColors.bg,
                  body: Center(
                    child: TextButton(
                      onPressed: () => which == 'whatsnew'
                          ? showWhatsNewDialog(
                              ctx,
                              s,
                              const WhatsNew(
                                note: '버그를 수정했습니다',
                                items: ['일부 PC에서 새 버전 확인이 되지 않던 문제'],
                              ),
                              restored: 12,
                              version: '2026.12.14',
                            )
                          : showUpdateDialog(ctx, s, atStartup: true),
                      child: const Text('열기'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ));
        await t.tap(find.text('열기'));
        await t.pumpAndSettle();
        await t.runAsync(() async {
          final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final img = await b.toImage(pixelRatio: 1.0);
          final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
          File(p.join(_outDir!, '${which}_$tag.png'))
              .writeAsBytesSync(bytes!.buffer.asUint8List());
        });
        s.dispose();
      }, skip: skip != null);
    }
  }
}
