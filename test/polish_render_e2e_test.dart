// 더 다듬기(소리 크기 맞추기·바람 소리 줄이기·흔들림 줄이기)를 실제 ffmpeg 으로
// 만들어 재 본다. 합성 영상·소리는 시스템 임시 폴더에 만든다.
//
//   flutter test test/polish_render_e2e_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:videojoin/engine/transition_style.dart';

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

/// ffmpeg 을 돌리고 stderr 를 돌려준다. 실패하면 테스트를 실패시킨다.
Future<String> _ff(List<String> args) async {
  final r = await Process.run(_tools.ffmpegPath, [
    '-hide_banner', '-nostdin', '-y', ...args,
  ], stderrEncoding: utf8, stdoutEncoding: utf8);
  expect(r.exitCode, 0, reason: 'ffmpeg ${args.join(' ')}\n${r.stderr}');
  return r.stderr as String;
}

/// [start, start+len) 구간의 통합 소리 크기(LUFS).
Future<double> _lufs(String path, double start, double len) async {
  final err = await _ff([
    '-ss', '$start', '-t', '$len', '-i', path,
    '-af', 'ebur128=framelog=quiet', '-f', 'null', '-',
  ]);
  final m = RegExp(r'I:\s+(-?[\d.]+) LUFS').allMatches(err).last;
  return double.parse(m.group(1)!);
}

/// [af] 를 거친 뒤의 평균 음량(dB).
Future<double> _meanVol(String path, String af) async {
  final err = await _ff([
    '-i', path, '-vn', '-af', '$af,volumedetect', '-f', 'null', '-',
  ]);
  final m = RegExp(r'mean_volume: (-?[\d.]+) dB').firstMatch(err);
  return m == null ? -999 : double.parse(m.group(1)!);
}

/// 화면 프레임 사이 변화량(YDIF) 평균. 흔들리면 커진다.
Future<double> _avgYdif(String path) async {
  final err = await _ff([
    '-i', path, '-an',
    '-vf', 'signalstats,metadata=print:key=lavfi.signalstats.YDIF',
    '-f', 'null', '-',
  ]);
  final v = RegExp(r'YDIF=([\d.]+)')
      .allMatches(err)
      .map((m) => double.parse(m.group(1)!))
      .toList();
  expect(v.length, greaterThan(20), reason: 'YDIF 측정 실패');
  return v.reduce((a, b) => a + b) / v.length;
}

Span<T> _sp<T>(double a, double b, T v) => Span(TimeRange(a, b), v);

void main() {
  late Directory work;

  setUpAll(() {
    work = Directory.systemTemp.createTempSync('vj_polish_e2e_');
  });
  tearDownAll(() => forceDeleteDir(work));

  String path(String n) => p.join(work.path, n);

  /// 사인 소리 + testsrc2 화면 영상. [volDb] 만큼 소리를 키우거나 줄인다.
  Future<String> sineClip(String name, double volDb, {double dur = 4}) async {
    final out = path(name);
    await _ff([
      '-f', 'lavfi', '-i', 'testsrc2=s=640x360:r=30:d=$dur',
      '-f', 'lavfi',
      '-i', 'sine=f=440:r=48000:d=$dur,aformat=channel_layouts=stereo,'
          'volume=${volDb}dB',
      '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '192k',
      '-shortest', out,
    ]);
    return out;
  }

  /// 흔들리는 화면(960x540 으로 오려 낸 위치를 프레임마다 흔든다) + 사인 소리.
  Future<String> shakyClip(String name, {double dur = 6}) async {
    final out = path(name);
    await _ff([
      '-f', 'lavfi', '-i', 'testsrc2=s=1280x720:r=30:d=$dur',
      '-f', 'lavfi', '-i', 'sine=f=440:r=48000:d=$dur',
      '-vf', "crop=960:540:x='80+30*sin(n*1.7)+20*sin(n*0.9)'"
          ":y='60+25*sin(n*1.3)'",
      '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '128k',
      '-shortest', out,
    ]);
    return out;
  }

  Future<ClipItem> clipOf(String id, String file, [ClipEdit? e]) async {
    final spec = await Prober(_tools).probe(file);
    expect(spec.ok, isTrue, reason: file);
    return ClipItem(id: id, spec: spec, edit: e ?? ClipEdit.none);
  }

  OutputSettings settingsOf(
    String name, {
    Polish polish = Polish.none,
    bool smooth = false,
    TransitionStyle style = TransitionStyle.dipBlack,
    int width = 640,
    int height = 360,
  }) => OutputSettings(
    lossless: false,
    width: width,
    height: height,
    frameRate: const Rational(30, 1),
    videoBitrate: 3000000,
    useGpu: false,
    smoothTransitions: smooth,
    transitionStyle: style,
    polish: polish,
    outputDir: work.path,
    outputName: name,
  );

  Executor executorFor(String logName) => Executor(
    tools: _tools,
    encoders: const EncoderSupport(),
    log: JobLog(File(path(logName))),
  );

  Future<({String out, double dur, double vd, double ad, int w, int h, String log})>
  render(List<ClipItem> clips, OutputSettings s) async {
    final logFile = path('${s.outputName}.log');
    final ex = Executor(
      tools: _tools,
      encoders: const EncoderSupport(),
      log: JobLog(File(logFile)),
    );
    final ev = await ex.run(clips, s).toList();
    final logText = File(logFile).existsSync()
        ? File(logFile).readAsStringSync()
        : '';
    expect(ev.last.stage, JobStage.done,
        reason: '${ev.last.message} ${ev.last.errorMessage ?? ''}\n$logText');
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
      log: logText,
    );
  }

  test('소리 크기 맞추기: 아주 다른 두 영상이 비슷한 크기(-16 LUFS 근처)로 나온다', () async {
    // 사인 한 줄 기본 진폭은 약 -22 LUFS. 보정 한계(±12 dB) 안에 들도록 -5 / +12 dB.
    final quiet = await sineClip('quiet.mp4', -5);
    final loud = await sineClip('loud.mp4', 12);
    final qSrc = await _lufs(quiet, 0, 4);
    final lSrc = await _lufs(loud, 0, 4);
    // ignore: avoid_print
    print('loudness source: quiet=$qSrc loud=$lSrc');
    expect(lSrc - qSrc, greaterThan(12), reason: '원본 차이가 충분히 커야 시험이 된다');

    final clips = [await clipOf('q', quiet), await clipOf('l', loud)];
    final sw = Stopwatch()..start();
    final r = await render(clips, settingsOf('loud_on',
        polish: const Polish(loudness: true)));
    final plain = await render(clips, settingsOf('loud_off'));
    // ignore: avoid_print
    print('loudness render+plain: ${sw.elapsed}');

    final a1 = await _lufs(r.out, 0.3, 3.4);
    final a2 = await _lufs(r.out, 4.3, 3.4);
    final p1 = await _lufs(plain.out, 0.3, 3.4);
    final p2 = await _lufs(plain.out, 4.3, 3.4);
    // ignore: avoid_print
    print('loudness polished: first=$a1 second=$a2 (diff ${(a1 - a2).abs()}) | '
        'plain: first=$p1 second=$p2 (diff ${(p1 - p2).abs()})');
    expect((a1 - a2).abs(), lessThan(3), reason: 'a1=$a1 a2=$a2');
    expect(a1, closeTo(-16, 3));
    expect(a2, closeTo(-16, 3));
    expect((p1 - p2).abs(), greaterThan(12), reason: 'plain p1=$p1 p2=$p2');

    expect(r.log, contains('소리 크기:'));
    expect(RegExp('소리 크기:').allMatches(r.log).length, 2);
    expect(plain.log, isNot(contains('소리 크기:')));
    // 길이는 그대로
    for (final x in [r, plain]) {
      expect((x.vd - x.ad).abs(), lessThan(0.15));
      expect(x.dur, closeTo(8.0, 0.25));
    }
    expect((r.dur - plain.dur).abs(), lessThan(0.15));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('소리 크기 맞추기: 잰 값이 작업 폴더 loudness.json 에 남는다(취소해 작업 폴더를 남겨 확인)',
      () async {
    final c1 = await clipOf('q', await sineClip('q2.mp4', -5, dur: 3));
    final c2 = await clipOf('l', await sineClip('l2.mp4', 12, dur: 3));
    final clips = [c1, c2];
    final s = settingsOf('loud_json', polish: const Polish(loudness: true));
    final jobDir = Directory(
        p.join(work.path, '.videojoin_temp', Executor.jobIdFor(clips, s)));
    final ex = executorFor('loud_json.log');
    final f = File(p.join(jobDir.path, 'loudness.json'));
    var cancelled = false;
    final timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      try {
        if (f.existsSync() &&
            (jsonDecode(f.readAsStringSync()) as Map).length >= 2 &&
            !cancelled) {
          cancelled = true;
          ex.cancel();
        }
      } on Object {
        // 쓰는 중이면 다음 틱에
      }
    });
    final ev = await ex.run(clips, s).toList();
    timer.cancel();
    // 취소가 늦어 이미 끝났다면 작업 폴더가 지워졌을 수 있다 — 그땐 확인 불가.
    if (ev.last.stage == JobStage.done) {
      // ignore: avoid_print
      print('loudness.json: 취소 전에 작업이 끝나 확인 못 함');
      return;
    }
    expect(f.existsSync(), isTrue);
    final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    // ignore: avoid_print
    print('loudness.json: $m');
    expect(m.length, 2);
    expect(m.values.every((v) => v is num && v < 0), isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('바람 소리 줄이기: 낮은 웅웅거림은 크게 줄고 1 kHz 소리는 그대로', () async {
    final src = path('rumble.mp4');
    await _ff([
      '-f', 'lavfi', '-i', 'testsrc2=s=640x360:r=30:d=4',
      '-f', 'lavfi', '-i', 'anoisesrc=d=4:c=pink:a=0.5:r=48000:seed=7,'
          'lowpass=f=200:poles=2[n];sine=f=1000:r=48000:d=4[s];'
          '[n][s]amix=inputs=2:normalize=0,aformat=channel_layouts=stereo',
      '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '192k',
      '-shortest', src,
    ]);
    final clip = await clipOf('w', src);
    final r = await render([clip], settingsOf('wind_on',
        polish: const Polish(wind: true)));

    const low = 'lowpass=f=90';
    const mid = 'bandpass=f=1000:width_type=q:w=5';
    final lowBefore = await _meanVol(src, low);
    final lowAfter = await _meanVol(r.out, low);
    final midBefore = await _meanVol(src, mid);
    final midAfter = await _meanVol(r.out, mid);
    // ignore: avoid_print
    print('wind: <90Hz ${lowBefore.toStringAsFixed(1)} -> '
        '${lowAfter.toStringAsFixed(1)} dB (drop ${(lowBefore - lowAfter).toStringAsFixed(1)}) | '
        '1kHz ${midBefore.toStringAsFixed(1)} -> ${midAfter.toStringAsFixed(1)} dB');
    expect(lowBefore - lowAfter, greaterThanOrEqualTo(10),
        reason: 'low $lowBefore -> $lowAfter');
    expect((midAfter - midBefore).abs(), lessThan(3),
        reason: 'mid $midBefore -> $midAfter');
    expect((r.vd - r.ad).abs(), lessThan(0.15));
    expect(r.dur, closeTo(4.0, 0.2));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('바람 소리 줄이기: 소리가 늦어지거나 길이가 바뀌지 않는다', () async {
    for (final sr in [44100, 48000]) {
      final r = await Process.run(
        _tools.ffmpegPath,
        [
          '-v', 'error', '-f', 'lavfi', '-i',
          "aevalsrc='0.5*sin(2*PI*1000*t)*gte(t,1)':s=$sr:d=2",
          '-af', Executor.kWindFilter.join(','), '-f', 's16le', '-',
        ],
        stdoutEncoding: null,
      );
      final b = ByteData.sublistView(Uint8List.fromList(r.stdout as List<int>));
      final n = b.lengthInBytes ~/ 2;
      var on = 0;
      while (on < n && b.getInt16(on * 2, Endian.little).abs() < 4000) {
        on++;
      }
      expect(n / sr, closeTo(2, 0.001));
      expect(on / sr, closeTo(1, 0.002));
    }
  });

  test('흔들림 줄이기: 크기·길이 그대로, 화면 흔들림(YDIF)이 크게 줄고 .trf 를 쓴다', () async {
    final src = await shakyClip('shaky.mp4');
    final clip = await clipOf('s', src);
    final sw = Stopwatch()..start();
    final on = await render([clip], settingsOf('stab_on',
        polish: const Polish(stabilize: true), width: 960, height: 540));
    final tOn = sw.elapsed;
    sw.reset();
    final off = await render([clip], settingsOf('stab_off',
        width: 960, height: 540));
    final tOff = sw.elapsed;

    expect(on.w, 960);
    expect(on.h, 540);
    expect(on.dur, closeTo(6.0, 0.15));
    expect((on.vd - on.ad).abs(), lessThan(0.15));
    expect(on.log, isNot(contains('흔들림 재기 실패')));

    final yOn = await _avgYdif(on.out);
    final yOff = await _avgYdif(off.out);
    final ratio = 1 - yOn / yOff;
    // ignore: avoid_print
    print('stabilize: YDIF on=$yOn off=$yOff (drop ${(ratio * 100).toStringAsFixed(1)}%) '
        'time on=$tOn off=$tOff');
    expect(ratio, greaterThanOrEqualTo(0.30),
        reason: 'on=$yOn off=$yOff');
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('흔들림 줄이기 + 겹치기 전환 + 구간 속도: 두 .trf 를 쓰는 이음 조각도 만들어진다', () async {
    final a = await clipOf('a', await shakyClip('shaky_a.mp4', dur: 5),
        ClipEdit(speedAt: [_sp(1, 3, 4.0)]));
    final b = await clipOf('b', await shakyClip('shaky_b.mp4', dur: 5));
    final s = settingsOf('stab_xfade',
        polish: const Polish(stabilize: true),
        smooth: true,
        style: TransitionStyle.dissolve,
        width: 960,
        height: 540);
    final sw = Stopwatch()..start();
    final r = await render([a, b], s);
    // ignore: avoid_print
    print('stabilize+xfade+speed: ${sw.elapsed} dur=${r.dur} '
        'v=${r.vd} a=${r.ad} (a effective=${a.effectiveDuration})');
    expect(r.w, 960);
    expect(r.h, 540);
    expect((r.vd - r.ad).abs(), lessThan(0.25));
    expect(r.dur, greaterThan(5));
    expect(r.log, isNot(contains('흔들림 재기 실패')));
    // 이음 조각(.trf 두 개)까지 실제로 다듬어졌는지: 안 켠 것보다 흔들림이 줄어야 한다.
    final off = await render([a, b], settingsOf('stab_xfade_off',
        smooth: true,
        style: TransitionStyle.dissolve,
        width: 960,
        height: 540));
    final yOn = await _avgYdif(r.out);
    final yOff = await _avgYdif(off.out);
    // ignore: avoid_print
    print('stabilize+xfade YDIF on=$yOn off=$yOff');
    expect(yOn, lessThan(yOff * 0.7), reason: 'on=$yOn off=$yOff');
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('이어하기: 작업은 성공하면 작업 폴더를 지운다 → 취소한 작업을 다시 하면 끝낸 조각을 건너뛴다', () async {
    final c1 = await clipOf('r1', await shakyClip('res1.mp4', dur: 3));
    final c2 = await clipOf('r2', await shakyClip('res2.mp4', dur: 3));
    final clips = [c1, c2];
    final s = settingsOf('resume',
        polish: const Polish(stabilize: true), width: 960, height: 540);
    final jobDir = Directory(
        p.join(work.path, '.videojoin_temp', Executor.jobIdFor(clips, s)));

    // 성공한 작업은 작업 폴더를 지운다(이 동작 자체 확인).
    final first = executorFor('resume1.log');
    final mark = File(p.join(jobDir.path, '000_r2.ts.done'));
    var cancelled = false;
    final timer = Timer.periodic(const Duration(milliseconds: 30), (_) {
      if (!cancelled && mark.existsSync()) {
        cancelled = true;
        first.cancel();
      }
    });
    final ev1 = await first.run(clips, s).toList();
    timer.cancel();
    if (ev1.last.stage == JobStage.done) {
      // ignore: avoid_print
      print('resume: 취소 전에 끝나 작업 폴더 삭제됨(성공 시 삭제 확인), 이어하기 확인 불가');
      expect(jobDir.existsSync(), isFalse);
      return;
    }
    expect(ev1.last.stage, JobStage.cancelled);
    expect(jobDir.existsSync(), isTrue, reason: '취소하면 작업 폴더를 남긴다');
    final trfs = jobDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.trf'))
        .map((f) => p.basename(f.path))
        .toList();
    // ignore: avoid_print
    print('resume: after cancel files=${jobDir.listSync().map((e) => p.basename(e.path)).toList()}');
    expect(trfs, contains('000a.trf'));

    final second = await render(clips, s);
    // ignore: avoid_print
    print('resume second run log has skip: ${second.log.contains('이미 완료됨')}');
    expect(second.log, contains('이미 완료됨'));
    expect(second.dur, closeTo(6.0, 0.25));
    expect(jobDir.existsSync(), isFalse, reason: '성공하면 작업 폴더를 지운다');
  }, timeout: const Timeout(Duration(minutes: 8)));
}
