import 'models.dart';
import 'still_finder.dart';

/// 한쪽을 다듬으려면 이만큼은 빠져야 한다. 이보다 짧으면 손대지 않는다.
const double kAutoTrimMinSec = 1.0;

/// 처음·끝 자동 다듬기: 맨 앞과 맨 끝의 까만 화면·멈춘 화면 길이를 잰다.
///
/// 카메라를 켜자마자(렌즈를 가렸거나 바닥을 보고 서 있는 동안), 또는 멈춘 뒤
/// 켜 둔 채로 남은 부분을 뺀다. 판단은 [StillFinder.spansFrom] 과 같다
/// (키프레임 i 가 앞 키프레임과 거의 같거나 둘 다 까마면 그 사이를 멈춘 것으로
/// 보고, [StillFinder.bridgeSec] 이하의 짧은 움직임은 이어 붙인다).
///
/// 자르는 자리는 멈춘 마지막 키프레임과 움직이는 첫 키프레임 사이의 경계다.
/// 움직임 쪽으로 더 파고들지 않는다(애매하면 남긴다).
///
/// 앞뒤로 뺄 초(없으면 0)를 돌려준다. 뺄 곳이 없거나, 영상 전체가 멈춘·까만
/// 화면이라 다 빠지는 경우는 null(영상을 망가뜨리지 않는다).
({double cutStart, double cutEnd})? autoTrimCuts(
  List<StillSample> samples,
  double duration,
) {
  if (samples.length < 2 || duration <= 0) return null;
  final s = samples;

  // spansFrom 과 같은 방식으로 멈춘 구간을 만든다(길이 제한 없이).
  final merged = <(double, double)>[];
  for (var i = 1; i < s.length; i++) {
    final dark =
        s[i].luma < StillFinder.darkLuma &&
        s[i - 1].luma < StillFinder.darkLuma;
    if (!(s[i].diff < StillFinder.stillDiff || dark)) continue;
    final a = s[i - 1].t, b = s[i].t;
    if (merged.isNotEmpty && a - merged.last.$2 <= StillFinder.bridgeSec) {
      merged[merged.length - 1] = (merged.last.$1, b);
    } else {
      merged.add((a, b));
    }
  }
  if (merged.isEmpty) return null;

  const eps = 1e-6;
  final first = merged.first;
  final last = merged.last;
  final atStart = first.$1 <= s.first.t + eps;
  final atEnd = last.$2 >= s.last.t - eps;

  // 처음부터 끝까지 한 덩어리로 멈춰 있으면 손대지 않는다.
  if (atStart && atEnd && merged.length == 1) return null;

  // 앞: 0 부터 멈춘 구간 끝까지. 뒤: 멈춘 구간 시작부터 영상 끝까지
  // (마지막 키프레임 뒤는 알 수 없지만 그때까지 멈춰 있었으면 끝까지로 본다).
  var cutStart = atStart ? first.$2 : 0.0;
  var cutEnd = atEnd ? duration - last.$1 : 0.0;
  if (cutStart < 0) cutStart = 0;
  if (cutEnd < 0) cutEnd = 0;
  if (cutStart < kAutoTrimMinSec) cutStart = 0;
  if (cutEnd < kAutoTrimMinSec) cutEnd = 0;
  if (cutStart == 0 && cutEnd == 0) return null;

  const minLeftA = kMinRangeSec * 2;
  final minLeft = minLeftA > 1.0 ? minLeftA : 1.0;
  if (duration - cutStart - cutEnd < minLeft) return null;
  return (cutStart: cutStart, cutEnd: cutEnd);
}

/// 편집이 끝난 결과(남긴 구간들을 이어 붙인 것)를 한 영상으로 보고 앞뒤를 다듬는다.
/// 이미 뺀 곳 안의 장면은 보지 않는다. 돌려주는 값은 원본 시각으로, 이 앞
/// ([keepFrom] 이전)과 이 뒤([keepTo] 이후)를 빼면 된다. 뺄 곳이 없으면 null.
({double keepFrom, double keepTo})? autoTrimEdited(
  List<StillSample> samples,
  List<TimeRange> kept,
) {
  if (kept.isEmpty) return null;
  // 남긴 구간을 이어 붙인 시간축(편집 결과 시각)으로 옮긴다.
  final offs = <double>[];
  var total = 0.0;
  for (final r in kept) {
    offs.add(total);
    total += r.length;
  }
  final moved = <StillSample>[];
  for (final s in samples) {
    for (var i = 0; i < kept.length; i++) {
      final r = kept[i];
      if (s.t >= r.start && s.t <= r.end) {
        moved.add(StillSample(offs[i] + s.t - r.start, s.diff, s.luma));
        break;
      }
    }
  }
  final cuts = autoTrimCuts(moved, total);
  if (cuts == null) return null;
  double back(double x) {
    for (var i = kept.length - 1; i >= 0; i--) {
      if (x >= offs[i] - 1e-9) {
        final v = kept[i].start + x - offs[i];
        return v > kept[i].end ? kept[i].end : v;
      }
    }
    return kept.first.start;
  }

  return (keepFrom: back(cuts.cutStart), keepTo: back(total - cuts.cutEnd));
}
