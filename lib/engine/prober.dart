import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'ffmpeg_tools.dart';
import 'models.dart';
import 'rational.dart';
import 'seek.dart';

/// ffprobe 로 영상 파일의 실제 스펙을 읽어낸다.
class Prober {
  final FFTools tools;

  const Prober(this.tools);

  /// 동시에 돌릴 ffprobe 개수. 너무 늘리면 디스크가 병목이 되고
  /// 너무 줄이면 파일 100개 넣었을 때 목록이 늦게 뜬다.
  static const int concurrency = 6;

  Future<VideoSpec> probe(String rawPath) async {
    // 여기서 반드시 절대 경로로 고정한다.
    // Executor 는 ffmpeg 을 임시 작업 폴더에서 실행하기 때문에,
    // 상대 경로가 남아 있으면 그 폴더 기준으로 해석되어 파일을 못 찾는다.
    final path = p.normalize(p.absolute(rawPath));

    final file = File(path);
    if (!file.existsSync()) {
      return VideoSpec.failed(path, '파일을 찾을 수 없습니다.');
    }

    final res = await runCaptured(tools.ffprobePath, [
      '-v',
      'error',
      '-print_format',
      'json',
      '-show_format',
      '-show_streams',
      ...SeekPlan.probeArgs(path),
      path,
    ], timeout: const Duration(seconds: 60));

    if (!res.ok || res.stdout.trim().isEmpty) {
      final msg = res.stderr.trim().isEmpty
          ? '영상 정보를 읽을 수 없습니다.'
          : _friendlyProbeError(res.stderr);
      return VideoSpec.failed(path, msg);
    }

    Map<String, dynamic> json;
    try {
      json = jsonDecode(res.stdout) as Map<String, dynamic>;
    } on Object {
      return VideoSpec.failed(path, '영상 정보를 해석할 수 없습니다.');
    }

    return _build(path, json);
  }

  Future<List<VideoSpec>> probeAll(
    List<String> paths, {
    void Function(int done, int total)? onProgress,
  }) async {
    final results = List<VideoSpec?>.filled(paths.length, null);
    var done = 0;
    var next = 0;

    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= paths.length) return;
        results[i] = await probe(paths[i]);
        done++;
        onProgress?.call(done, paths.length);
      }
    }

    final workers = List.generate(
      paths.length < concurrency ? paths.length : concurrency,
      (_) => worker(),
    );
    await Future.wait(workers);

    return results.map((e) => e!).toList();
  }

  VideoSpec _build(String path, Map<String, dynamic> json) {
    final streams = (json['streams'] as List?) ?? const [];
    final format =
        (json['format'] as Map?)?.cast<String, dynamic>() ?? const {};

    Map<String, dynamic>? video;
    Map<String, dynamic>? audio;
    for (final s in streams) {
      final m = (s as Map).cast<String, dynamic>();
      final type = m['codec_type'] as String?;
      // 앨범아트/썸네일이 video 스트림으로 잡히는 경우가 있다. 걸러낸다.
      final disp = (m['disposition'] as Map?)?.cast<String, dynamic>();
      final isCover = (disp?['attached_pic'] ?? 0) == 1;
      if (type == 'video' && !isCover && video == null) video = m;
      if (type == 'audio' && audio == null) audio = m;
    }

    if (video == null) {
      return VideoSpec.failed(path, '영상 트랙이 없는 파일입니다.');
    }

    final st = File(path).statSync();

    final rawWidth = _toInt(video['width']) ?? 0;
    final rawHeight = _toInt(video['height']) ?? 0;
    if (rawWidth <= 0 || rawHeight <= 0) {
      return VideoSpec.failed(path, '영상 크기를 읽을 수 없습니다.');
    }

    // --- 프레임레이트 ---
    // avg_frame_rate: 전체 프레임 수 / 재생시간 (실제 평균)
    // r_frame_rate  : 가장 짧은 프레임 간격의 역수 (VFR 이면 크게 튄다)
    final avg = Rational.tryParse(video['avg_frame_rate'] as String?);
    final rFr = Rational.tryParse(video['r_frame_rate'] as String?);

    // avg 대비 r 이 15% 이상 높으면 가변 프레임레이트로 본다.
    // 폰으로 찍은 영상이 대부분 여기 걸린다. CFR 로 강제하지 않으면
    // 이어붙인 뒤 뒤로 갈수록 소리가 어긋난다.
    final isVfr =
        avg != null &&
        rFr != null &&
        avg.toDouble() > 0 &&
        rFr.toDouble() > avg.toDouble() * 1.15;

    // 고정 프레임레이트라면 r_frame_rate 가 더 정확하다.
    // avg_frame_rate 는 (전체 프레임 수 / 재생시간)이라서, 이어붙인 파일처럼
    // 이음매에 미세한 갭이 있으면 30p 인데 29.89p 로 계산된다.
    // r_frame_rate 는 프레임 간격 자체를 보므로 30/1, 30000/1001 같은
    // 정확한 분수가 그대로 나온다.
    // 반대로 가변 프레임레이트에서는 r 이 최단 간격 기준이라 크게 튀므로
    // 이때는 평균값인 avg 를 써야 한다.
    final frameRate = (isVfr ? avg : (rFr ?? avg)) ?? const Rational(30, 1);
    final rFrameRate = rFr ?? frameRate;

    // --- 회전 ---
    final rotation = _extractRotation(video);

    // --- 픽셀 종횡비 ---
    final sar = _extractSar(video);

    // --- 재생시간 ---
    // 화면 길이를 기준으로 한다. 파일 전체 길이(format)는 소리가 화면보다
    // 길면 소리 끝까지 세는데, 그 길이로 조각을 만들면 이음매에서 화면이
    // 그만큼 멈춘다(예: 소리가 0.15초 길면 0.19초 멈춤). 화면 길이가
    // 엉뚱한 파일(절반 미만, 전체보다 김)은 전체 길이를 쓴다.
    final fmtDur = _toDouble(format['duration']) ?? 0;
    final vidDur = _toDouble(video['duration']) ?? 0;
    var duration = fmtDur;
    if (vidDur > 0 &&
        (fmtDur <= 0 || (vidDur >= fmtDur * 0.5 && vidDur <= fmtDur + 0.1))) {
      duration = vidDur;
    }
    if (duration <= 0) {
      // 일부 avi/mkv 는 duration 이 비어 있다. 프레임 수로 역산.
      final nb = _toInt(video['nb_frames']);
      if (nb != null && nb > 0 && frameRate.toDouble() > 0) {
        duration = nb / frameRate.toDouble();
      }
    }

    return VideoSpec(
      path: path,
      fileSize: st.size,
      fileModified: st.modified,
      // Windows 에서 FileStat.changed 는 파일 생성 시각이다.
      fileCreated: st.changed,
      metaCreationTime: _extractCreationTime(format, video),
      rawWidth: rawWidth,
      rawHeight: rawHeight,
      containerRotation: rotation,
      frameRate: frameRate,
      rFrameRate: rFrameRate,
      isVfr: isVfr,
      durationSec: duration,
      videoCodec: (video['codec_name'] as String?) ?? '',
      pixFmt: (video['pix_fmt'] as String?) ?? '',
      interlaced: const {'tt', 'bb', 'tb', 'bt'}.contains(video['field_order']),
      videoStreamBitrate: _toInt(video['bit_rate']),
      formatBitrate: _toInt(format['bit_rate']),
      sarNum: sar.$1,
      sarDen: sar.$2,
      colorTransfer: video['color_transfer'] as String?,
      colorPrimaries: video['color_primaries'] as String?,
      colorSpace: video['color_space'] as String?,
      hasAudio: audio != null,
      audioCodec: audio?['codec_name'] as String?,
      audioSampleRate: _toInt(audio?['sample_rate']),
      audioChannels: _toInt(audio?['channels']),
      audioBitrate: _toInt(audio?['bit_rate']),
    );
  }

  /// 회전 메타데이터를 시계방향 0/90/180/270 으로 정규화한다.
  ///
  /// 두 가지 표기가 공존한다:
  ///  - `tags.rotate` : 구형 mov/mp4. 이미 시계방향 각도다. ("90")
  ///  - `side_data_list[].rotation` : displaymatrix. ffprobe 는 이걸
  ///    **반시계** 각도로 내보낸다. 세로로 찍은 폰 영상이 보통 -90 이고,
  ///    이는 "시계방향 90도 돌려서 보여줘라"를 뜻한다. 그래서 부호를 뒤집는다.
  static int _extractRotation(Map<String, dynamic> video) {
    final sideList = video['side_data_list'] as List?;
    if (sideList != null) {
      for (final sd in sideList) {
        final m = (sd as Map).cast<String, dynamic>();
        final r = _toDouble(m['rotation']);
        if (r != null) {
          return _normalizeAngle(-r.round());
        }
      }
    }

    final tags = (video['tags'] as Map?)?.cast<String, dynamic>();
    final rotate = tags?['rotate'] ?? tags?['Rotate'];
    if (rotate != null) {
      final r = _toDouble(rotate);
      if (r != null) return _normalizeAngle(r.round());
    }

    return 0;
  }

  /// 픽셀 종횡비를 (분자, 분모)로 뽑는다.
  /// ffprobe 는 "32:27" 형태로 준다. 알 수 없으면 "0:1" 이나 "N/A" 가 오는데
  /// 이 경우 정사각 픽셀(1:1)로 간주한다.
  static (int, int) _extractSar(Map<String, dynamic> video) {
    final raw = video['sample_aspect_ratio'] as String?;
    if (raw == null || raw.trim().isEmpty || raw == 'N/A') return (1, 1);
    final parts = raw.split(':');
    if (parts.length != 2) return (1, 1);
    final n = int.tryParse(parts[0].trim());
    final d = int.tryParse(parts[1].trim());
    if (n == null || d == null || n <= 0 || d <= 0) return (1, 1);
    return (n, d);
  }

  /// 임의의 각도를 0/90/180/270 중 하나로 스냅한다.
  static int _normalizeAngle(int deg) {
    var a = deg % 360;
    if (a < 0) a += 360;
    // 45도 단위 반올림 후 90 단위로 스냅
    final snapped = ((a + 45) ~/ 90 * 90) % 360;
    return snapped;
  }

  /// 촬영 시각. 아이폰은 로컬 오프셋이 붙은 전용 태그를 따로 갖고 있어서
  /// 그쪽을 먼저 본다. 일반 creation_time 은 UTC 라 로컬로 변환한다.
  static DateTime? _extractCreationTime(
    Map<String, dynamic> format,
    Map<String, dynamic> video,
  ) {
    final fTags = (format['tags'] as Map?)?.cast<String, dynamic>() ?? const {};
    final vTags = (video['tags'] as Map?)?.cast<String, dynamic>() ?? const {};

    final candidates = <String?>[
      fTags['com.apple.quicktime.creationdate'] as String?,
      fTags['creation_time'] as String?,
      vTags['creation_time'] as String?,
      fTags['date'] as String?,
    ];

    for (final c in candidates) {
      if (c == null || c.trim().isEmpty) continue;
      try {
        final dt = DateTime.parse(c.trim());
        // 1970 근처나 미래 값은 쓰레기로 본다.
        if (dt.year < 1990 ||
            dt.isAfter(DateTime.now().add(const Duration(days: 2)))) {
          continue;
        }
        return dt.toLocal();
      } on Object {
        continue;
      }
    }
    return null;
  }

  static String _friendlyProbeError(String stderr) {
    final s = stderr.toLowerCase();
    if (s.contains('permission denied')) {
      return '파일을 열 권한이 없습니다.';
    }
    if (s.contains('invalid data found') || s.contains('moov atom not found')) {
      return '파일이 손상되었거나 지원하지 않는 형식입니다.';
    }
    if (s.contains('no such file')) {
      return '파일을 찾을 수 없습니다.';
    }
    return '영상 정보를 읽을 수 없습니다.';
  }

  static int? _toInt(Object? v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is double) return v.round();
    if (v is String) {
      if (v == 'N/A' || v.trim().isEmpty) return null;
      return int.tryParse(v) ?? double.tryParse(v)?.round();
    }
    return null;
  }

  static double? _toDouble(Object? v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    if (v is String) {
      if (v == 'N/A' || v.trim().isEmpty) return null;
      return double.tryParse(v);
    }
    return null;
  }
}
