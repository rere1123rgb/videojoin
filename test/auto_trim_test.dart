// 처음·끝 자동 다듬기 판단(engine/auto_trim.dart). 만든 잰 값으로만 시험한다.
//
//   flutter test test/auto_trim_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:videojoin/engine/auto_trim.dart';
import 'package:videojoin/engine/still_finder.dart';

/// 1초마다 키프레임. [kind] 가 t 초의 상태를 정한다: 'm' 움직임, 's' 멈춤, 'd' 까만 화면.
List<StillSample> _samples(int n, String Function(int t) kind) => [
  for (var t = 0; t < n; t++)
    switch (kind(t)) {
      's' => StillSample(t.toDouble(), 0.3, 120),
      'd' => StillSample(t.toDouble(), 0, 5),
      _ => StillSample(t.toDouble(), 20, 120),
    },
];

void main() {
  test('앞 까만 화면 3초 + 뒤 멈춘 화면 10초', () {
    // 0~3 까만 화면, 4 부터 움직임, 50~60 멈춤.
    final s = _samples(61, (t) {
      if (t <= 3) return 'd';
      if (t >= 51) return 's';
      return 'm';
    });
    final c = autoTrimCuts(s, 60.5)!;
    // 0~3 은 까만 화면끼리라 3초에서 자른다(움직이기 시작한 4초 앞).
    expect(c.cutStart, closeTo(3, 1e-9));
    // 51 은 50 과 같다 → 50 부터 끝(60.5)까지.
    expect(c.cutEnd, closeTo(10.5, 1e-9));
  });

  test('움직임 쪽으로 파고들지 않는다(애매하면 남긴다)', () {
    final s = _samples(30, (t) => t <= 5 ? 's' : 'm');
    final c = autoTrimCuts(s, 30)!;
    // 1~5 는 앞과 같음 → [0,5] 멈춤. 6 은 5 와 다름 → 5 에서 자른다.
    expect(c.cutStart, closeTo(5, 1e-9));
    expect(c.cutEnd, 0);
  });

  test('짧은 움직임(3초 이하)은 이어 붙여 계속 뺀다', () {
    // 0~4 멈춤, 5~6 잠깐 움직임, 7~12 멈춤, 그 뒤 움직임.
    final s = _samples(40, (t) {
      if (t <= 4) return 's';
      if (t <= 6) return 'm';
      if (t <= 12) return 's';
      return 'm';
    });
    final c = autoTrimCuts(s, 40)!;
    expect(c.cutStart, closeTo(12, 1e-9));
  });

  test('긴 움직임에서는 멈춘다', () {
    // 0~4 멈춤, 5~14 움직임(10초), 15~25 멈춤, 그 뒤 움직임.
    final s = _samples(40, (t) {
      if (t <= 4) return 's';
      if (t <= 14) return 'm';
      if (t <= 25) return 's';
      return 'm';
    });
    final c = autoTrimCuts(s, 40)!;
    expect(c.cutStart, closeTo(4, 1e-9));
    expect(c.cutEnd, 0);
  });

  test('처음부터 움직이면 앞은 그대로(중간 멈춤은 건드리지 않는다)', () {
    final s = _samples(60, (t) => t >= 20 && t <= 40 ? 's' : 'm');
    expect(autoTrimCuts(s, 60), isNull);
  });

  test('전부 멈춘·까만 화면이면 손대지 않는다', () {
    expect(autoTrimCuts(_samples(30, (_) => 's'), 30), isNull);
    expect(autoTrimCuts(_samples(30, (_) => 'd'), 30), isNull);
    expect(autoTrimCuts(_samples(30, (t) => t < 15 ? 'd' : 's'), 30), isNull);
  });

  test('뺄 곳이 없으면 null', () {
    expect(autoTrimCuts(_samples(30, (_) => 'm'), 30), isNull);
    expect(autoTrimCuts(const [], 30), isNull);
    expect(autoTrimCuts(_samples(1, (_) => 's'), 1), isNull);
  });

  test('1초가 안 되면 그쪽은 빼지 않는다', () {
    // 0.5초마다 키프레임, 앞 0~0.5 만 멈춤.
    final s = [
      const StillSample(0, 0, 120),
      const StillSample(0.5, 0.2, 120),
      for (var i = 2; i < 40; i++) StillSample(i * 0.5, 20, 120),
    ];
    expect(autoTrimCuts(s, 20), isNull);
  });

  test('짧은 영상: 남는 것이 1초가 안 되면 손대지 않는다', () {
    // 0~2 멈춤, 3 에서 잠깐 움직임, 3~4 멈춤.
    final ok = autoTrimCuts(_samples(5, (t) => t == 3 ? 'm' : 's'), 4);
    // 멈춤 [0,2],[3,4] 사이 1초는 다리로 이어져 한 덩어리 → 전부 멈춘 것.
    expect(ok, isNull);

    // 4초 영상에서 앞 2초 멈춤 + 뒤 1.5초 멈춤 → 0.5초만 남음 → 손대지 않는다.
    final s = [
      const StillSample(0, 0, 120),
      const StillSample(1, 0.2, 120),
      const StillSample(2, 0.2, 120),
      const StillSample(2.5, 20, 120),
      const StillSample(6, 20, 120),
    ];
    // 위는 움직임이 길어 다리가 안 놓인다: 앞 [0,2] 만.
    expect(autoTrimCuts(s, 6)!.cutStart, closeTo(2, 1e-9));
    expect(autoTrimCuts(s, 2.6), isNull, reason: '남는 것이 0.6초');
  });

  test('마지막 키프레임 뒤도 멈춰 있던 것으로 본다(영상 끝까지)', () {
    final s = _samples(20, (t) => t >= 10 ? 's' : 'm');
    final c = autoTrimCuts(s, 21.7)!;
    expect(c.cutStart, 0);
    // 10 은 9 와 같음 → 9 부터 끝까지.
    expect(c.cutEnd, closeTo(21.7 - 9, 1e-9));
  });
}
