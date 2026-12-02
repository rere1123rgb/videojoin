// 구간 효과(구간 속도·밝기·소리·회전)와 영상 전체 속도가 실제 결과물에 맞게
// 나오는지 진짜 ffmpeg 으로 만들어 ffprobe 로 잰다.
//
//   flutter test test/range_fx_render_e2e_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/clip_fx.dart';
import 'package:videojoin/engine/encoder_support.dart';
import 'package:videojoin/engine/executor.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/job_log.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/prober.dart';
import 'package:videojoin/engine/rational.dart';
import 'package:videojoin/engine/transitions.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

Future<Map<String, dynamic>> _probe(String path) async {
  final r = await Process.run(_tools.ffprobePath, [
    '-v', 'error',
    '-show_entries', 'format=duration:stream=codec_type,duration,width,height',
    '-of', 'json',
    path,
  ], stdoutEncoding: utf8);
  return jsonDecode(r.stdout as String) as Map<String, dynamic>;
}

/// 구간 [start, start+len) 의 평균 음량(dB). 무음이면 -91 근처.
Future<double> _meanVolume(String path, double start, double len) async {
  final r = await Process.run(_tools.ffmpegPath, [
    '-hide_banner', '-nostdin',
    '-ss', '$start', '-t', '$len',
    '-i', path,
    '-af', 'volumedetect',
    '-f', 'null', '-',
  ], stderrEncoding: utf8);
  final m = RegExp(r'mean_volume: (-?[\d.]+) dB')
      .firstMatch(r.stderr as String);
  return m == null ? -999 : double.parse(m.group(1)!);
}

/// 시각 t 의 평균 밝기(Y, 0~255).
Future<double> _meanLuma(String path, double t) async {
  final r = await Process.run(_tools.ffmpegPath, [
    '-hide_banner', '-nostdin',
    '-ss', '$t', '-i', path,
    '-frames:v', '1',
    '-vf', 'signalstats,metadata=print:key=lavfi.signalstats.YAVG',
    '-f', 'null', '-',
  ], stderrEncoding: utf8);
  final m = RegExp(r'YAVG=([\d.]+)').firstMatch(r.stderr as String);
  return m == null ? -1 : double.parse(m.group(1)!);
}

Span<T> _sp<T>(double a, double b, T v) => Span(TimeRange(a, b), v);

void main() {
  late Directory work;

  setUpAll(() {
    work = Directory.systemTemp.createTempSync('vj_rangefx_e2e_');
  });
  tearDownAll(() => forceDeleteDir(work));

  Future<({String out, double dur, double vd, double ad, int w, int h})> render(
    List<ClipItem> clips,
    String name, {
    bool smooth = false,
    int width = 640,
    int height = 360,
  }) async {
    final s = OutputSettings(
      lossless: false,
      width: width,
      height: height,
      frameRate: const Rational(30, 1),
      videoBitrate: 2000000,
      useGpu: false,
      smoothTransitions: smooth,
      outputDir: work.path,
      outputName: name,
    );
    final logFile = File(p.join(work.path, '$name.log'));
    final ex = Executor(
      tools: _tools,
      encoders: const EncoderSupport(),
      log: JobLog(logFile),
    );
    final ev = await ex.run(clips, s).toList();
    expect(ev.last.stage, JobStage.done,
        reason: '${ev.last.message} ${ev.last.errorMessage ?? ''}\n'
            '${logFile.existsSync() ? logFile.readAsStringSync() : ''}');
    final info = await _probe(s.outputPath);
    final streams = (info['streams'] as List).cast<Map>();
    final v = streams.firstWhere((x) => x['codec_type'] == 'video');
    final a = streams.firstWhere((x) => x['codec_type'] == 'audio');
    return (
      out: s.outputPath,
      dur: double.parse(info['format']['duration'] as String),
      vd: double.parse(v['duration'] as String),
      ad: double.parse(a['duration'] as String),
      w: v['width'] as int,
      h: v['height'] as int,
    );
  }

  test('구간 속도·밝기·무음: 길이, 소리, 밝기가 구간마다 맞게 나온다', () async {
    final spec = await Prober(_tools).probe(p.join(_root, 'testdata', 'same_a.mp4'));
    expect(spec.ok, isTrue);
    expect(spec.durationSec, closeTo(4.0, 0.1));

    // 원본 0~1 보통 / 1~2 가장 밝게 / 2~3 4배 빠르게 / 3~4 소리 끔
    // 결과물: 0~1 보통, 1~2 밝게, 2~2.25 빠르게, 2.25~3.25 무음
    ClipItem mk(String id, ClipEdit e) => ClipItem(id: id, spec: spec, edit: e);
    final edited = mk(
      'a',
      ClipEdit(
        brightnessAt: [_sp(1, 2, BrightnessLevel.brightest)],
        speedAt: [_sp(2, 3, 4.0)],
        volumeAt: [_sp(3, 4, VolumeLevel.mute)],
      ),
    );
    final dSrc = spec.durationSec;
    final expected = (dSrc - 1) + 0.25; // 전체 − 4배 구간이 줄인 0.75
    expect(edited.effectiveDuration, closeTo(expected, 1e-6));
    expect(edited.pieces.length, 4);
    expect(
        flattenPieces([edited]).fold<double>(0, (a, r) => a + pieceOutSec(r)),
        closeTo(expected, 1e-6));

    final r = await render([edited], 'rangefx');
    printOnFailure('dur=${r.dur} expected=$expected v=${r.vd} a=${r.ad}');
    // ignore: avoid_print
    print('rangefx: dur=${r.dur} expected=$expected v=${r.vd} a=${r.ad}');
    expect(r.dur, closeTo(expected, 0.25), reason: 'total duration');
    expect((r.vd - r.ad).abs(), lessThan(0.15), reason: '화면 ${r.vd}, 소리 ${r.ad}');

    final loud = await _meanVolume(r.out, 0.1, 0.8);
    final muted = await _meanVolume(r.out, 2.4, 0.7);
    // ignore: avoid_print
    print('rangefx volume: normal=$loud muted=$muted');
    expect(muted, greaterThan(-200), reason: '측정 실패');
    expect(muted, lessThan(-60), reason: 'muted=$muted');
    expect(loud, greaterThan(-50), reason: 'loud=$loud');

    // 같은 원본 시각(1.5초)을 밝게 한 것과 안 한 것을 비교한다(장면 내용 차이 제거).
    final plain = await render([mk('p', ClipEdit.none)], 'rangefx_plain');
    final brightLuma = await _meanLuma(r.out, 1.5);
    final normalLuma = await _meanLuma(plain.out, 1.5);
    // ignore: avoid_print
    print('rangefx luma: bright=$brightLuma normal(same scene)=$normalLuma');
    expect(normalLuma, greaterThan(10), reason: '측정 실패');
    expect(brightLuma, greaterThan(normalLuma + 8),
        reason: 'bright=$brightLuma normal=$normalLuma');
    // 밝게 한 구간 밖(0.5초)은 그대로여야 한다.
    final outsideLuma = await _meanLuma(r.out, 0.5);
    final outsidePlain = await _meanLuma(plain.out, 0.5);
    expect((outsideLuma - outsidePlain).abs(), lessThan(6),
        reason: 'outside=$outsideLuma plain=$outsidePlain');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('부드럽게 넘기기를 켜도 길이는 그대로(페이드는 길이를 줄이지 않는다)', () async {
    final spec = await Prober(_tools).probe(p.join(_root, 'testdata', 'same_a.mp4'));
    final clip = ClipItem(
      id: 'a',
      spec: spec,
      edit: ClipEdit(
        brightnessAt: [_sp(1, 2, BrightnessLevel.brightest)],
        speedAt: [_sp(2, 3, 4.0)],
        volumeAt: [_sp(3, 4, VolumeLevel.mute)],
      ),
    );
    final expected = spec.durationSec - 0.75;
    final r = await render([clip, ClipItem(id: 'a2', spec: spec, edit: clip.edit)],
        'rangefx_smooth', smooth: true);
    // ignore: avoid_print
    print('rangefx smooth: dur=${r.dur} expected=${expected * 2} v=${r.vd} a=${r.ad}');
    expect(r.dur, closeTo(expected * 2, 0.25));
    expect((r.vd - r.ad).abs(), lessThan(0.15));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('일부 구간만 90도 돌려도 결과물 크기는 요청한 가로x세로 그대로', () async {
    final spec = await Prober(_tools).probe(p.join(_root, 'testdata', 'same_a.mp4'));
    final clip = ClipItem(
      id: 'a',
      spec: spec,
      edit: ClipEdit(rotationAt: [_sp(1, 2.5, 90)]),
    );
    final r = await render([clip], 'rangefx_rot', width: 640, height: 360);
    // ignore: avoid_print
    print('rangefx rot: ${r.w}x${r.h} dur=${r.dur} (expected ${spec.durationSec})');
    expect(r.w, 640);
    expect(r.h, 360);
    expect(r.dur, closeTo(spec.durationSec, 0.25));
    expect((r.vd - r.ad).abs(), lessThan(0.15));
    // 돌린 구간은 레터박스(검은 띠)가 생겨 돌리지 않은 구간보다 어둡다.
    final rotated = await _meanLuma(r.out, 1.8);
    final normal = await _meanLuma(r.out, 0.5);
    // ignore: avoid_print
    print('rangefx rot luma: rotated=$rotated normal=$normal');
    expect(normal, greaterThan(10));
    expect(rotated, lessThan(normal), reason: 'rotated=$rotated normal=$normal');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('영상 전체 0.5배 느리게: 길이가 두 배', () async {
    final spec = await Prober(_tools).probe(p.join(_root, 'testdata', 'same_a.mp4'));
    final clip = ClipItem(id: 'a', spec: spec, edit: const ClipEdit(speed: 0.5));
    final expected = spec.durationSec * 2;
    expect(clip.effectiveDuration, closeTo(expected, 1e-6));
    final r = await render([clip], 'slow_half');
    // ignore: avoid_print
    print('slow: dur=${r.dur} expected=$expected v=${r.vd} a=${r.ad}');
    expect(r.dur, closeTo(expected, 0.3));
    expect((r.vd - r.ad).abs(), lessThan(0.15));
    // 느려져도 소리는 나야 한다.
    final vol = await _meanVolume(r.out, 1.0, 2.0);
    expect(vol, greaterThan(-50), reason: 'vol=$vol');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
