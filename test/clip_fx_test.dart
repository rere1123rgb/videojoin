// 구간 효과(clip_fx.dart)와 그것이 모델·계획·명령에 미치는 영향 검증. ffmpeg 을 돌리지 않는다.
//
//   flutter test test/clip_fx_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:videojoin/engine/clip_fx.dart';
import 'package:videojoin/engine/executor.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/rational.dart';
import 'package:videojoin/engine/transition_style.dart';
import 'package:videojoin/engine/transitions.dart';

VideoSpec _spec(String id, double duration) => VideoSpec(
      path: 'C:\\v\\$id.mp4',
      fileSize: 1000000,
      fileModified: DateTime(2024, 1, 1),
      fileCreated: DateTime(2024, 1, 1),
      rawWidth: 1920,
      rawHeight: 1080,
      durationSec: duration,
      videoCodec: 'h264',
      pixFmt: 'yuv420p',
      hasAudio: true,
      audioCodec: 'aac',
      audioSampleRate: 48000,
      audioChannels: 2,
    );

ClipItem _clip(String id, double duration,
        {ClipEdit edit = ClipEdit.none, int rot = 0}) =>
    ClipItem(id: id, spec: _spec(id, duration), edit: edit, userRotation: rot);

OutputSettings _s({
  bool smooth = false,
  TransitionStyle style = TransitionStyle.dipBlack,
  TransitionLength length = TransitionLength.normal,
}) =>
    OutputSettings(
      lossless: false,
      width: 1920,
      height: 1080,
      frameRate: const Rational(30, 1),
      videoBitrate: 8000000,
      smoothTransitions: smooth,
      transitionStyle: style,
      transitionLength: length,
      outputDir: r'C:\out',
      outputName: 'x',
    );

List<double> _steps(double sp) => [
      for (final e in Executor.atempoChain(sp)) double.parse(e.split('=')[1]),
    ];

Span<T> _sp<T>(double a, double b, T v) => Span(TimeRange(a, b), v);

void main() {
  group('setSpan / clearSpan', () {
    test('같은 종류는 겹친 부분을 덮고 양쪽을 남긴다(분할)', () {
      final l = setSpan<double>([_sp(0, 10, 2.0)], const TimeRange(4, 6), 4.0);
      expect(l, [_sp(0, 4, 2.0), _sp(4, 6, 4.0), _sp(6, 10, 2.0)]);
    });

    test('같은 값이 맞닿으면 하나로 합친다', () {
      var l = setSpan<double>([], const TimeRange(0, 2), 2.0);
      l = setSpan(l, const TimeRange(2, 5), 2.0);
      expect(l, [_sp(0, 5, 2.0)]);
      // 다른 값이면 합치지 않는다.
      l = setSpan(l, const TimeRange(5, 6), 3.0);
      expect(l.length, 2);
    });

    test('완전히 덮이면 사라진다', () {
      final l = setSpan<int>([_sp(2, 3, 90)], const TimeRange(1, 5), 180);
      expect(l, [_sp(1, 5, 180)]);
    });

    test('clearSpan 은 걸친 구간을 잘라 남긴다', () {
      final l = clearSpan<double>(
          [_sp(0, 4, 2.0), _sp(6, 10, 3.0)], const TimeRange(3, 8));
      expect(l, [_sp(0, 3, 2.0), _sp(8, 10, 3.0)]);
    });

    test('clearSpan 은 맞닿기만 한 구간은 건드리지 않는다', () {
      final l = clearSpan<double>([_sp(0, 4, 2.0)], const TimeRange(4, 6));
      expect(l, [_sp(0, 4, 2.0)]);
    });

    test('clearSpan 에서 남는 조각이 kMinSpanSec 보다 짧으면 버린다', () {
      final l = clearSpan<double>([_sp(0, 4, 2.0)], const TimeRange(0.05, 3.95));
      expect(l, isEmpty);
    });

    test('kMinSpanSec 보다 짧은 구간은 만들지 않는다', () {
      final l = setSpan<double>([], TimeRange(1, 1 + kMinSpanSec / 2), 2.0);
      expect(l, isEmpty);
      // 기존 것은 지워지되 새로 만들지 않는다.
      final l2 = setSpan<double>(
          [_sp(0, 4, 2.0)], TimeRange(1, 1 + kMinSpanSec / 2), 3.0);
      expect(l2.every((s) => s.value == 2.0), isTrue);
    });

    test('spanAt: 시작 포함, 끝 미포함, 밖은 null', () {
      final l = [_sp(1, 2, 5)];
      expect(spanAt(l, 1), 5);
      expect(spanAt(l, 1.99), 5);
      expect(spanAt(l, 2), isNull);
      expect(spanAt(l, 0.5), isNull);
    });
  });

  group('fxAt', () {
    test('구간 안은 구간 값, 밖은 영상 전체 값', () {
      final e = ClipEdit(
        volume: VolumeLevel.low,
        speed: 2.0,
        brightness: BrightnessLevel.darker,
        volumeAt: [_sp(1, 2, VolumeLevel.mute)],
        speedAt: [_sp(1, 2, 4.0)],
        rotationAt: [_sp(3, 4, 90)],
      );
      final inside = e.fxAt(1.5, 180);
      expect(inside.volume, VolumeLevel.mute);
      expect(inside.speed, 4.0);
      expect(inside.brightness, BrightnessLevel.darker); // 다른 종류는 전체 값
      expect(inside.rotation, 180);
      final outside = e.fxAt(0.5, 180);
      expect(outside.volume, VolumeLevel.low);
      expect(outside.speed, 2.0);
      expect(e.fxAt(3.5, 180).rotation, 90);
    });
  });

  group('pieces', () {
    test('효과가 없으면 남긴 구간마다 조각 하나', () {
      final c = _clip('a', 10,
          edit: const ClipEdit(keep: [TimeRange(0, 3), TimeRange(5, 8)]));
      final ps = c.pieces;
      expect(ps.length, 2);
      expect(ps[0].range, const TimeRange(0, 3));
      expect(ps[1].range, const TimeRange(5, 8));
      expect(ps.every((p) => p.seamBefore && p.seamAfter), isTrue);
      expect(ps.every((p) => p.fx.isDefault), isTrue);
    });

    test('자르지 않고 효과도 없으면 전체 한 조각', () {
      final ps = _clip('a', 10).pieces;
      expect(ps.length, 1);
      expect(ps.first.range, const TimeRange(0, 10));
    });

    test('남긴 구간 안의 구간 효과는 3조각, 바깥 조각에만 이음매', () {
      final c = _clip('a', 10,
          edit: ClipEdit(
            keep: const [TimeRange(0, 10)],
            brightnessAt: [_sp(4, 6, BrightnessLevel.brightest)],
          ));
      final ps = c.pieces;
      expect(ps.length, 3);
      expect(ps[0].range, const TimeRange(0, 4));
      expect(ps[1].range, const TimeRange(4, 6));
      expect(ps[2].range, const TimeRange(6, 10));
      expect(ps[1].fx.brightness, BrightnessLevel.brightest);
      expect([ps[0].seamBefore, ps[0].seamAfter], [true, false]);
      expect([ps[1].seamBefore, ps[1].seamAfter], [false, false]);
      expect([ps[2].seamBefore, ps[2].seamAfter], [false, true]);
    });

    test('빠진 틈을 가로지르는 구간 효과는 남긴 구간마다 잘린다', () {
      final c = _clip('a', 10,
          edit: ClipEdit(
            keep: const [TimeRange(0, 4), TimeRange(6, 10)],
            speedAt: [_sp(3, 7, 2.0)],
          ));
      final ps = c.pieces;
      expect(ps.map((p) => p.range).toList(), const [
        TimeRange(0, 3),
        TimeRange(3, 4),
        TimeRange(6, 7),
        TimeRange(7, 10),
      ]);
      expect(ps.map((p) => p.fx.speed).toList(), [1.0, 2.0, 2.0, 1.0]);
      // 첫 남긴 구간: 이음매는 바깥쪽만.
      expect([ps[0].seamBefore, ps[0].seamAfter], [true, false]);
      expect([ps[1].seamBefore, ps[1].seamAfter], [false, true]);
      expect([ps[2].seamBefore, ps[2].seamAfter], [true, false]);
      expect([ps[3].seamBefore, ps[3].seamAfter], [false, true]);
    });

    test('효과가 같은 이웃 조각은 합친다(다른 종류 효과의 경계)', () {
      // 속도 구간이 1~3, 소리 구간이 2~4 → 경계 1,2,3,4. 소리 구간 2~4 의 조각은
      // (2~3: 4배+무음), (3~4: 무음) 으로 달라 안 합쳐지지만 0~1 / 4~10 은 그대로.
      // 같은 값 두 구간이 맞닿은 경우(경계만 있고 fx 동일)를 직접 만든다.
      final c = _clip('a', 10,
          edit: ClipEdit(
            keep: const [TimeRange(0, 10)],
            volumeAt: [_sp(2, 4, VolumeLevel.mute)],
            brightnessAt: [_sp(4, 6, BrightnessLevel.brightest)],
            // 2~4 와 4~6 의 속도 값이 같고 다른 종류는 경계에서 바뀐다
            speedAt: [_sp(2, 4, 2.0), _sp(4, 6, 2.0)],
          ));
      final ps = c.pieces;
      // 2~4(무음·2배), 4~6(밝게·2배) 는 fx 가 달라 별개. 0~2 와 6~10 은 기본.
      expect(ps.length, 4);
      // 경계만 있고 효과가 같으면 합쳐지는지: 속도만 두 구간(값 같음, 직접 구성).
      final c2 = _clip('a', 10,
          edit: ClipEdit(
            keep: const [TimeRange(0, 10)],
            speedAt: [_sp(2, 4, 2.0), _sp(4, 6, 2.0)],
          ));
      final ps2 = c2.pieces;
      expect(ps2.length, 3);
      expect(ps2[1].range, const TimeRange(2, 6));
      expect([ps2[1].seamBefore, ps2[1].seamAfter], [false, false]);
    });

    test('effectiveDuration: 영상 전체 속도', () {
      expect(_clip('a', 10, edit: const ClipEdit(speed: 2.0)).effectiveDuration,
          closeTo(5, 1e-9));
      expect(_clip('a', 10, edit: const ClipEdit(speed: 0.5)).effectiveDuration,
          closeTo(20, 1e-9));
      expect(
          _clip('a', 10,
                  edit: const ClipEdit(keep: [TimeRange(2, 6)], speed: 2.0))
              .effectiveDuration,
          closeTo(2, 1e-9));
    });

    test('effectiveDuration: 구간 속도 / 효과 없으면 원래 길이', () {
      expect(_clip('a', 10).effectiveDuration, 10);
      final c = _clip('a', 10,
          edit: ClipEdit(speedAt: [_sp(1, 3, 4.0)])); // 2초 → 0.5초
      expect(c.effectiveDuration, closeTo(8 + 0.5, 1e-9));
      // 영상 전체 2배 + 구간 4배(구간이 전체 값을 덮는다)
      final c2 = _clip('a', 10,
          edit: ClipEdit(speed: 2.0, speedAt: [_sp(0, 4, 4.0)]));
      expect(c2.effectiveDuration, closeTo(1 + 3, 1e-9));
    });
  });

  group('ClipEdit JSON / 서명 / isDefault', () {
    final full = ClipEdit(
      keep: const [TimeRange(0, 5), TimeRange(6, 9)],
      volume: VolumeLevel.low,
      brightness: BrightnessLevel.darker,
      speed: 1.5,
      volumeAt: [_sp(1, 2, VolumeLevel.mute)],
      brightnessAt: [_sp(2, 3, BrightnessLevel.brightest)],
      speedAt: [_sp(3, 4, 4.0)],
      rotationAt: [_sp(6, 8, 90)],
    );

    test('네 종류 구간 효과가 JSON 왕복 후 같다', () {
      final back = ClipEdit.fromJson(full.toJson());
      expect(back, full);
      expect(back.volumeAt, full.volumeAt);
      expect(back.brightnessAt, full.brightnessAt);
      expect(back.speedAt, full.speedAt);
      expect(back.rotationAt, full.rotationAt);
      expect(back.speed, 1.5);
    });

    test('잘못된 값은 버린다', () {
      final back = ClipEdit.fromJson({
        'speed': 1000,
        'speedAt': [
          {'s': 0, 'e': 1, 'v': 0.1}, // 너무 느림
          {'s': 1, 'e': 2, 'v': 101}, // 너무 빠름
          {'s': 2, 'e': 3, 'v': 'fast'},
          {'s': 3, 'e': 4, 'v': 2.0}, // 유일하게 유효
        ],
        'rotationAt': [
          {'s': 0, 'e': 1, 'v': 45},
          {'s': 1, 'e': 2, 'v': 90.5},
          {'s': 2, 'e': 3, 'v': 270},
        ],
        'volumeAt': [
          {'s': 0, 'e': 1, 'v': 'loudest-ever'},
          {'s': 2, 'e': 1, 'v': 'mute'}, // 끝이 시작보다 앞
          'junk',
        ],
        'brightnessAt': 'not a list',
      });
      expect(back.speed, 1.0);
      expect(back.speedAt, [_sp(3, 4, 2.0)]);
      expect(back.rotationAt, [_sp(2, 3, 270)]);
      expect(back.volumeAt, isEmpty);
      expect(back.brightnessAt, isEmpty);
    });

    test('새 키가 없는 옛 JSON 은 그대로 읽힌다', () {
      final back = ClipEdit.fromJson({
        'keep': [
          {'s': 1.0, 'e': 3.0}
        ],
        'volume': 'mute',
      });
      expect(back.keep, [const TimeRange(1, 3)]);
      expect(back.volume, VolumeLevel.mute);
      expect(back.speed, 1.0);
      expect(back.hasRangeFx, isFalse);
      expect(ClipEdit.fromJson(null), ClipEdit.none);
      expect(ClipEdit.none.toJson(), isEmpty);
    });

    test('구간 효과가 바뀌면 signature 도 바뀐다', () {
      final base = ClipEdit(speedAt: [_sp(1, 2, 2.0)]);
      final sigs = <String>{
        ClipEdit.none.signature,
        base.signature,
        ClipEdit(speedAt: [_sp(1, 2, 3.0)]).signature,
        ClipEdit(speedAt: [_sp(1, 2.5, 2.0)]).signature,
        ClipEdit(brightnessAt: [_sp(1, 2, BrightnessLevel.brightest)]).signature,
        ClipEdit(volumeAt: [_sp(1, 2, VolumeLevel.mute)]).signature,
        ClipEdit(rotationAt: [_sp(1, 2, 90)]).signature,
        const ClipEdit(speed: 2.0).signature,
      };
      expect(sigs.length, 8);
    });

    test('구간 효과만 있어도 isDefault 는 false, hasRangeFx 는 true', () {
      expect(ClipEdit.none.isDefault, isTrue);
      for (final e in [
        ClipEdit(volumeAt: [_sp(1, 2, VolumeLevel.mute)]),
        ClipEdit(brightnessAt: [_sp(1, 2, BrightnessLevel.brightest)]),
        ClipEdit(speedAt: [_sp(1, 2, 2.0)]),
        ClipEdit(rotationAt: [_sp(1, 2, 90)]),
      ]) {
        expect(e.isDefault, isFalse);
        expect(e.hasRangeFx, isTrue);
        expect(_clip('a', 10, edit: e).needsReencode, isTrue);
      }
    });

    test('clearFx 는 네 종류를 모두 비운다', () {
      final e = full.clearFx(const TimeRange(0, 10));
      expect(e.hasRangeFx, isFalse);
      expect(e.keep, full.keep);
    });

    test('fxBounds 는 정렬된 경계 목록', () {
      // 같은 경계는 한 번만.
      expect(full.fxBounds, [1, 2, 3, 4, 6, 8]);
    });
  });

  group('atempoChain / 라벨', () {
    test('8배 = 2.0 세 번', () {
      expect(_steps(8), [2.0, 2.0, 2.0]);
    });
    test('0.25배 = 0.5 두 번', () {
      expect(_steps(0.25), [0.5, 0.5]);
    });
    test('3배 = 2.0 + 1.5', () {
      final c = Executor.atempoChain(3);
      expect(c.length, 2);
      expect(_steps(3)[0], 2.0);
      expect(double.parse(c[1].split('=')[1]), closeTo(1.5, 1e-6));
    });
    test('1배는 없음, 단계는 항상 0.5~2.0 범위', () {
      expect(Executor.atempoChain(1), isEmpty);
      for (final sp in <double>[0.25, 0.3, 0.7, 1.3, 2, 5, 17, 100]) {
        final prod = Executor.atempoChain(sp)
            .map((e) => double.parse(e.split('=')[1]))
            .fold<double>(1, (a, b) => a * b);
        expect(prod, closeTo(sp, sp * 1e-5), reason: '$sp');
        for (final e in Executor.atempoChain(sp)) {
          final v = double.parse(e.split('=')[1]);
          expect(v, inInclusiveRange(0.5, 2.0));
        }
      }
    });
    test('buildAudioFilter 에 속도·무음이 들어간다', () {
      expect(Executor.buildAudioFilter(const Fx(speed: 4.0)),
          contains('atempo=2.0,atempo=2.0'));
      expect(Executor.buildAudioFilter(const Fx(volume: VolumeLevel.mute)),
          contains('volume='));
      expect(Executor.buildAudioFilter(Fx.none), isEmpty);
    });
    test('speedLabel / rotationLabel', () {
      expect(speedLabel(1), '원래 속도');
      expect(speedLabel(4), '4배 빠르게');
      expect(speedLabel(0.5), '0.5배 느리게');
      expect(rotationLabel(90), '오른쪽으로 돌림');
      expect(rotationLabel(0), '돌리지 않음');
    });
  });

  group('buildUnits (거치기·페이드)', () {
    test('같은 남긴 구간의 조각 사이에는 페이드가 없고 이음매에만 있다', () {
      final clips = [
        _clip('a', 10,
            edit: ClipEdit(
              speedAt: [_sp(4, 6, 2.0)],
              brightnessAt: [_sp(2, 3, BrightnessLevel.brightest)],
            )),
        _clip('b', 10),
      ];
      final units = Executor.buildUnits(clips, _s(smooth: true));
      // a: 0~2, 2~3, 3~4, 4~6, 6~10 (5조각) + b 1조각
      expect(units.length, 6);
      expect(units[0].fadeOut, isFalse);
      for (var i = 1; i < 4; i++) {
        expect(units[i].fadeIn, isFalse, reason: 'i=$i');
        expect(units[i].fadeOut, isFalse, reason: 'i=$i');
      }
      expect(units[4].fadeIn, isFalse);
      expect(units[4].fadeOut, isTrue, reason: 'a 의 끝 이음매');
      expect(units[5].fadeIn, isTrue, reason: 'b 의 앞 이음매');
      expect(units[5].fadeOut, isFalse); // 맨 끝은 fadeEnds 꺼짐
    });

    test('unit.duration 은 속도를 반영한다', () {
      final clips = [
        _clip('a', 10,
            edit: ClipEdit(
              keep: const [TimeRange(0, 6)],
              speedAt: [_sp(2, 6, 4.0)],
            )),
        _clip('b', 8, edit: const ClipEdit(speed: 2.0)),
      ];
      final units = Executor.buildUnits(clips, _s());
      expect(units.length, 3);
      expect(units[0].duration, closeTo(2, 1e-9));
      expect(units[1].duration, closeTo(1, 1e-9));
      expect(units[2].duration, closeTo(4, 1e-9));
      expect(units[2].fx.speed, 2.0);
      expect(units.fold<double>(0, (a, u) => a + u.duration),
          closeTo(clips.fold<double>(0, (a, c) => a + c.effectiveDuration), 1e-9));
    });

    test('빠르게 한 조각이 너무 짧으면(출력 기준) 페이드가 빠진다', () {
      // 남긴 구간 전체 길이가 fadeSec*3 미만이면 이음매에도 페이드 없음.
      final clips = [
        _clip('a', 10, edit: ClipEdit(speed: 10.0)), // 출력 1초
        _clip('b', 10),
      ];
      final units = Executor.buildUnits(clips, _s(smooth: true));
      expect(units[0].fadeOut, isFalse);
      expect(units[0].fadeIn, isFalse);
    });
  });

  group('겹치기 전환 + 속도', () {
    final style = TransitionStyle.dissolve;
    test('전환 조각의 원본 범위는 d*속도, outputDurationFor 는 조각 합 − 이음매*d', () {
      final s = _s(smooth: true, style: style); // normal = 0.5 → d = 1.0
      final d = overlapSeconds(s);
      expect(d, closeTo(1.0, 1e-9));
      final clips = [
        _clip('a', 20, edit: const ClipEdit(speed: 2.0)),
        _clip('b', 12, edit: const ClipEdit(speed: 4.0)),
      ];
      final units = buildOverlapUnits(clips, s);
      final join = units.firstWhere((u) => u.join != null).join!;
      expect(join.d, closeTo(d, 1e-9));
      expect(join.rangeA.length, closeTo(d * 2.0, 1e-9));
      expect(join.rangeB.length, closeTo(d * 4.0, 1e-9));
      expect(join.rangeA.end, closeTo(20, 1e-9));
      expect(join.rangeB.start, closeTo(0, 1e-9));

      final pieceSum = flattenPieces(clips).fold<double>(0, (a, r) => a + pieceOutSec(r));
      expect(pieceSum, closeTo(10 + 3, 1e-9));
      expect(outputDurationFor(clips, s), closeTo(pieceSum - d, 1e-9));
      // 실제 조각 길이의 합과도 일치해야 한다.
      final total = units.fold<double>(0, (a, u) => a + u.duration);
      expect(total, closeTo(outputDurationFor(clips, s), 1e-6));
    });

    test('같은 남긴 구간 안의 조각 사이에는 전환이 없다', () {
      final s = _s(smooth: true, style: style);
      final clips = [
        _clip('a', 20, edit: ClipEdit(speedAt: [_sp(5, 10, 2.0)])),
        _clip('b', 12),
      ];
      final units = buildOverlapUnits(clips, s);
      expect(units.where((u) => u.join != null).length, 1);
      final total = units.fold<double>(0, (a, u) => a + u.duration);
      expect(total, closeTo(outputDurationFor(clips, s), 1e-6));
      final pieceSum = flattenPieces(clips).fold<double>(0, (a, r) => a + pieceOutSec(r));
      expect(outputDurationFor(clips, s), closeTo(pieceSum - overlapSeconds(s), 1e-9));
    });

    test('구간 효과가 있는 영상 사이 전환의 범위가 마지막/첫 조각의 속도를 따른다', () {
      final s = _s(smooth: true, style: style);
      final d = overlapSeconds(s);
      final clips = [
        _clip('a', 20, edit: ClipEdit(speedAt: [_sp(12, 20, 4.0)])),
        _clip('b', 20, edit: ClipEdit(speedAt: [_sp(0, 8, 2.0)])),
      ];
      final units = buildOverlapUnits(clips, s);
      final join = units.firstWhere((u) => u.join != null).join!;
      expect(join.rangeA.length, closeTo(d * 4.0, 1e-9));
      expect(join.rangeB.length, closeTo(d * 2.0, 1e-9));
      expect(join.fxB.speed, 2.0);
      for (final u in units) {
        expect(u.duration, greaterThan(0));
      }
    });
  });
}
