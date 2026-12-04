import '../../engine/models.dart';
import '../../engine/still_finder.dart';
import '../format.dart';
import 'editor_controller.dart';

/// 띠 위에 적는 구간 효과 한 칸.
class FxLabel {
  final TimeRange range;

  /// 다 적은 말("4배 빠르게 · 밝게")과 좁을 때 쓰는 짧은 말("4배 · 밝게").
  final String text;
  final String short;
  const FxLabel(this.range, this.text, this.short);
}

/// 멈춘 장면 목록의 [빠르게] 배속.
const double kStillSpeedUp = 8;

/// 소리·밝기·속도·회전. 구간을 골랐으면 그 구간(빠진 곳은 건너뛰고 남긴 곳만),
/// 고르지 않았으면 영상 전체에 건다.
extension ClipEditorFxActions on ClipEditorController {
  /// 효과를 걸 곳. null 이면 영상 전체. 빈 목록이면 고른 구간이 전부 빠진 곳.
  List<TimeRange>? get fxTargets {
    final s = sel;
    if (s == null) return null;
    final out = <TimeRange>[];
    for (final p in pieces.pieces.where((p) => p.keep)) {
      final lo = p.start > s.lo ? p.start : s.lo;
      final hi = p.end < s.hi ? p.end : s.hi;
      if (hi - lo >= kMinSpanSec) out.add(TimeRange(lo, hi));
    }
    return out;
  }

  /// 고른 구간이 전부 빠진 곳이라 효과를 걸 수 없다.
  bool get fxBlocked {
    final t = fxTargets;
    return t != null && t.isEmpty;
  }

  /// 시각 [t] 에 걸리는 효과(미리보기용).
  Fx fxAt(double t) => fx.fxAt(t, rotation);

  /// 고른 구간 안에 구간 효과가 있는가([효과 지우기] 를 켤지).
  bool get selHasFx {
    final s = sel;
    if (s == null) return false;
    bool hit<T>(List<Span<T>> l) =>
        l.any((x) => x.range.end > s.lo && x.range.start < s.hi);
    return hit(fx.volumeAt) ||
        hit(fx.brightnessAt) ||
        hit(fx.speedAt) ||
        hit(fx.rotationAt);
  }

  /// 효과를 걸 곳 전체에서 값이 하나로 같으면 그 값, 섞여 있으면 null.
  T? _shown<T>(List<Span<T>> spans, T whole) {
    final t = fxTargets;
    if (t == null) return whole;
    if (t.isEmpty) return null;
    T? v;
    for (final r in t) {
      final points = [
        r.start,
        for (final s in spans)
          if (s.range.start > r.start && s.range.start < r.end) s.range.start,
        for (final s in spans)
          if (s.range.end > r.start && s.range.end < r.end) s.range.end,
      ];
      for (final x in points) {
        final here = spanAt(spans, x) ?? whole;
        if (v == null) {
          v = here;
        } else if (v != here) {
          return null;
        }
      }
    }
    return v;
  }

  VolumeLevel? get shownVolume => _shown(fx.volumeAt, fx.volume);
  BrightnessLevel? get shownBrightness =>
      _shown(fx.brightnessAt, fx.brightness);
  double? get shownSpeed => _shown(fx.speedAt, fx.speed);
  int? get shownRotation => _shown(fx.rotationAt, rotation);

  List<Span<T>> _setAll<T>(List<Span<T>> l, List<TimeRange> targets, T v) {
    var out = l;
    for (final r in targets) {
      out = setSpan(out, r, v);
    }
    return out;
  }

  void setVolume(VolumeLevel v) {
    final t = fxTargets;
    if (t != null && t.isEmpty) return;
    if (t == null && fx.volume == v) return;
    stop();
    remember();
    fx = t == null
        ? fx.copyWith(volume: v)
        : fx.copyWith(volumeAt: _setAll(fx.volumeAt, t, v));
    _pruneSameAsWhole();
    refresh();
  }

  void setBrightness(BrightnessLevel b) {
    final t = fxTargets;
    if (t != null && t.isEmpty) return;
    if (t == null && fx.brightness == b) return;
    remember();
    fx = t == null
        ? fx.copyWith(brightness: b)
        : fx.copyWith(brightnessAt: _setAll(fx.brightnessAt, t, b));
    _pruneSameAsWhole();
    refresh();
  }

  /// 속도(만들어지는 영상의 속도). 미리보기 재생 속도와는 다르다.
  void setFxSpeed(double v) {
    final s = v.clamp(kMinSpeed, kMaxSpeed).toDouble();
    final t = fxTargets;
    if (t != null && t.isEmpty) return;
    if (t == null && fx.speed == s) return;
    stop();
    remember();
    fx = t == null
        ? fx.copyWith(speed: s)
        : fx.copyWith(speedAt: _setAll(fx.speedAt, t, s));
    _pruneSameAsWhole();
    refresh();
  }

  /// 시계방향으로 [degrees] 만큼 더 돌린다. 구간이면 그 구간의 지금 회전에서.
  void rotateBy(int degrees) {
    final t = fxTargets;
    if (t != null && t.isEmpty) return;
    remember();
    if (t == null) {
      rotation = (rotation + degrees) % 360;
    } else {
      var l = fx.rotationAt;
      for (final r in t) {
        // 구간 안에서 회전이 섞여 있으면 각자 돌린다.
        final cuts = {
          r.start,
          r.end,
          for (final s in l) ...[s.range.start, s.range.end],
        }.where((x) => x >= r.start && x <= r.end).toList()..sort();
        for (var i = 0; i < cuts.length - 1; i++) {
          final part = TimeRange(cuts[i], cuts[i + 1]);
          if (part.length < kMinSpanSec) continue;
          final cur = spanAt(fx.rotationAt, part.start) ?? rotation;
          l = setSpan(l, part, (cur + degrees) % 360);
        }
      }
      fx = fx.copyWith(rotationAt: l);
    }
    _pruneSameAsWhole();
    refresh();
  }

  /// 영상 전체 값과 같아진 구간 효과는 지운다. 구간을 '원래대로' 되돌리면 그 구간
  /// 효과가 사라지고(띠의 글자도), 영상 전체를 구간과 같은 값으로 바꿔도 겹친 표시가 없다.
  void _pruneSameAsWhole() {
    List<Span<T>> keep<T>(List<Span<T>> l, T whole) =>
        l.any((x) => x.value == whole)
        ? [
            for (final x in l)
              if (x.value != whole) x,
          ]
        : l;
    fx = fx.copyWith(
      volumeAt: keep(fx.volumeAt, fx.volume),
      brightnessAt: keep(fx.brightnessAt, fx.brightness),
      speedAt: keep(fx.speedAt, fx.speed),
      rotationAt: keep(fx.rotationAt, rotation),
    );
  }

  /// 고른 구간의 구간 효과를 모두 지운다(영상 전체 값으로 돌아간다).
  void clearSelectionFx() {
    final s = sel;
    if (s == null || !selHasFx) return;
    stop();
    remember();
    fx = fx.clearFx(TimeRange(s.lo, s.hi));
    refresh();
  }

  /// 효과 경계(종류 상관없이)와 남긴 구간 경계로 나눈 칸마다 구간 효과를 적는다.
  /// 영상 전체 값은 아래 소리·밝기·속도·회전 줄에 보이므로 띠에는 적지 않는다.
  List<FxLabel> get fxLabels {
    final bounds = fx.fxBounds;
    if (bounds.isEmpty) return const [];
    final out = <FxLabel>[];
    for (final p in pieces.pieces.where((p) => p.keep)) {
      final cuts = [
        p.start,
        for (final b in bounds)
          if (b > p.start + 1e-6 && b < p.end - 1e-6) b,
        p.end,
      ];
      for (var i = 0; i < cuts.length - 1; i++) {
        final r = TimeRange(cuts[i], cuts[i + 1]);
        final words = _fxWords(r.start);
        if (words == null) continue;
        if (out.isNotEmpty &&
            out.last.text == words.text &&
            (out.last.range.end - r.start).abs() < 1e-6) {
          final last = out.removeLast();
          out.add(
            FxLabel(
              TimeRange(last.range.start, r.end),
              words.text,
              words.short,
            ),
          );
        } else {
          out.add(FxLabel(r, words.text, words.short));
        }
      }
    }
    return out;
  }

  ({String text, String short})? _fxWords(double t) {
    final full = <String>[];
    final short = <String>[];
    final sp = spanAt(fx.speedAt, t);
    if (sp != null) {
      full.add(speedLabel(sp));
      short.add(sp == 1.0 ? '원래 속도' : '${speedLabel(sp).split('배').first}배');
    }
    final b = spanAt(fx.brightnessAt, t);
    if (b != null) {
      final w = b == BrightnessLevel.normal ? '밝기 원래대로' : b.label;
      full.add(w);
      short.add(w);
    }
    final v = spanAt(fx.volumeAt, t);
    if (v != null) {
      final w = v == VolumeLevel.mute ? '소리 끔' : '소리 ${v.label}';
      full.add(w);
      short.add(v == VolumeLevel.mute ? '소리 끔' : '소리');
    }
    final r = spanAt(fx.rotationAt, t);
    if (r != null) {
      full.add(rotationLabel(r));
      short.add('${r}°');
    }
    if (full.isEmpty) return null;
    return (text: full.join(' · '), short: short.join(' · '));
  }

  /// [t] 가 구간 효과 안이면 그 칸(효과가 같은 곳 전체)을 고르고 true.
  bool selectFxAt(double t) {
    for (final l in fxLabels) {
      if (t >= l.range.start && t < l.range.end) {
        selA = l.range.start;
        selB = l.range.end;
        refresh();
        return true;
      }
    }
    return false;
  }

  /// 결과물 길이(속도 반영). 자르지 않은 곳도 포함.
  double get outputLength {
    var sum = 0.0;
    final bounds = fx.fxBounds;
    for (final p in pieces.pieces.where((p) => p.keep)) {
      final cuts = [
        p.start,
        for (final b in bounds)
          if (b > p.start && b < p.end) b,
        p.end,
      ];
      for (var i = 0; i < cuts.length - 1; i++) {
        sum += (cuts[i + 1] - cuts[i]) / fxAt(cuts[i]).speed;
      }
    }
    return sum;
  }

  /// 멈춘 장면에 걸린 속도(구간 가운데 기준). 없으면 null.
  double? stillSpeed(StillSpan s) => spanAt(fx.speedAt, (s.start + s.end) / 2);

  /// 체크한 멈춘 장면들을 [kStillSpeedUp] 배 빠르게(빠진 곳은 건너뜀). 소리는 그대로.
  void speedUpStills(List<StillSpan> list) {
    var l = fx.speedAt;
    var n = 0;
    for (final st in list) {
      for (final p in pieces.pieces.where((p) => p.keep)) {
        final lo = p.start > st.start ? p.start : st.start;
        final hi = p.end < st.end ? p.end : st.end;
        if (hi - lo >= kMinSpanSec) {
          l = setSpan(l, TimeRange(lo, hi), kStillSpeedUp);
          n++;
        }
      }
    }
    if (n == 0) return;
    stop();
    remember();
    fx = fx.copyWith(speedAt: l);
    selA = selB = null;
    refresh();
    showHint(
      list.length == 1
          ? '${formatClock(list.first.start)} ~ ${formatClock(list.first.end)} '
                '멈춘 장면을 ${speedLabel(kStillSpeedUp)} 했습니다. 잘못했으면 [되돌리기].'
          : '멈춘 장면 ${list.length}곳을 ${speedLabel(kStillSpeedUp)} 했습니다. 잘못했으면 [되돌리기].',
    );
  }
}
