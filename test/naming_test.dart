// 자동 이름 / 저장 폴더 추론 검증.
//
//   flutter test test/naming_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/naming.dart';
import 'package:videojoin/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final root = Directory.current.path;
  final src = p.join(root, 'testdata', 'same_a.mp4');
  final sandbox = p.join(root, 'out', 'naming_test');

  /// 폴더를 만들고 그 안에 테스트 영상을 [count] 개 복사한다.
  List<String> makeFolder(String folderName, int count) {
    final dir = Directory(p.join(sandbox, folderName));
    dir.createSync(recursive: true);
    final made = <String>[];
    for (var i = 0; i < count; i++) {
      final f = p.join(dir.path, 'clip${i + 1}.mp4');
      File(src).copySync(f);
      made.add(f);
    }
    return made;
  }

  setUpAll(() {
    final d = Directory(sandbox);
    forceDeleteDir(d);
    d.createSync(recursive: true);
  });

  Future<AppState> ready() async {
    SharedPreferences.setMockInitialValues({});
    final s = AppState();
    await s.init();
    return s;
  }

  test('한 폴더에서 고르면 그 폴더 이름을 그대로 쓴다', () async {
    final s = await ready();
    await s.addPaths(makeFolder('가을 여행 2026', 3));

    // 접미사 기본값은 비어 있다.
    expect(s.nameSuffix, '');
    expect(p.basename(s.sourceFolder()!), '가을 여행 2026');
    expect(s.autoName, '가을 여행 2026');
    expect(s.effectiveOutputName, '가을 여행 2026');
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('여러 폴더면 가장 많이 온 폴더를 쓴다', () async {
    final s = await ready();
    final many = makeFolder('제주도', 4);
    final few = makeFolder('기타', 1);
    // 적은 쪽을 먼저 넣어도 다수결이 이겨야 한다.
    await s.addPaths([...few, ...many]);

    expect(p.basename(s.sourceFolder()!), '제주도');
    expect(s.autoName, '제주도');
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('같은 수면 목록 맨 위 영상의 폴더를 쓴다', () async {
    final s = await ready();
    final a = makeFolder('가가가', 2);
    final b = makeFolder('나나나', 2);
    await s.addPaths([...b, ...a]); // 맨 위는 '나나나'

    expect(p.basename(s.sourceFolder()!), '나나나');
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('접미사를 바꾸면 이름이 따라 바뀐다', () async {
    final s = await ready();
    await s.addPaths(makeFolder('여름휴가', 2));

    expect(s.autoName, '여름휴가');
    await s.setNameSuffix('_Merged');
    expect(s.autoName, '여름휴가_Merged');
    await s.setNameSuffix('');
    expect(s.autoName, '여름휴가');
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('폴더 이름에 쓸 수 없는 글자가 있으면 걸러낸다', () async {
    final s = await ready();
    // 폴더명에는 금지문자를 넣을 수 없으므로 접미사로 검사한다.
    await s.addPaths(makeFolder('보통폴더', 2));
    await s.setNameSuffix('_합침');
    expect(s.autoName.contains(RegExp(r'[\\/:*?"<>|]')), isFalse);
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('자동을 끄면 수동 이름이 쓰이고, 켤 때 값이 채워진다', () async {
    final s = await ready();
    await s.addPaths(makeFolder('봄나들이', 2));

    await s.setAutoNaming(false);
    // 끄는 순간 자동 이름이 편집 출발점으로 들어와야 한다.
    expect(s.outputName, '봄나들이');

    s.setOutputName('내가 지은 이름');
    expect(s.effectiveOutputName, '내가 지은 이름');

    await s.setAutoNaming(true);
    expect(s.effectiveOutputName, '봄나들이');
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('저장 폴더', () {
    test('직접 고르기 전에는 영상이 있던 폴더를 따라간다', () async {
      final s = await ready();
      final files = makeFolder('저장테스트', 2);
      await s.addPaths(files);

      expect(s.outputDirIsAuto, isTrue);
      expect(s.effectiveOutputDir, p.dirname(files.first));
      s.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('직접 고르면 그 폴더를 유지하고, 되돌릴 수 있다', () async {
      final s = await ready();
      final files = makeFolder('되돌리기', 2);
      await s.addPaths(files);
      final auto = s.effectiveOutputDir;

      final other = p.join(sandbox, '다른곳');
      Directory(other).createSync(recursive: true);
      await s.setOutputDir(other);

      expect(s.outputDirIsAuto, isFalse);
      expect(s.effectiveOutputDir, other);
      expect(s.canResetOutputDir, isTrue);

      s.resetOutputDirToSource();
      expect(s.effectiveOutputDir, auto);
      expect(s.outputDirIsAuto, isTrue);
      s.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('영상을 다른 폴더 것으로 바꾸면 저장 폴더도 따라간다', () async {
      final s = await ready();
      await s.addPaths(makeFolder('첫폴더', 2));
      final first = s.effectiveOutputDir;

      s.clearAll();
      await s.addPaths(makeFolder('둘째폴더', 3));

      expect(s.effectiveOutputDir, isNot(first));
      expect(p.basename(s.effectiveOutputDir), '둘째폴더');
      s.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  test('설정한 이름과 폴더가 실제 출력 경로에 반영된다', () async {
    final s = await ready();
    final files = makeFolder('최종확인', 2);
    await s.addPaths(files);

    final out = s.buildSettings()!;
    expect(out.outputName, '최종확인');
    expect(out.outputDir, p.dirname(files.first));
    expect(out.outputPath.endsWith(r'최종확인.mp4'), isTrue);
    expect(s.blockingIssue, isNull);
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('이름 규칙 엔진 보강', () {
    const r = NameRules();
    const noSep = NameRules(useSeparator: false);

    test('가운데에 넣으면 앞뒤로 사이 글자가 들어간다', () {
      final x = insertNameToken('AB', 1, 1, '날짜', r);
      expect(x.text, 'A_날짜_B');
      // 커서는 뒤쪽 사이 글자 앞.
      expect(x.cursor, 4);
    });

    test('사이 글자를 끄면 그대로 붙는다', () {
      final x = insertNameToken('AB', 1, 1, '날짜', noSep);
      expect(x.text, 'A날짜B');
      expect(x.cursor, 3);
    });

    test('문구가 사이 글자로 시작하면 또 넣지 않는다', () {
      expect(insertNameToken('여행', 2, 2, '_수정', r).text, '여행_수정');
      // 뒤가 이미 사이 글자면 뒤쪽은 넣지 않는다.
      expect(insertNameToken('A_B', 1, 1, '날짜', r).text, 'A_날짜_B');
    });

    test('끝에서 같은 것을 또 누르면 넣지 않는다', () {
      final a = insertNameToken('', 0, 0, '_수정', r);
      final b = insertNameToken(a.text, a.cursor, a.cursor, '_수정', r);
      expect(b.text, a.text);
    });

    test('선택한 글자는 바꿔 넣는다', () {
      expect(insertNameToken('A가나B', 1, 3, '날짜', r).text, 'A_날짜_B');
    });

    test('커서가 범위 밖이면 맨 끝', () {
      expect(insertNameToken('AB', -1, -1, 'X', r).text, 'AB_X');
      expect(insertNameToken('AB', 9, 9, 'X', r).text, 'AB_X');
    });

    test('달을 넘는 범위', () {
      final label = dateLabel([
        DateTime(2026, 11, 30),
        DateTime(2026, 12, 2),
      ], 'YYYYMMDD');
      expect(label, '20261130-20261202');
      expect(
        dateLabel([DateTime(2026, 11, 30), DateTime(2026, 12, 2)], 'YYYY-MM-DD'),
        '2026-11-30~2026-12-02',
      );
      // 시각이 달라도 같은 날이면 하나.
      expect(
        dateLabel([DateTime(2026, 12, 2, 1), DateTime(2026, 12, 2, 23)], 'YYMMDD'),
        '261202',
      );
      expect(dateLabel([], 'YYYYMMDD'), isNull);
    });

    test('형식 견본', () {
      final d = DateTime(2026, 3, 4);
      expect([for (final f in NameRules.presets) formatDate(d, f)], [
        '20260304',
        '2026-03-04',
        '2026.03.04',
        '260304',
        '2026년 3월 4일',
      ]);
      expect(formatDate(d, 'yyyy/mm/dd'), '2026/03/04');
    });

    test('형식 검사', () {
      expect(dateFormatError(''), isNotNull);
      expect(dateFormatError('abc'), isNotNull);
      expect(dateFormatError('YYYY:MM'), isNotNull);
      expect(dateFormatError('YYYY-MM-DD'), isNull);
      expect(separatorError(''), isNotNull);
      expect(separatorError('abcd'), isNotNull);
      expect(separatorError('-'), isNull);
      expect(separatorError('/'), isNotNull);
    });

    test('날짜 자리와 순서', () {
      String f(NameRules x) =>
          composeAutoName(base: '폴더', suffix: '_합침', date: '20261204', rules: x);
      expect(f(r), '폴더_20261204_합침');
      expect(f(r.copyWith(suffixBeforeDate: true)), '폴더_합침_20261204');
      expect(f(r.copyWith(dateAtFront: true)), '20261204_폴더_합침');
      expect(f(noSep), '폴더20261204_합침');
    });

    test('저장했다가 읽으면 같다, 깨진 값은 기본값', () {
      const x = NameRules(
        dateFormat: 'YYYY.MM.DD',
        dateAtFront: true,
        useSeparator: false,
        separator: '-',
        phrases: [],
      );
      expect(NameRules.fromJsonString(x.toJsonString()), x);
      expect(NameRules.fromJsonString(null), NameRules.defaults);
      expect(NameRules.fromJsonString('쓰레기'), NameRules.defaults);
      expect(NameRules.fromJsonString('[1,2]'), NameRules.defaults);
      final g = NameRules.fromJsonString(
        '{"dateFormat":5,"separator":"/","phrases":[1,"","  ","a/b","_ok"]}',
      );
      expect(g.dateFormat, 'YYYYMMDD');
      expect(g.separator, '_');
      expect(g.phrases, ['_ok']);
    });
  });
}
