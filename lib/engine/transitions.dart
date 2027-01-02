import 'executor.dart';
import 'models.dart';
import 'planner.dart';
import 'seek.dart';

/// 겹치기 전환(디졸브·밀어내기 등) 계획과 ffmpeg 인자.
///
/// ## 구조
/// 이음매마다 앞 조각(몸통 A) · 전환 조각 · 뒤 조각(몸통 B) 세 토막이 된다.
/// 전환 조각은 A 의 마지막 d 초와 B 의 처음 d 초를 xfade 로 섞은 d 초짜리다.
/// 몸통은 그만큼 짧아진다(양쪽 이음매가 있으면 앞뒤 모두).
/// 그래서 결과물 길이 = 남긴 구간 합 − (전환 수 × d).

/// 몸통에 남겨야 하는 최소 길이. 이보다 짧아지면 그 이음매는 전환 없이 그냥 자른다.
const double kMinBodySec = 0.5;

/// 한 이음매의 전환 조각이 읽을 두 입력.
class TransitionJoin {
  /// 뒤 영상(앞 영상은 [SegmentUnit.clip]).
  final ClipItem clipB;
  final int clipIndexB;

  /// A 의 마지막 d 초, B 의 처음 d 초.
  final TimeRange rangeA;
  final TimeRange rangeB;

  /// 뒤 영상 쪽 조각의 효과(앞 영상 쪽은 [SegmentUnit.fx]).
  final Fx fxB;
  final TransitionStyle style;

  /// 겹치는 길이(초). 출력 프레임에 맞춰 반올림한 값.
  final double d;

  const TransitionJoin({
    required this.clipB,
    required this.clipIndexB,
    required this.rangeA,
    required this.rangeB,
    this.fxB = Fx.none,
    required this.style,
    required this.d,
  });
}

bool overlapActive(OutputSettings s) =>
    !s.lossless && s.smoothTransitions && s.transitionStyle.isOverlap;

/// 겹치는 길이(초): 길이 값의 2배를 출력 프레임 수로 반올림한 값.
/// 겹치기 전환이 아니면 0.
double overlapSeconds(OutputSettings s) {
  if (!overlapActive(s)) return 0;
  final fps = s.frameRate.toDouble();
  final want = s.transitionLength.seconds * 2;
  if (fps <= 0) return want;
  final frames = (want * fps).round();
  return frames < 1 ? 1 / fps : frames / fps;
}

/// 구간 길이들 사이사이(i 와 i+1)에 전환을 넣을지 정한다.
///
/// 왼쪽부터 차례로 정한다: 몸통 i 는 (앞 이음매가 있었다면 d) + d 를 내어주고도
/// [kMinBodySec] 이상 남아야 하고, 다음 구간도 최소 d + [kMinBodySec] 이어야 한다.
/// 어느 쪽이든 모자라면 그 이음매는 그냥 자른다. 순서만으로 결정되므로
/// 이어하기(.done)에서도 같은 조각 목록이 나온다.
List<bool> planSeams(List<double> durations, double d) => planSeamsEdges([
  for (final x in durations) (first: x, last: x, single: true),
], d);

/// [planSeams] 의 일반형. 남긴 구간 하나가 효과 경계로 여러 조각으로 나뉘면,
/// 전환이 깎아 먹는 것은 첫 조각(앞 이음매)과 마지막 조각(뒤 이음매)뿐이다.
/// 조각이 하나뿐이면(single) 앞뒤 이음매가 같은 조각을 깎는다.
List<bool> planSeamsEdges(
  List<({double first, double last, bool single})> groups,
  double d,
) {
  final n = groups.length;
  final seams = List<bool>.filled(n < 2 ? 0 : n - 1, false);
  if (d <= 0) return seams;
  var incoming = false;
  for (var k = 0; k < n - 1; k++) {
    final g = groups[k];
    final left = g.last - (incoming && g.single ? d : 0) - d;
    final nextOk = groups[k + 1].first - d >= kMinBodySec;
    final ok = left >= kMinBodySec - 1e-9 && nextOk;
    seams[k] = ok;
    incoming = ok;
  }
  return seams;
}

/// 결과물에 들어가는 조각 하나(목록 순서로 편 것).
typedef FlatPiece = ({
  ClipItem clip,
  int clipIndex,
  Piece piece,
  bool trimmed,
  int group,
});

/// 목록의 조각들을 순서대로 편 것. [FlatPiece.group] 은 남긴 구간 번호
/// (이음매는 group 이 바뀌는 곳에만 있다).
List<FlatPiece> flattenPieces(List<ClipItem> clips) {
  final out = <FlatPiece>[];
  var g = -1;
  for (var i = 0; i < clips.length; i++) {
    final c = clips[i];
    final ps = c.pieces;
    // 자르지도 않고 구간 효과도 없으면 통째로 쓴다(길이를 못 읽은 영상도 되게).
    final whole = !c.edit.isTrimmed && ps.length == 1;
    for (final p in ps) {
      if (p.seamBefore) g++;
      out.add((clip: c, clipIndex: i, piece: p, trimmed: !whole, group: g));
    }
  }
  return out;
}

/// 조각의 결과물 길이(통째로 쓰는 영상은 원본 길이 기준).
double pieceOutSec(FlatPiece r) =>
    (r.trimmed ? r.piece.range.length : r.clip.spec.durationSec) /
    r.piece.fx.speed;

/// 남긴 구간별 (첫 조각 길이, 마지막 조각 길이, 조각 하나뿐인가, 전체 길이).
List<({double first, double last, bool single, double total})> _groups(
  List<FlatPiece> raw,
) {
  final out = <({double first, double last, bool single, double total})>[];
  for (var k = 0; k < raw.length; k++) {
    final len = pieceOutSec(raw[k]);
    if (k == 0 || raw[k].group != raw[k - 1].group) {
      out.add((first: len, last: len, single: true, total: len));
    } else {
      final g = out.removeLast();
      out.add((first: g.first, last: len, single: false, total: g.total + len));
    }
  }
  return out;
}

List<bool> _seamsFor(List<FlatPiece> raw, double d) => planSeamsEdges([
  for (final g in _groups(raw))
    (first: g.first, last: g.last, single: g.single),
], d);

/// 결과물 전체 길이. 겹치기 전환이 아니면 남긴 구간의 합 그대로(속도 반영).
/// 계획·진행률·예상 용량·목록 요약이 모두 이 함수 하나를 쓴다.
double outputDurationFor(List<ClipItem> clips, OutputSettings s) {
  final valid = clips.where((c) => c.spec.ok).toList();
  final sum = valid.fold<double>(0, (a, c) => a + c.effectiveDuration);
  final d = overlapSeconds(s);
  if (d <= 0) return sum;
  final seams = _seamsFor(flattenPieces(valid), d);
  return sum - seams.where((x) => x).length * d;
}

/// 겹치기 전환용 조각 목록(몸통 · 전환 · 몸통 …).
List<SegmentUnit> buildOverlapUnits(List<ClipItem> clips, OutputSettings s) {
  final raw = flattenPieces(clips);
  final d = overlapSeconds(s);
  final seams = _seamsFor(raw, d);
  final groups = _groups(raw);
  final fadeSec = s.transitionLength.seconds;
  final endsDip = s.transitionStyle.endsDip;
  final lastGroup = groups.length - 1;
  final out = <SegmentUnit>[];

  for (var k = 0; k < raw.length; k++) {
    final r = raw[k];
    final p = r.piece;
    final g = r.group;
    final speed = p.fx.speed;
    final inT = p.seamBefore && g > 0 && seams[g - 1];
    final outT = p.seamAfter && g < lastGroup && seams[g];
    final full = pieceOutSec(r);
    final start = p.range.start;
    final srcFull = r.trimmed ? p.range.length : r.clip.spec.durationSec;
    // 전환은 결과물 기준 d 초. 원본에서는 속도만큼 길게(4배 빠르게면 4d 초) 깎인다.
    final bodyStart = start + (inT ? d * speed : 0);
    final bodyEnd = start + srcFull - (outT ? d * speed : 0);
    final shortened = inT || outT;
    final body = shortened ? TimeRange(bodyStart, bodyEnd) : p.range;
    final bodyLen = shortened ? body.length / speed : full;

    // 맨 처음·끝 서서히 여부는 거치기 방식과 같게 원래 구간 길이로 판단한다
    // (깎인 몸통 기준이면 효과 종류에 따라 결과가 달라진다). 단 페이드가
    // 몸통 안에서 끝나야 하므로 몸통도 페이드 길이 이상이어야 한다.
    final canFade = groups[g].total >= fadeSec * 3 && bodyLen >= fadeSec;
    out.add(
      SegmentUnit(
        clip: r.clip,
        clipIndex: r.clipIndex,
        range: body,
        trimmed: r.trimmed || shortened,
        fx: p.fx,
        fadeIn: k == 0 && s.fadeEnds && canFade,
        fadeOut: k == raw.length - 1 && s.fadeEnds && canFade,
        fadeSec: fadeSec,
        fadeColor: endsDip,
      ),
    );

    if (outT) {
      final nx = raw[k + 1];
      final aEnd = start + srcFull;
      final bStart = nx.piece.range.start;
      out.add(
        SegmentUnit(
          clip: r.clip,
          clipIndex: r.clipIndex,
          range: TimeRange(aEnd - d * speed, aEnd),
          trimmed: true,
          fx: p.fx,
          join: TransitionJoin(
            clipB: nx.clip,
            clipIndexB: nx.clipIndex,
            rangeA: TimeRange(aEnd - d * speed, aEnd),
            rangeB: TimeRange(bStart, bStart + d * nx.piece.fx.speed),
            fxB: nx.piece.fx,
            style: s.transitionStyle,
            d: d,
          ),
        ),
      );
    }
  }
  return out;
}

String _t(double v) => v.toStringAsFixed(3);

/// 전환 조각 하나를 만드는 ffmpeg 인자. 입력 두 개(각각 -ss/-t 로 d 초만),
/// 소리 없는 영상에는 무음 입력을 뒤에 붙인다.
///
/// 영상: 각자 몸통과 같은 정규화 체인을 거친 뒤 xfade(offset=0, duration=d).
/// 소리: 각자 d 초로 맞추고(apad+atrim) 페이드 아웃/인 후 amix 로 더한다.
/// acrossfade 는 출력이 짧아져서 쓰지 않는다.
List<String> transitionArgs(
  SegmentUnit unit,
  OutputSettings s,
  String outPath, {
  required String encoder,
  String? stabA,
  String? stabB,
  Map<String, double> gainDb = const {},
}) {
  final j = unit.join!;
  final a = unit.clip;
  final b = j.clipB;
  final d = j.d;
  final ds = _t(d);
  final skA = SeekPlan(a.spec.path, j.rangeA.start);
  final skB = SeekPlan(b.spec.path, j.rangeB.start);

  final args = <String>[
    '-hide_banner',
    '-nostdin',
    '-y',
    '-progress',
    'pipe:1',
    ...skA.inputArgs,
    '-t',
    _t(skA.inputLength(j.rangeA.length)),
    ...SeekPlan.probeArgs(a.spec.path),
    '-i',
    a.spec.path,
    ...skB.inputArgs,
    '-t',
    _t(skB.inputLength(j.rangeB.length)),
    ...SeekPlan.probeArgs(b.spec.path),
    '-i',
    b.spec.path,
  ];

  // 무음 입력 번호는 두 영상 입력(0, 1) 다음부터 필요한 순서대로.
  var next = 2;
  String audioIn(ClipItem c, int videoInput) {
    if (c.spec.hasAudio) return '$videoInput:a:0';
    args.addAll([
      '-f',
      'lavfi',
      '-t',
      ds,
      '-i',
      'anullsrc=channel_layout=stereo:sample_rate=48000',
    ]);
    return '${next++}:a:0';
  }

  final inA = audioIn(a, 0);
  final inB = audioIn(b, 1);

  String audioChain(
    Fx fx,
    ClipItem c,
    SeekPlan sk,
    String input,
    String fade,
    String label,
  ) {
    final af = Executor.buildAudioFilter(
      fx,
      wind: s.polish.wind,
      gainDb: gainDb[c.id] ?? 0,
    );
    return '[$input]${c.spec.hasAudio ? sk.audio : ''}${Executor.kAudioAlign},aresample=48000,aformat=channel_layouts=stereo,'
        '${af.isEmpty ? '' : '$af,'}apad,atrim=0:$ds,'
        'afade=t=$fade:st=0:d=$ds[$label]';
  }

  final filter = [
    '[0:V:0]${skA.video(j.rangeA.length)}${Executor.buildFilterChain(a, s, fx: unit.fx, stabFile: stabA)},${Executor.kVideoTailPad},trim=duration=$ds[va]',
    '[1:V:0]${skB.video(j.rangeB.length)}${Executor.buildFilterChain(b, s, fx: j.fxB, stabFile: stabB)},${Executor.kVideoTailPad},trim=duration=$ds[vb]',
    '[va][vb]xfade=transition=${j.style.xfade}:duration=$ds:offset=0[v]',
    audioChain(unit.fx, a, skA, inA, 'out', 'aa'),
    audioChain(j.fxB, b, skB, inB, 'in', 'ab'),
    '[aa][ab]amix=inputs=2:normalize=0:duration=longest[a]',
  ].join(';');

  args.addAll(['-filter_complex', filter, '-map', '[v]', '-map', '[a]']);
  args.addAll(Executor.videoEncodeArgs(encoder, s));
  args.addAll([
    '-c:a',
    'aac',
    '-b:a',
    '${(s.audioBitrate / 1000).round()}k',
    '-ar',
    '48000',
    '-ac',
    '2',
    '-r',
    s.frameRate.toFFmpegArg(),
    '-video_track_timescale',
    '90000',
    ...Executor.segmentFormat,
    outPath,
  ]);
  return args;
}
