import 'dart:io';

import 'package:path/path.dart' as p;

import 'rational.dart';
import 'clip_fx.dart';
export 'clip_fx.dart';

/// 지원하는 입력 확장자.
const kSupportedExtensions = <String>{
  '.mp4',
  '.avi',
  '.mov',
  '.mkv',
  '.wmv',
  '.m4v',
  '.mpg',
  '.mpeg',
  '.mts',
  '.m2ts',
  '.ts',
  '.flv',
  '.webm',
  '.3gp',
  '.vob',
  '.asf',
  '.divx',
};

bool isVideoFile(String path) =>
    kSupportedExtensions.contains(p.extension(path).toLowerCase());

/// ffprobe 로 읽어낸 영상 한 개의 실측 스펙.
///
/// 여기 담긴 값은 전부 "원본이 실제로 어떤가"에 대한 답이다.
/// UI 에서 각 선택지 옆에 원본 실측값을 병기할 때 이걸 그대로 쓴다.
class VideoSpec {
  final String path;
  final int fileSize;
  final DateTime fileModified;

  /// Windows 에서 파일이 만들어진 시각. Dart 의 FileStat.changed 가
  /// Windows 에서는 creation time 으로 매핑된다.
  final DateTime fileCreated;

  /// 컨테이너에 박힌 촬영 시각. 카카오톡 등으로 전달된 파일은 이게 없다.
  final DateTime? metaCreationTime;

  final bool ok;
  final String? errorMessage;

  // --- 비디오 ---
  /// 회전 메타데이터를 적용하기 *전* 의 값. ffprobe 가 주는 원값.
  final int rawWidth;
  final int rawHeight;

  /// 컨테이너 회전 메타데이터 (0/90/180/270).
  /// 세로로 찍은 폰 영상은 rawWidth×rawHeight 가 1920×1080 인데
  /// rotation 이 90 이라서 실제로는 1080×1920 으로 보인다.
  /// ffmpeg 은 기본적으로 이걸 자동 적용(autorotate)한다.
  final int containerRotation;

  final Rational frameRate; // avg_frame_rate 기준
  final Rational rFrameRate; // r_frame_rate 기준
  final bool isVfr;
  final double durationSec;
  final String videoCodec;
  final String pixFmt;
  final int? videoStreamBitrate;
  final int? formatBitrate;

  /// 픽셀 종횡비(Sample Aspect Ratio). 보통 1:1 이지만 옛날 DV/DVD 영상은
  /// 아나모픽이라 1이 아니다. 예를 들어 720×480 에 SAR 32:27 이면
  /// 실제로는 16:9(약 854×480)로 보여야 한다.
  /// 이걸 무시하면 그 구간만 가로로 찌그러진 채 이어붙는다.
  final int sarNum;
  final int sarDen;

  // --- 색공간 (HDR 판정용) ---
  final String? colorTransfer;
  final String? colorPrimaries;
  final String? colorSpace;

  // --- 오디오 ---
  final bool hasAudio;
  final String? audioCodec;
  final int? audioSampleRate;
  final int? audioChannels;
  final int? audioBitrate;

  /// 비월주사(캠코더의 1080i). 한 장면에 두 순간이 줄무늬로 섞여 있다.
  final bool interlaced;

  /// 파일이 그 자리에 없다(옮겼거나 지웠거나 외장하드를 안 꽂음).
  final bool missing;

  const VideoSpec({
    required this.path,
    required this.fileSize,
    required this.fileModified,
    required this.fileCreated,
    this.metaCreationTime,
    this.ok = true,
    this.missing = false,
    this.interlaced = false,
    this.errorMessage,
    this.rawWidth = 0,
    this.rawHeight = 0,
    this.containerRotation = 0,
    this.frameRate = const Rational(30, 1),
    this.rFrameRate = const Rational(30, 1),
    this.isVfr = false,
    this.durationSec = 0,
    this.videoCodec = '',
    this.pixFmt = '',
    this.videoStreamBitrate,
    this.formatBitrate,
    this.sarNum = 1,
    this.sarDen = 1,
    this.colorTransfer,
    this.colorPrimaries,
    this.colorSpace,
    this.hasAudio = false,
    this.audioCodec,
    this.audioSampleRate,
    this.audioChannels,
    this.audioBitrate,
  });

  factory VideoSpec.failed(String path, String message) {
    DateTime mod = DateTime.now();
    DateTime created = DateTime.now();
    int size = 0;
    var missing = false;
    try {
      final st = File(path).statSync();
      missing = st.type == FileSystemEntityType.notFound;
      mod = st.modified;
      created = st.changed;
      size = st.size;
    } on Object {
      // 파일 자체를 못 읽는 경우도 있다. 기본값으로 둔다.
    }
    return VideoSpec(
      path: path,
      fileSize: size,
      fileModified: mod,
      fileCreated: created,
      ok: false,
      missing: missing,
      errorMessage: message,
    );
  }

  String get fileName => p.basename(path);

  bool get _rotSwaps => containerRotation == 90 || containerRotation == 270;

  /// 픽셀이 정사각형이 아닌가.
  bool get hasNonSquarePixels => sarNum != sarDen && sarNum > 0 && sarDen > 0;

  /// SAR 을 반영해 정사각 픽셀로 폈을 때의 가로 크기.
  int get _squaredWidth {
    if (!hasNonSquarePixels) return rawWidth;
    final w = (rawWidth * sarNum / sarDen).round();
    return w.isEven ? w : w + 1;
  }

  /// 회전 메타데이터와 픽셀 종횡비를 모두 적용한, 실제로 화면에 보이는 크기.
  /// UI 와 Planner 는 항상 이 값을 기준으로 판단해야 한다.
  int get displayWidth => _rotSwaps ? rawHeight : _squaredWidth;
  int get displayHeight => _rotSwaps ? _squaredWidth : rawHeight;

  bool get isPortrait => displayHeight > displayWidth;

  /// HDR 영상인가.
  /// 톤매핑 없이 SDR 로 인코딩하면 색이 빠져서 뿌옇게 나온다.
  bool get isHdr {
    final t = colorTransfer;
    return t == 'smpte2084' || t == 'arib-std-b67';
  }

  String get hdrKind {
    if (colorTransfer == 'smpte2084') return 'HDR10';
    if (colorTransfer == 'arib-std-b67') return 'HLG';
    return '';
  }

  /// 영상 트랙의 비트레이트(bps) 추정.
  /// 스트림에 명시돼 있으면 그걸 쓰고, 없으면 컨테이너 전체에서
  /// 오디오 몫을 빼서 역산한다.
  int get estimatedVideoBitrate {
    if (videoStreamBitrate != null && videoStreamBitrate! > 0) {
      return videoStreamBitrate!;
    }
    final audio = audioBitrate ?? (hasAudio ? 128000 : 0);
    if (formatBitrate != null && formatBitrate! > 0) {
      final v = formatBitrate! - audio;
      if (v > 0) return v;
    }
    if (durationSec > 0.1 && fileSize > 0) {
      final total = (fileSize * 8 / durationSec).round();
      final v = total - audio;
      if (v > 0) return v;
    }
    return 0;
  }

  /// 컨테이너 전체 비트레이트(bps). 예상 용량 비교용.
  int get totalBitrate {
    if (formatBitrate != null && formatBitrate! > 0) return formatBitrate!;
    if (durationSec > 0.1 && fileSize > 0) {
      return (fileSize * 8 / durationSec).round();
    }
    return 0;
  }

  /// "만든 날짜" 정렬 기준값.
  /// 촬영 메타데이터가 있으면 그걸 쓰고, 없으면(카카오톡 전달본 등)
  /// 파일이 만들어진 날짜로 폴백한다.
  DateTime get createdDate => metaCreationTime ?? fileCreated;

  /// 메타데이터가 아니라 파일 생성일로 폴백했는지.
  /// UI 에서 "(파일 기준)" 같은 표시를 붙일 때 쓴다.
  bool get createdDateIsFallback => metaCreationTime == null;

  /// 재인코딩 없이 이어붙일 수 있는지 판단할 때 쓰는 비교 키.
  /// 여기 들어간 값이 하나라도 다르면 무손실 이어붙이기가 불가능하다.
  String get concatCompatKey => [
    videoCodec,
    displayWidth,
    displayHeight,
    pixFmt,
    '$sarNum:$sarDen',
    containerRotation,
    frameRate.reduced().toFFmpegArg(),
    hasAudio ? (audioCodec ?? '') : 'noaudio',
    audioSampleRate ?? 0,
    audioChannels ?? 0,
    colorTransfer ?? '',
  ].join('|');
}

/// 영상 안의 한 구간(초).
class TimeRange {
  final double start;
  final double end;

  const TimeRange(this.start, this.end);

  double get length => end - start;

  bool contains(double t) => t >= start && t < end;

  Map<String, dynamic> toJson() => {'s': start, 'e': end};

  static TimeRange? fromJson(Object? o) {
    if (o is! Map) return null;
    final rs = o['s'];
    final re = o['e'];
    final s = rs is num ? rs.toDouble() : null;
    final e = re is num ? re.toDouble() : null;
    if (s == null || e == null || e <= s) return null;
    return TimeRange(s, e);
  }

  @override
  bool operator ==(Object other) =>
      other is TimeRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'TimeRange($start, $end)';
}

/// 소리 크기 단계. 슬라이더 대신 이름 붙은 몇 단계만 준다.
enum VolumeLevel {
  mute('소리 끄기', 0.0),
  low('작게', 0.5),
  normal('원래대로', 1.0),
  high('크게', 1.6),
  max('아주 크게', 2.5);

  final String label;
  final double gain;
  const VolumeLevel(this.label, this.gain);
}

/// 밝기 단계. 감마를 바꾼다 — 밝기(brightness)를 올리면 검은색까지 떠서
/// 뿌옇게 되지만, 감마는 중간 밝기만 끌어올려서 어두운 실내 영상이 자연스럽게 산다.
enum BrightnessLevel {
  darker('어둡게', 0.8),
  normal('원래대로', 1.0),
  brighter('조금 밝게', 1.25),
  brightest('밝게', 1.5);

  final String label;
  final double gamma;
  const BrightnessLevel(this.label, this.gamma);
}

/// 사용자가 영상 한 개에 한 편집. 값 객체라 바꿀 때는 새로 만든다.
class ClipEdit {
  /// 남길 구간들(시간순, 겹치지 않음). 비어 있으면 영상 전체를 쓴다.
  /// 앞뒤 자르기와 중간 잘라내기가 모두 이 하나로 표현된다.
  final List<TimeRange> keep;

  /// 영상 전체에 거는 값. 구간 효과([volumeAt] 등)가 그 구간에서는 이 값을 덮는다.
  /// 회전의 영상 전체 값은 [ClipItem.userRotation] 이다(목록의 회전 버튼과 같은 값).
  final VolumeLevel volume;
  final BrightnessLevel brightness;
  final double speed;

  /// 구간 효과. 종류마다 따로, 시간순, 겹치지 않음. 회전은 절대값(0/90/180/270).
  final List<Span<VolumeLevel>> volumeAt;
  final List<Span<BrightnessLevel>> brightnessAt;
  final List<Span<double>> speedAt;
  final List<Span<int>> rotationAt;

  const ClipEdit({
    this.keep = const [],
    this.volume = VolumeLevel.normal,
    this.brightness = BrightnessLevel.normal,
    this.speed = 1.0,
    this.volumeAt = const [],
    this.brightnessAt = const [],
    this.speedAt = const [],
    this.rotationAt = const [],
  });

  static const ClipEdit none = ClipEdit();

  bool get isTrimmed => keep.isNotEmpty;

  bool get hasRangeFx =>
      volumeAt.isNotEmpty ||
      brightnessAt.isNotEmpty ||
      speedAt.isNotEmpty ||
      rotationAt.isNotEmpty;

  bool get isDefault =>
      keep.isEmpty &&
      volume == VolumeLevel.normal &&
      brightness == BrightnessLevel.normal &&
      speed == 1.0 &&
      !hasRangeFx;

  ClipEdit copyWith({
    List<TimeRange>? keep,
    VolumeLevel? volume,
    BrightnessLevel? brightness,
    double? speed,
    List<Span<VolumeLevel>>? volumeAt,
    List<Span<BrightnessLevel>>? brightnessAt,
    List<Span<double>>? speedAt,
    List<Span<int>>? rotationAt,
  }) => ClipEdit(
    keep: keep ?? this.keep,
    volume: volume ?? this.volume,
    brightness: brightness ?? this.brightness,
    speed: speed ?? this.speed,
    volumeAt: volumeAt ?? this.volumeAt,
    brightnessAt: brightnessAt ?? this.brightnessAt,
    speedAt: speedAt ?? this.speedAt,
    rotationAt: rotationAt ?? this.rotationAt,
  );

  /// [r] 구간의 구간 효과를 모두 지운다.
  ClipEdit clearFx(TimeRange r) => copyWith(
    volumeAt: clearSpan(volumeAt, r),
    brightnessAt: clearSpan(brightnessAt, r),
    speedAt: clearSpan(speedAt, r),
    rotationAt: clearSpan(rotationAt, r),
  );

  /// 시각 [t] 에 걸리는 효과. [baseRotation] 은 영상 전체 회전.
  Fx fxAt(double t, int baseRotation) => Fx(
    volume: spanAt(volumeAt, t) ?? volume,
    brightness: spanAt(brightnessAt, t) ?? brightness,
    speed: spanAt(speedAt, t) ?? speed,
    rotation: spanAt(rotationAt, t) ?? baseRotation,
  );

  /// 구간 효과의 경계 시각들.
  List<double> get fxBounds => {
    for (final l in <List<Span<Object>>>[
      volumeAt,
      brightnessAt,
      speedAt,
      rotationAt,
    ])
      for (final s in l) ...[s.range.start, s.range.end],
  }.toList()..sort();

  static String _r(TimeRange r) =>
      '${r.start.toStringAsFixed(3)}-${r.end.toStringAsFixed(3)}';

  /// 작업 폴더 이름(이어하기 판정)에 들어가는 문자열.
  /// 여기 빠진 값이 있으면 자르기를 바꾼 뒤에도 예전 조각을 재사용한다.
  String get signature => [
    for (final r in keep) _r(r),
    volume.name,
    brightness.name,
    if (speed != 1.0) 'x$speed',
    for (final s in volumeAt) 'v${_r(s.range)}=${s.value.name}',
    for (final s in brightnessAt) 'b${_r(s.range)}=${s.value.name}',
    for (final s in speedAt) 's${_r(s.range)}=${s.value}',
    for (final s in rotationAt) 'r${_r(s.range)}=${s.value}',
  ].join(',');

  static List<Map<String, dynamic>> _spansJson<T>(
    List<Span<T>> l,
    Object Function(T) enc,
  ) => [
    for (final s in l) {...s.range.toJson(), 'v': enc(s.value)},
  ];

  static List<Span<T>> _spansFrom<T>(Object? raw, T? Function(Object?) dec) {
    final out = <Span<T>>[];
    if (raw is! List) return out;
    for (final o in raw) {
      final r = TimeRange.fromJson(o);
      if (r == null || o is! Map) continue;
      final v = dec(o['v']);
      if (v != null) out.add(Span(r, v));
    }
    out.sort((a, b) => a.range.start.compareTo(b.range.start));
    return out;
  }

  Map<String, dynamic> toJson() => {
    if (keep.isNotEmpty) 'keep': [for (final r in keep) r.toJson()],
    if (volume != VolumeLevel.normal) 'volume': volume.name,
    if (brightness != BrightnessLevel.normal) 'brightness': brightness.name,
    if (speed != 1.0) 'speed': speed,
    if (volumeAt.isNotEmpty) 'volumeAt': _spansJson(volumeAt, (v) => v.name),
    if (brightnessAt.isNotEmpty)
      'brightnessAt': _spansJson(brightnessAt, (v) => v.name),
    if (speedAt.isNotEmpty) 'speedAt': _spansJson(speedAt, (v) => v),
    if (rotationAt.isNotEmpty) 'rotationAt': _spansJson(rotationAt, (v) => v),
  };

  static double? _speedFrom(Object? v) {
    if (v is! num) return null;
    final d = v.toDouble();
    return d >= kMinSpeed && d <= kMaxSpeed ? d : null;
  }

  static int? _rotFrom(Object? v) =>
      v is int && const [0, 90, 180, 270].contains(v) ? v : null;

  /// 옛 파일(편집 정보 없음)이나 깨진 값은 편집 없음으로 읽는다.
  static ClipEdit fromJson(Object? o) {
    if (o is! Map) return none;
    final keep = <TimeRange>[];
    final raw = o['keep'];
    if (raw is List) {
      for (final r in raw) {
        final t = TimeRange.fromJson(r);
        if (t != null) keep.add(t);
      }
    }
    VolumeLevel? vol(Object? v) =>
        VolumeLevel.values.where((e) => e.name == v).firstOrNull;
    BrightnessLevel? bri(Object? v) =>
        BrightnessLevel.values.where((e) => e.name == v).firstOrNull;
    return ClipEdit(
      keep: normalizeRanges(keep),
      volume: vol(o['volume']) ?? VolumeLevel.normal,
      brightness: bri(o['brightness']) ?? BrightnessLevel.normal,
      speed: _speedFrom(o['speed']) ?? 1.0,
      volumeAt: _spansFrom(o['volumeAt'], vol),
      brightnessAt: _spansFrom(o['brightnessAt'], bri),
      speedAt: _spansFrom(o['speedAt'], _speedFrom),
      rotationAt: _spansFrom(o['rotationAt'], _rotFrom),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ClipEdit &&
      other.volume == volume &&
      other.brightness == brightness &&
      other.speed == speed &&
      _sameRanges(other.keep, keep) &&
      _sameList(other.volumeAt, volumeAt) &&
      _sameList(other.brightnessAt, brightnessAt) &&
      _sameList(other.speedAt, speedAt) &&
      _sameList(other.rotationAt, rotationAt);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(keep),
    volume,
    brightness,
    speed,
    Object.hashAll(volumeAt),
    Object.hashAll(brightnessAt),
    Object.hashAll(speedAt),
    Object.hashAll(rotationAt),
  );
}

bool _sameList<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _sameRanges(List<TimeRange> a, List<TimeRange> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 너무 짧은 조각은 버린다. 0.3초짜리 조각은 눈에 보이지도 않고
/// 인코더에 따라 프레임이 하나도 안 나와 이어붙이기가 깨진다.
const double kMinRangeSec = 0.5;

/// 구간들을 시간순으로 정렬하고, 겹치거나 맞닿은 것은 합치고,
/// 너무 짧은 것은 버린다.
List<TimeRange> normalizeRanges(List<TimeRange> input, {double? duration}) {
  final rs = <TimeRange>[];
  for (final r in input) {
    var s = r.start < 0 ? 0.0 : r.start;
    var e = r.end;
    if (duration != null && duration > 0 && e > duration) e = duration;
    if (e > s) rs.add(TimeRange(s, e));
  }
  rs.sort((a, b) => a.start.compareTo(b.start));
  final merged = <TimeRange>[];
  for (final r in rs) {
    if (merged.isNotEmpty && r.start <= merged.last.end + 0.001) {
      final last = merged.removeLast();
      merged.add(TimeRange(last.start, r.end > last.end ? r.end : last.end));
    } else {
      merged.add(r);
    }
  }
  return merged.where((r) => r.length >= kMinRangeSec).toList();
}

/// 목록에 올라간 클립 한 개. 실측 스펙 + 사용자가 손댄 설정.
class ClipItem {
  final String id;
  final VideoSpec spec;

  /// 사용자가 추가로 지정한 회전. 0/90/180/270.
  /// **화면에 보이는 상태 기준**으로 시계방향 회전이다.
  /// (컨테이너 회전 메타데이터가 이미 적용된 뒤에 추가로 도는 것)
  /// 바디캠이 뒤집혀 저장된 경우 180 을 준다.
  int userRotation;

  /// 자르기·소리·밝기 편집.
  ClipEdit edit;

  String? thumbnailPath;

  ClipItem({
    required this.id,
    required this.spec,
    this.userRotation = 0,
    this.edit = ClipEdit.none,
    this.thumbnailPath,
  });

  /// 실제로 쓰는 구간들. 자르지 않았으면 영상 전체 하나.
  List<TimeRange> get ranges =>
      edit.keep.isEmpty ? [TimeRange(0, spec.durationSec)] : edit.keep;

  /// 결과물에 들어가는 조각들. 남긴 구간마다, 그 안에서 효과가 바뀌는 곳에서 나뉜다.
  /// 길이를 모르는 영상(durationSec 0)은 나눌 수 없어 영상 전체 값 한 조각이다.
  List<Piece> get pieces {
    final out = <Piece>[];
    final bounds = edit.fxBounds;
    for (final r in ranges) {
      if (r.length <= 0 || bounds.isEmpty) {
        out.add(Piece(r, edit.fxAt(r.start, userRotation)));
        continue;
      }
      final cuts = [
        r.start,
        for (final b in bounds)
          if (b > r.start + 1e-6 && b < r.end - 1e-6) b,
        r.end,
      ];
      final sub = <Piece>[];
      for (var i = 0; i < cuts.length - 1; i++) {
        final pr = TimeRange(cuts[i], cuts[i + 1]);
        final fx = edit.fxAt(pr.start, userRotation);
        // 효과가 같은 이웃은 한 조각으로(경계가 다른 종류의 효과 끝일 수 있다).
        if (sub.isNotEmpty && sub.last.fx == fx) {
          sub[sub.length - 1] = Piece(
            TimeRange(sub.last.range.start, pr.end),
            fx,
          );
        } else {
          sub.add(Piece(pr, fx));
        }
      }
      for (var i = 0; i < sub.length; i++) {
        out.add(
          Piece(
            sub[i].range,
            sub[i].fx,
            seamBefore: i == 0,
            seamAfter: i == sub.length - 1,
          ),
        );
      }
    }
    return out;
  }

  /// 결과물에 들어가는 길이(속도 반영). 진행률·남은 시간·예상 용량은 모두 이 값으로 낸다.
  double get effectiveDuration {
    if (edit.speed == 1.0 && edit.speedAt.isEmpty) {
      return edit.keep.isEmpty
          ? spec.durationSec
          : edit.keep.fold<double>(0, (s, r) => s + r.length);
    }
    return pieces.fold<double>(0, (s, p) => s + p.outLength);
  }

  /// 다시 만들어야만 반영되는 손질이 있는가(회전 포함).
  bool get needsReencode => userRotation != 0 || !edit.isDefault;

  bool get _userRotSwaps => userRotation == 90 || userRotation == 270;

  /// 사용자 회전까지 반영한 최종 크기. 시퀀스 규격을 정할 때 이 값을 본다.
  int get finalWidth => _userRotSwaps ? spec.displayHeight : spec.displayWidth;
  int get finalHeight => _userRotSwaps ? spec.displayWidth : spec.displayHeight;

  bool get finalIsPortrait => finalHeight > finalWidth;

  double get aspect => finalHeight == 0 ? 0 : finalWidth / finalHeight;

  ClipItem copyWith({
    String? id,
    int? userRotation,
    ClipEdit? edit,
    String? thumbnailPath,
  }) => ClipItem(
    id: id ?? this.id,
    spec: spec,
    userRotation: userRotation ?? this.userRotation,
    edit: edit ?? this.edit,
    thumbnailPath: thumbnailPath ?? this.thumbnailPath,
  );
}

/// 목록 정렬 기준.
enum SortMode {
  name('이름'),

  /// 파일명 속 숫자의 어느 자리가 상위 키인지 스스로 알아내서 정렬한다.
  /// [detectNameKeyOrder] 참고.
  nameSmart('이름 (자동)'),

  /// 찍은 날짜(영상 속 촬영 시각). 모두 있을 때만 쓴다(clip_list 의 _sortByShot).
  createdDate('찍은 날짜'),
  modifiedDate('수정한 날짜'),
  duration('길이');

  final String label;
  const SortMode(this.label);
}

/// 파일명 자연 정렬.
///
/// 단순 문자열 비교를 쓰면 "영상10.mp4" 가 "영상2.mp4" 보다 앞에 온다.
/// 촬영 순서대로 번호를 매긴 파일을 넣었는데 순서가 뒤죽박죽이면
/// 사용자는 프로그램이 고장난 걸로 받아들인다. 숫자는 숫자로 비교한다.
int naturalCompare(String a, String b) {
  final la = a.toLowerCase();
  final lb = b.toLowerCase();
  int i = 0, j = 0;

  while (i < la.length && j < lb.length) {
    final ca = la.codeUnitAt(i);
    final cb = lb.codeUnitAt(j);
    final aDigit = ca >= 0x30 && ca <= 0x39;
    final bDigit = cb >= 0x30 && cb <= 0x39;

    if (aDigit && bDigit) {
      int si = i, sj = j;
      while (i < la.length &&
          la.codeUnitAt(i) >= 0x30 &&
          la.codeUnitAt(i) <= 0x39) {
        i++;
      }
      while (j < lb.length &&
          lb.codeUnitAt(j) >= 0x30 &&
          lb.codeUnitAt(j) <= 0x39) {
        j++;
      }
      final na = la.substring(si, i).replaceFirst(RegExp(r'^0+(?=\d)'), '');
      final nb = lb.substring(sj, j).replaceFirst(RegExp(r'^0+(?=\d)'), '');
      if (na.length != nb.length) return na.length - nb.length;
      final c = na.compareTo(nb);
      if (c != 0) return c;
    } else {
      if (ca != cb) return ca - cb;
      i++;
      j++;
    }
  }
  return (la.length - i) - (lb.length - j);
}

// --- 파일명 속 숫자의 자리 우선순위 추론 ------------------------------------

/// 카메라가 만든 파일명에서 "어느 자리가 상위 키인가"를 알아낸 결과.
///
/// 뒤에서 [tailDigits] 자리를 먼저 비교하고, 그 다음 앞부분을 비교한다.
/// [tailDigits] 가 0 이면 평범한 자연 정렬과 같다.
/// [goPro] 면 고프로 이름([_goProKey])으로 비교한다.
class NameKeyOrder {
  final int groupIndex;
  final int digits;
  final int tailDigits;
  final bool goPro;

  const NameKeyOrder({
    required this.groupIndex,
    required this.digits,
    required this.tailDigits,
  }) : goPro = false;

  const NameKeyOrder._goPro()
    : groupIndex = -1,
      digits = 0,
      tailDigits = 0,
      goPro = true;

  bool get isPlain => !goPro && (tailDigits <= 0 || tailDigits >= digits);

  static const NameKeyOrder plain = NameKeyOrder(
    groupIndex: -1,
    digits: 0,
    tailDigits: 0,
  );

  static const NameKeyOrder goProOrder = NameKeyOrder._goPro();
}

final RegExp _goProNew = RegExp(
  r'^(G[HXSP])(\d{2})(\d{4})(?!\d)',
  caseSensitive: false,
);
final RegExp _goProFirst = RegExp(r'^GOPR(\d{4})(?!\d)', caseSensitive: false);

/// 고프로 이름을 녹화 번호·종류·쪼갠 순번으로 나눈다. 고프로 이름이 아니면 null.
///
/// 긴 녹화는 여러 파일로 쪼개지는데 쪼갠 순번이 녹화 번호보다 앞에 온다.
///   요즘: GX010141, GX020141 (GH 는 H.264, GS 는 360도)
///   옛날: GOPR0141, GP010141, GP020141 (첫 파일만 GOPR)
/// 그래서 이름순으로는 여러 녹화의 첫 파일끼리, 둘째 파일끼리 모인다.
({int recording, String kind, int chapter})? _goProKey(String name) {
  final first = _goProFirst.firstMatch(name);
  if (first != null) {
    return (recording: int.parse(first.group(1)!), kind: 'GP', chapter: 0);
  }
  final m = _goProNew.firstMatch(name);
  if (m == null) return null;
  return (
    recording: int.parse(m.group(3)!),
    kind: m.group(1)!.toUpperCase(),
    chapter: int.parse(m.group(2)!),
  );
}

final RegExp _digitRun = RegExp(r'\d+');

/// 파일명 목록을 보고, 숫자의 뒷자리가 실제로는 상위 키인지 알아낸다.
///
/// 어떤 카메라는 이런 규칙으로 이름을 만든다.
///
///     E-10463, E-20463, E-30463, E-10464, E-20464, E-30464
///          ^^  ^^^
///          |   └── 날짜 (진짜 상위 키)
///          └────── 그날의 순번
///
/// 사람이 보기엔 날짜별로 묶여야 하는데, 숫자 전체(10463)를 하나로 보면
/// 10463 < 10464 < 20463 이 되어 날짜가 뒤섞인다.
///
/// ## 입력 순서에 기대면 안 된다
/// 처음에는 "파일을 훑으며 각 자릿수가 몇 번 바뀌는지" 세어 판단했는데,
/// 그 방법은 **넘어온 순서가 이미 촬영순일 때만** 맞는다. 실제로는 탐색기가
/// 이름순으로 정렬해 넘겨주므로(E-10463, E-10464, E-10465, E-20463 ...)
/// 변화 패턴이 정반대로 나와 감지에 실패했다.
///
/// 그래서 순서와 무관하게 **숫자의 생김새**만 본다. 앞부분이 묶음마다 다시
/// 처음부터 세는 순번이면(1·2·3 | 0463, 1·2·3 | 0464) 그 자리에서 나눈다.
///
/// 정렬 결과가 달라지는지만 보면 안 된다. IMG_0001~0012 도 끝 한 자리로
/// 나누면 결과가 달라져서, 평범한 번호에까지 물어보고 10, 1, 11, 2 로 섞었다.
///
/// 어느 쪽이 맞는지는 파일명만으로 확정할 수 없다. 그래서 이 함수는 후보를
/// 고를 뿐이고, 최종 판단은 사용자가 두 순서를 눈으로 보고 내린다.
NameKeyOrder detectNameKeyOrder(List<String> fileNames) {
  if (fileNames.length < 2) return NameKeyOrder.plain;
  final plainSorted = [...fileNames]..sort(naturalCompare);

  bool differs(NameKeyOrder order) => !_sameOrder(
    plainSorted,
    [...fileNames]..sort((a, b) => smartNameCompare(a, b, order)),
  );

  if (fileNames.every((n) => _goProKey(n) != null)) {
    return differs(NameKeyOrder.goProOrder)
        ? NameKeyOrder.goProOrder
        : NameKeyOrder.plain;
  }

  if (fileNames.length < 4) return NameKeyOrder.plain;

  // 확장자를 떼고 숫자 덩어리만 뽑는다.
  final rows = <List<String>>[];
  for (final name in fileNames) {
    final stem = name.contains('.')
        ? name.substring(0, name.lastIndexOf('.'))
        : name;
    final runs = _digitRun.allMatches(stem).map((m) => m.group(0)!).toList();
    if (runs.isEmpty) return NameKeyOrder.plain;
    rows.add(runs);
  }

  // 모든 파일이 같은 개수의 숫자 덩어리를 가져야 비교가 성립한다.
  final groupCount = rows.first.length;
  if (rows.any((r) => r.length != groupCount)) return NameKeyOrder.plain;

  for (var g = 0; g < groupCount; g++) {
    final col = rows.map((r) => r[g]).toList();

    // 자릿수가 제각각이면 자리 단위로 자르는 게 의미 없다.
    final len = col.first.length;
    if (len < 3 || col.any((s) => s.length != len)) continue;

    // 순번은 한두 자리, 묶음 번호는 두 자리 이상으로 본다.
    for (var head = 1; head <= 2 && len - head >= 2; head++) {
      if (!_looksLikeCounterFirst(col, head)) continue;
      final order = NameKeyOrder(
        groupIndex: g,
        digits: len,
        tailDigits: len - head,
      );
      if (differs(order)) return order;
    }
  }

  return NameKeyOrder.plain;
}

/// 숫자들의 앞 [head] 자리가 묶음(나머지 자리)마다 다시 세는 순번처럼 보이는지.
bool _looksLikeCounterFirst(List<String> numbers, int head) {
  final distinct = numbers.toSet().toList()..sort();

  // 촘촘히 이어지는 번호는 그냥 하나씩 늘어난 것이다(몇 개 지웠더라도).
  final lo = BigInt.parse(distinct.first);
  final hi = BigInt.parse(distinct.last);
  if (hi - lo < BigInt.from(distinct.length * 4)) return false;

  final groups = <String, Set<String>>{};
  for (final s in distinct) {
    groups.putIfAbsent(s.substring(head), () => {}).add(s.substring(0, head));
  }
  if (!groups.values.any((h) => h.length > 1)) return false;

  // 순번의 첫 자리가 0 이면 두 자리 순번(01, 02 … 12)을 반으로 자른 것이다.
  final first = distinct.first.substring(0, head);
  if (int.parse(first) == 0) return false;

  // 다시 세는 순번이면 묶음 대부분이 같은 번호에서 시작한다.
  final restarted = groups.values.where((h) => h.contains(first)).length;
  return restarted * 2 >= groups.length;
}

bool _sameOrder(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// [order] 가 가리키는 자리를 상위 키로 삼아 비교한다.
int smartNameCompare(String a, String b, NameKeyOrder order) {
  if (order.isPlain) return naturalCompare(a, b);

  if (order.goPro) {
    final ga = _goProKey(a);
    final gb = _goProKey(b);
    if (ga == null || gb == null) return naturalCompare(a, b);
    var c = ga.recording - gb.recording;
    if (c == 0) c = ga.kind.compareTo(gb.kind);
    if (c == 0) c = ga.chapter - gb.chapter;
    return c != 0 ? c : naturalCompare(a, b);
  }

  final ka = _keyOf(a, order);
  final kb = _keyOf(b, order);
  if (ka == null || kb == null) return naturalCompare(a, b);

  // 뒷자리(상위 키) 먼저, 그 다음 앞자리.
  final t = ka.tail.compareTo(kb.tail);
  if (t != 0) return t;
  final h = ka.head.compareTo(kb.head);
  if (h != 0) return h;
  return naturalCompare(a, b);
}

({String head, String tail})? _keyOf(String name, NameKeyOrder order) {
  final stem = name.contains('.')
      ? name.substring(0, name.lastIndexOf('.'))
      : name;
  final runs = _digitRun.allMatches(stem).map((m) => m.group(0)!).toList();
  if (order.groupIndex >= runs.length) return null;
  final s = runs[order.groupIndex];
  if (s.length != order.digits) return null;
  final cut = order.digits - order.tailDigits;
  return (head: s.substring(0, cut), tail: s.substring(cut));
}

void sortClips(
  List<ClipItem> clips,
  SortMode mode, {
  bool descending = false,
  NameKeyOrder? nameKeyOrder,
}) {
  final order =
      nameKeyOrder ??
      (mode == SortMode.nameSmart
          ? detectNameKeyOrder(clips.map((c) => c.spec.fileName).toList())
          : NameKeyOrder.plain);

  int cmp(ClipItem a, ClipItem b) {
    switch (mode) {
      case SortMode.name:
        return naturalCompare(a.spec.fileName, b.spec.fileName);
      case SortMode.nameSmart:
        return smartNameCompare(a.spec.fileName, b.spec.fileName, order);
      case SortMode.createdDate:
        return a.spec.createdDate.compareTo(b.spec.createdDate);
      case SortMode.modifiedDate:
        return a.spec.fileModified.compareTo(b.spec.fileModified);
      case SortMode.duration:
        return a.spec.durationSec.compareTo(b.spec.durationSec);
    }
  }

  clips.sort((a, b) => descending ? cmp(b, a) : cmp(a, b));
}

// --- 사람이 읽는 포맷터 -------------------------------------------------

String formatDuration(double seconds) {
  if (seconds <= 0) return '0:00';
  final total = seconds.round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  if (h > 0)
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  return '$m:${s.toString().padLeft(2, '0')}';
}

String formatDurationKorean(double seconds) {
  if (seconds <= 0) return '0초';
  final total = seconds.round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final parts = <String>[];
  if (h > 0) parts.add('$h시간');
  if (m > 0) parts.add('$m분');
  if (s > 0 && h == 0) parts.add('$s초');
  return parts.isEmpty ? '0초' : parts.join(' ');
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  const gb = 1024 * 1024 * 1024;
  const mb = 1024 * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  return '${(bytes / mb).toStringAsFixed(0)} MB';
}

/// 비트레이트를 Mbps 로. 10Mbps 미만은 소수 1자리까지.
String formatBitrate(int bps) {
  if (bps <= 0) return '-';
  final mbps = bps / 1000000;
  if (mbps >= 10) return '${mbps.round()} Mbps';
  if (mbps >= 1) return '${mbps.toStringAsFixed(1)} Mbps';
  return '${(bps / 1000).round()} kbps';
}

/// 해상도에 붙는 통칭. 사용자가 아는 단어로.
String resolutionNickname(int w, int h) {
  final long = w > h ? w : h;
  final short = w > h ? h : w;
  if (long >= 7000) return '8K';
  if (long >= 3800 && short >= 2100) return '4K UHD';
  if (long >= 3800) return '4K';
  if (long >= 2500 && short >= 1400) return 'QHD';
  if (long >= 1900 && short >= 1000) return 'Full HD';
  if (long >= 1250 && short >= 700) return 'HD';
  if (long >= 850) return 'SD';
  return '저해상도';
}

/// 영상들의 '찍은 날짜'. 모두 촬영 시각(영상 속 정보)이 있으면 그것, 하나라도
/// 없으면 모두 수정한 날짜. 섞어 쓰면 서로 다른 기준이라 순서·범위가 틀어진다.
/// [찍은 날짜순] 정렬·이름의 찍은 날짜·결과물에 적는 촬영 시각이 모두 이 규칙.
List<DateTime> shotTimes(Iterable<ClipItem> clips) {
  final valid = clips.where((c) => c.spec.ok).toList();
  final allMeta = valid.every((c) => c.spec.metaCreationTime != null);
  return [
    for (final c in valid)
      allMeta ? c.spec.metaCreationTime! : c.spec.fileModified,
  ];
}
