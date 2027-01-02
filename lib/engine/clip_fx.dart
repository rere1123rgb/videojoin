import 'models.dart';

/// 구간 효과: 영상 한 개 안의 일부 구간에만 거는 소리·밝기·속도·회전.
///
/// 종류마다 따로 목록을 둔다. 같은 종류를 겹쳐 걸면 새 값이 그 부분을 덮고,
/// 다른 종류끼리는 함께 걸린다(밝게 + 4배 빠르게). 구간 밖은 영상 전체 값을 따른다.
/// 시각은 모두 원본 영상 기준(초)이다.

/// 구간 하나와 그 값.
class Span<T> {
  final TimeRange range;
  final T value;
  const Span(this.range, this.value);

  @override
  bool operator ==(Object other) =>
      other is Span<T> && other.range == range && other.value == value;

  @override
  int get hashCode => Object.hash(range, value);
}

/// 이보다 짧은 구간 효과는 만들지 않는다(띠에 보이지도 않고 조각만 늘린다).
const double kMinSpanSec = 0.1;

/// 속도 범위. 0.25배 느리게 ~ 100배 빠르게.
const double kMinSpeed = 0.25;
const double kMaxSpeed = 100;

/// [list] 에서 [r] 부분을 비운다(걸쳐 있는 구간은 잘라 남긴다).
List<Span<T>> clearSpan<T>(List<Span<T>> list, TimeRange r) {
  final out = <Span<T>>[];
  for (final s in list) {
    final a = s.range;
    if (a.end <= r.start || a.start >= r.end) {
      out.add(s);
      continue;
    }
    if (a.start < r.start && r.start - a.start >= kMinSpanSec) {
      out.add(Span(TimeRange(a.start, r.start), s.value));
    }
    if (a.end > r.end && a.end - r.end >= kMinSpanSec) {
      out.add(Span(TimeRange(r.end, a.end), s.value));
    }
  }
  out.sort((x, y) => x.range.start.compareTo(y.range.start));
  return out;
}

/// [list] 의 [r] 부분에 [value] 를 건다. 맞닿은 같은 값은 하나로 합친다.
List<Span<T>> setSpan<T>(List<Span<T>> list, TimeRange r, T value) {
  final cleared = clearSpan(list, r);
  if (r.length < kMinSpanSec) return cleared;
  final all = [...cleared, Span(r, value)]
    ..sort((x, y) => x.range.start.compareTo(y.range.start));
  final merged = <Span<T>>[];
  for (final s in all) {
    if (merged.isNotEmpty &&
        merged.last.value == s.value &&
        (s.range.start - merged.last.range.end).abs() < 0.001) {
      final last = merged.removeLast();
      merged.add(Span(TimeRange(last.range.start, s.range.end), s.value));
    } else {
      merged.add(s);
    }
  }
  return merged;
}

/// 시각 [t] 의 값. 구간 효과가 없으면 null.
T? spanAt<T>(List<Span<T>> list, double t) {
  for (final s in list) {
    if (t >= s.range.start && t < s.range.end) return s.value;
  }
  return null;
}

/// 한 조각에 실제로 걸리는 효과(구간 효과가 영상 전체 값을 덮은 결과).
class Fx {
  final VolumeLevel volume;
  final BrightnessLevel brightness;
  final double speed;

  /// 화면에 보이는 상태에서 추가로 시계방향 회전. 0/90/180/270.
  final int rotation;

  const Fx({
    this.volume = VolumeLevel.normal,
    this.brightness = BrightnessLevel.normal,
    this.speed = 1.0,
    this.rotation = 0,
  });

  static const none = Fx();

  bool get isDefault =>
      volume == VolumeLevel.normal &&
      brightness == BrightnessLevel.normal &&
      speed == 1.0 &&
      rotation == 0;

  bool get rotSwaps => rotation == 90 || rotation == 270;

  @override
  bool operator ==(Object other) =>
      other is Fx &&
      other.volume == volume &&
      other.brightness == brightness &&
      other.speed == speed &&
      other.rotation == rotation;

  @override
  int get hashCode => Object.hash(volume, brightness, speed, rotation);
}

/// 결과물에 들어가는 조각 하나: 원본의 [range] 를 [fx] 로.
class Piece {
  final TimeRange range;
  final Fx fx;

  /// 남긴 구간의 첫 조각인가(앞에 이음매가 있다). 같은 남긴 구간 안에서
  /// 효과 경계로 나뉜 조각끼리는 이음매 없이 바로 이어진다.
  final bool seamBefore;
  final bool seamAfter;

  const Piece(
    this.range,
    this.fx, {
    this.seamBefore = true,
    this.seamAfter = true,
  });

  /// 결과물에서의 길이.
  double get outLength => range.length / fx.speed;
}

/// 배수를 사람이 읽는 말로. "4배 빠르게", "0.5배 느리게", "원래 속도".
String speedLabel(double s) {
  if ((s - 1).abs() < 1e-9) return '원래 속도';
  String n(double v) {
    final r = (v * 100).round() / 100;
    return r == r.roundToDouble() ? r.toStringAsFixed(0) : '$r';
  }

  return s > 1 ? '${n(s)}배 빠르게' : '${n(s)}배 느리게';
}

/// 회전을 사람이 읽는 말로.
String rotationLabel(int r) => switch (r) {
  90 => '오른쪽으로 돌림',
  180 => '거꾸로(180°) 돌림',
  270 => '왼쪽으로 돌림',
  _ => '돌리지 않음',
};
