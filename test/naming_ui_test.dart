// 파일 이름 옵션(날짜 붙이기·끼워 넣기 버튼·형식 설정 창) 화면 검증.
//
//   flutter test test/naming_ui_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/naming.dart';
import 'package:videojoin/engine/still_finder.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/theme.dart';
import 'package:videojoin/ui/widgets/settings_panel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final testdata = p.join(Directory.current.path, 'testdata');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    StillFinder.cache.clear();
  });

  Future<AppState> ready({bool withClips = true}) async {
    final s = AppState();
    await s.init();
    expect(s.fatalError, isNull);
    await s.setUseGpu(false);
    if (withClips) {
      await s.addPaths([
        p.join(testdata, 'same_a.mp4'),
        p.join(testdata, 'same_b.mp4'),
      ]);
    }
    return s;
  }

  Widget host(AppState s) => MaterialApp(
    theme: buildAppTheme(1.0),
    home: UiScale(
      factor: 1.0,
      child: Scaffold(
        body: ListenableBuilder(
          listenable: s,
          builder: (_, _) =>
              SingleChildScrollView(child: OutputPanel(state: s)),
        ),
      ),
    ),
  );

  void bigView(WidgetTester t) {
    t.view.physicalSize = const Size(1200, 2000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
  }

  TextEditingController nameField(WidgetTester t) =>
      t.widget<TextField>(find.byType(TextField).first).controller!;

  bool checked(WidgetTester t, String key) => t
      .widget<Checkbox>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(Checkbox),
        ),
      )
      .value!;

  group('자동 이름의 날짜', () {
    testWidgets('둘 중 하나만 고르고, 이름에 날짜가 들어간다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async {
        s = await ready();
        await s.setAutoNaming(true);
      });
      await tester.pumpWidget(host(s));
      expect(find.text('찍은 날짜 붙이기'), findsOneWidget);
      expect(find.text('수정한 날짜 붙이기'), findsOneWidget);
      expect(checked(tester, 'name-date-shot'), isFalse);
      expect(checked(tester, 'name-date-modified'), isFalse);

      final shot = s.nameDateText(NameDate.shot)!;
      await tester.tap(find.byKey(const ValueKey('name-date-shot')));
      await tester.pump();
      expect(s.autoNameDate, NameDate.shot);
      expect(checked(tester, 'name-date-shot'), isTrue);
      expect(s.effectiveOutputName, contains(shot));
      expect(find.text(s.effectiveOutputName), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('name-date-modified')));
      await tester.pump();
      expect(s.autoNameDate, NameDate.modified);
      expect(checked(tester, 'name-date-shot'), isFalse);
      expect(checked(tester, 'name-date-modified'), isTrue);

      // 같은 것을 다시 누르면 꺼진다.
      await tester.tap(find.byKey(const ValueKey('name-date-modified')));
      await tester.pump();
      expect(s.autoNameDate, NameDate.none);
      expect(s.effectiveOutputName, isNot(contains(shot)));
      s.dispose();
    });

    testWidgets('맨 앞에로 바꾸면 글자와 이름이 따라 바뀐다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async {
        s = await ready();
        await s.setAutoNaming(true);
        await s.setAutoNameDate(NameDate.shot);
        await s.setNameRules(const NameRules(dateAtFront: true));
      });
      await tester.pumpWidget(host(s));
      expect(find.text('찍은 날짜 붙이기'), findsOneWidget);
      expect(s.effectiveOutputName, startsWith(s.nameDateText(NameDate.shot)!));
      s.dispose();
    });
  });

  group('직접 짓기 버튼', () {
    testWidgets('커서 자리에 넣고, 같은 자리에서 또 눌러도 겹치지 않는다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async {
        s = await ready();
        await s.setAutoNaming(false);
        s.setOutputName('여행');
      });
      await tester.pumpWidget(host(s));
      final c = nameField(tester);
      final date = s.nameDateText(NameDate.shot)!;

      // 칸에 커서를 둔 적이 없으면 맨 끝에 들어간다.
      expect(c.selection.isValid, isFalse);
      await tester.tap(find.byKey(const ValueKey('ins-shot')));
      await tester.pump();
      expect(c.text, '여행_$date');
      expect(s.outputName, c.text);
      expect(c.selection.baseOffset, c.text.length);

      // 같은 자리에서 또 누름 → 그대로.
      await tester.tap(find.byKey(const ValueKey('ins-shot')));
      await tester.pump();
      expect(c.text, '여행_$date');

      // 커서를 옮기면 다시 넣을 수 있다(맨 앞).
      c.selection = const TextSelection.collapsed(offset: 0);
      await tester.tap(find.byKey(const ValueKey('ins-shot')));
      await tester.pump();
      expect(c.text, '${date}_여행_$date');
      expect(s.outputName, c.text);

      // 문구 버튼: 맨 끝에서.
      c.selection = TextSelection.collapsed(offset: c.text.length);
      await tester.tap(find.byKey(const ValueKey('ins-phrase-0')));
      await tester.pump();
      expect(c.text, endsWith('_수정'));
      expect(s.outputName, c.text);
      s.dispose();
    });

    testWidgets('영상이 없으면 날짜·폴더 버튼이 눌리지 않는다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async {
        s = await ready(withClips: false);
        await s.setAutoNaming(false);
        s.setOutputName('가');
      });
      await tester.pumpWidget(host(s));
      await tester.tap(find.byKey(const ValueKey('ins-shot')));
      await tester.tap(find.byKey(const ValueKey('ins-modified')));
      await tester.tap(find.byKey(const ValueKey('ins-folder')));
      await tester.pump();
      expect(s.outputName, '가');
      // 문구는 영상 없이도 들어간다.
      await tester.tap(find.byKey(const ValueKey('ins-phrase-1')));
      await tester.pump();
      expect(s.outputName, '가_통합');
      s.dispose();
    });

    testWidgets('문구가 하나도 없으면 문구 버튼이 없다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async {
        s = await ready();
        await s.setAutoNaming(false);
        await s.setNameRules(const NameRules(phrases: []));
      });
      await tester.pumpWidget(host(s));
      expect(find.byKey(const ValueKey('ins-phrase-0')), findsNothing);
      expect(find.text('_수정'), findsNothing);
      expect(find.byKey(const ValueKey('ins-shot')), findsOneWidget);
      expect(find.text('형식 설정'), findsOneWidget);
      s.dispose();
    });
  });

  group('형식 설정 창', () {
    testWidgets('고친 값이 저장되고 다시 읽힌다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async {
        s = await ready();
        await s.setAutoNaming(false);
      });
      await tester.pumpWidget(host(s));
      await tester.tap(find.text('형식 설정'));
      await tester.pumpAndSettle();
      expect(find.text('이름 형식 설정'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('fmt-YYYY-MM-DD')));
      await tester.tap(find.byKey(const ValueKey('pos-front')));
      await tester.tap(find.byKey(const ValueKey('sep-check')));
      await tester.pump();
      // 지우기(첫 문구) 후 새 문구 추가
      await tester.tap(find.byKey(const ValueKey('phrase-del-0')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('phrase-field')),
        ' _최종 ',
      );
      await tester.pump();
      await tester.tap(find.text('추가'));
      await tester.pump();
      expect(find.text('_최종'), findsOneWidget);

      await tester.tap(find.text('저장'));
      await tester.pumpAndSettle();
      expect(find.text('이름 형식 설정'), findsNothing);

      final r = s.nameRules;
      expect(r.dateFormat, 'YYYY-MM-DD');
      expect(r.dateAtFront, isTrue);
      expect(r.useSeparator, isFalse);
      expect(r.phrases, ['_통합', '_최종']);

      final prefs = await tester.runAsync(SharedPreferences.getInstance);
      final saved = NameRules.fromJsonString(prefs!.getString('nameRules'));
      expect(saved, r);
      expect(jsonDecode(prefs.getString('nameRules')!)['phrases'], [
        '_통합',
        '_최종',
      ]);
      s.dispose();
    });

    testWidgets('잘못된 값은 저장을 막고, 취소하면 그대로다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async => s = await ready());
      await tester.pumpWidget(host(s));
      await tester.tap(find.text('형식 설정'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('fmt-field')), '글자만');
      await tester.pump();
      FilledButton save() =>
          tester.widget<FilledButton>(find.widgetWithText(FilledButton, '저장'));
      expect(save().onPressed, isNull);

      await tester.enterText(
        find.byKey(const ValueKey('fmt-field')),
        'YYYY_MM_DD',
      );
      await tester.pump();
      expect(save().onPressed, isNotNull);

      await tester.enterText(find.byKey(const ValueKey('sep-field')), '');
      await tester.pump();
      expect(save().onPressed, isNull);

      await tester.tap(find.text('취소'));
      await tester.pumpAndSettle();
      expect(s.nameRules, NameRules.defaults);
      s.dispose();
    });

    testWidgets('기본값으로 되돌린다', (tester) async {
      bigView(tester);
      late AppState s;
      await tester.runAsync(() async {
        s = await ready();
        await s.setNameRules(
          const NameRules(dateFormat: 'D일', dateAtFront: true, phrases: []),
        );
      });
      await tester.pumpWidget(host(s));
      await tester.tap(find.text('형식 설정'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('기본값으로'));
      await tester.pump();
      await tester.tap(find.text('저장'));
      await tester.pumpAndSettle();
      expect(s.nameRules, NameRules.defaults);
      s.dispose();
    });
  });
}
