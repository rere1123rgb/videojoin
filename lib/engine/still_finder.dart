import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ffmpeg_tools.dart';
import 'models.dart';
import 'suspend.dart';

/// 화면이 거의 안 바뀌는(또는 까만) 구간 하나.
class StillSpan {
  final double start;
  final double end;

  /// 까만 화면(렌즈를 가렸거나 꺼진 것)이 대부분인가.
  final bool dark;

  const StillSpan(this.start, this.end, {this.dark = false});

  double get length => end - start;

  @override
  String toString() =>
      'StillSpan(${start.toStringAsFixed(1)}~${end.toStringAsFixed(1)}${dark ? ', dark' : ''})';
}

/// 키프레임 하나를 잰 값.
class StillSample {
  final double t;

  /// 앞 키프레임과의 평균 밝기 차(0~255, 작게 줄인 화면 기준).
  final double diff;

  /// 평균 밝기(0~255).
  final double luma;

  const StillSample(this.t, this.diff, this.luma);
}

/// 멈춘 장면 찾기.
///
/// 자전거를 타다 멈추거나, 카메라를 켜 둔 채 자리를 비운 장면을 찾는다.
/// 키프레임만 작게 풀어서(빠름) 앞 키프레임과의 차이를 재고, 차이가 아주 작은
/// 키프레임이 [minSec] 이상 이어지는 곳을 돌려준다. 까만 화면도 멈춘 것으로 본다.
///
/// 기준값([stillDiff])은 시험 영상으로 맞췄다. 실제 자전거 영상에서의 적중률은
/// 사용자 확인이 필요하다(바람·그림자·지나가는 사람은 움직임으로 잡힐 수 있다).
class StillFinder {
  /// 같은 실행 안에서는 한 번 잰 값을 다시 쓴다(편집 창·메인 창·자동 다듬기 공용).
  static final Map<String, List<StillSample>> cache = {};

  /// [cache] 의 키. 같은 파일이라도 바뀌었으면 다시 잰다.
  static String keyOf(VideoSpec spec) =>
      '${spec.path}|${spec.fileSize}|${spec.fileModified.millisecondsSinceEpoch}';

  final FFTools tools;

  /// 이보다 차이가 작으면 멈춘 것으로 본다.
  static const double stillDiff = 1.5;

  /// 이보다 어두우면 까만 화면.
  static const double darkLuma = 20;

  /// 멈춘 구간 사이에 잠깐 움직인 것(지나가는 사람 등)은 이 길이까지 무시한다.
  static const double bridgeSec = 3;

  StillFinder(this.tools);

  /// 키프레임마다 잰 값. 실패하면 빈 목록. [onProgress] 는 0~1.
  Future<List<StillSample>> measure(
    VideoSpec spec, {
    void Function(double)? onProgress,
    bool Function()? cancelled,
  }) async {
    final args = [
      '-hide_banner', '-nostdin', '-v', 'info',
      '-skip_frame', 'nokey',
      '-i', spec.path,
      '-an', '-sn', '-dn',
      '-vf',
      // 아주 작게(64px) 줄여서 재면 카메라 잡음은 평균되어 사라지고, 화면이
      // 흘러가는 움직임만 남는다(예: 달리는 화면 39, 천천히 걷기 6,
      // 멈춤+강한 잡음 0.3, 까만 화면 0).
      'scale=64:-2:flags=area,signalstats,'
          'metadata=print:key=lavfi.signalstats.YDIF,'
          'metadata=print:key=lavfi.signalstats.YAVG',
      '-f', 'null', '-',
    ];
    final proc = await Process.start(tools.ffmpegPath, args);
    ProcessGuard.attach(proc.pid);
    unawaited(proc.stdout.drain<void>());
    final samples = <StillSample>[];
    double? t;
    double? diff;
    final ptsRe = RegExp(r'pts_time:([0-9.]+)');
    final ydifRe = RegExp(r'lavfi\.signalstats\.YDIF=([0-9.]+)');
    final yavgRe = RegExp(r'lavfi\.signalstats\.YAVG=([0-9.]+)');
    final dur = spec.durationSec;
    // ffmpeg 가 아무 말 없이 멈춰도 끝낼 수 있게: 출력을 기다리지 않고 주기적으로
    // 중지 여부를 보고, 한동안 출력이 없으면 멈춘 것으로 보고 끈다.
    var killed = false;
    var last = DateTime.now();
    final watch = Timer.periodic(const Duration(milliseconds: 300), (_) {
      final stop = cancelled?.call() ?? false;
      if (stop || DateTime.now().difference(last) > stallTimeout) {
        killed = true;
        proc.kill(ProcessSignal.sigkill);
      }
    });
    try {
      await for (final line
          in proc.stderr
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        last = DateTime.now();
        if (killed || (cancelled?.call() ?? false)) {
          killed = true;
          proc.kill(ProcessSignal.sigkill);
          break;
        }
        final pm = ptsRe.firstMatch(line);
        if (pm != null) {
          final v = double.parse(pm.group(1)!);
          // 같은 프레임의 두 번째 metadata 줄도 pts 를 다시 찍는다.
          if (t == null || (v - t).abs() > 1e-6) {
            t = v;
            diff = null;
          }
          continue;
        }
        final dm = ydifRe.firstMatch(line);
        if (dm != null) {
          diff = double.parse(dm.group(1)!);
          continue;
        }
        final am = yavgRe.firstMatch(line);
        if (am != null && t != null && diff != null) {
          samples.add(StillSample(t, diff, double.parse(am.group(1)!)));
          if (dur > 0) onProgress?.call((t / dur).clamp(0.0, 1.0));
        }
      }
      await proc.exitCode;
    } finally {
      watch.cancel();
    }
    return killed ? const [] : samples;
  }

  /// 이만큼 ffmpeg 출력이 없으면 멈춘 것으로 보고 끈다.
  static Duration stallTimeout = const Duration(seconds: 60);

  /// 잰 값에서 멈춘 구간을 고른다. [minSec] 보다 짧은 것은 뺀다.
  static List<StillSpan> spansFrom(
    List<StillSample> s, {
    double minSec = 20,
    double? duration,
  }) {
    if (s.length < 2) return const [];
    // 키프레임 i 가 앞 키프레임과 거의 같으면 [t(i-1), t(i)] 를 멈춘 것으로 본다.
    final raw = <(double, double, bool)>[];
    for (var i = 1; i < s.length; i++) {
      final dark = s[i].luma < darkLuma && s[i - 1].luma < darkLuma;
      if (s[i].diff < stillDiff || dark) {
        raw.add((s[i - 1].t, s[i].t, dark));
      }
    }
    // 이어 붙이기(짧은 움직임은 다리 놓기).
    final merged = <(double, double, double)>[]; // 시작, 끝, 까만 길이
    for (final r in raw) {
      final len = r.$2 - r.$1;
      if (merged.isNotEmpty && r.$1 - merged.last.$2 <= bridgeSec) {
        final m = merged.removeLast();
        merged.add((m.$1, r.$2, m.$3 + (r.$3 ? len : 0)));
      } else {
        merged.add((r.$1, r.$2, r.$3 ? len : 0));
      }
    }
    final end = duration;
    return [
      for (final m in merged)
        if (m.$2 - m.$1 >= minSec)
          StillSpan(
            m.$1,
            // 마지막 키프레임 뒤 끝까지 멈춰 있었으면 영상 끝까지로 본다.
            end != null && end - m.$2 < 1.5 ? end : m.$2,
            dark: m.$3 > (m.$2 - m.$1) / 2,
          ),
    ];
  }
}
