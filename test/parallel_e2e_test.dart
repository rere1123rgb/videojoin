// 조각을 둘씩 함께 만들 때(엔비디아) 순서·싱크·일시정지·중지·이어하기·실패를
// 진짜 ffmpeg 으로 확인한다. 그래픽카드가 없으면 건너뛴다.
//
//   flutter test test/parallel_e2e_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/drive_info.dart';
import 'package:videojoin/engine/encoder_support.dart';
import 'package:videojoin/engine/executor.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/job_log.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/prober.dart';
import 'package:videojoin/engine/rational.dart';
import 'package:videojoin/engine/suspend.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

Future<String> _ff(List<String> args) async {
  final r = await Process.run(_tools.ffmpegPath, [
    '-hide_banner', '-nostdin', '-y', ...args,
  ], stderrEncoding: utf8, stdoutEncoding: utf8);
  expect(r.exitCode, 0, reason: 'ffmpeg ${args.join(' ')}\n${r.stderr}');
  return r.stderr as String;
}

/// (프레임 수, 화면 길이, 소리 길이)
Future<(int, double, double)> _measure(String path) async {
  final r = await Process.run(_tools.ffprobePath, [
    '-v', 'error', '-count_packets', '-show_entries',
    'stream=codec_type,nb_read_packets,duration', '-of', 'json', path,
  ], stdoutEncoding: utf8);
  final l = (jsonDecode(r.stdout as String)['streams'] as List).cast<Map>();
  final v = l.firstWhere((s) => s['codec_type'] == 'video');
  final a = l.firstWhere((s) => s['codec_type'] == 'audio');
  return (
    int.parse(v['nb_read_packets'] as String),
    double.parse(v['duration'] as String),
    double.parse(a['duration'] as String),
  );
}

void main() {
  late Directory work;
  late EncoderSupport enc;
  const lens = [7.0, 1.2, 3.0, 1.0, 5.0, 2.0];

  setUpAll(() async {
    work = Directory.systemTemp.createTempSync('vj_둘씩_');
    enc = await EncoderSupport.detect(_tools);
    // 영상마다 밝기와 소리 높이가 다르다. 둘째가 첫째보다 먼저 끝난다.
    for (var i = 0; i < lens.length; i++) {
      final y = 40 + i * 32;
      await _ff([
        '-f', 'lavfi', '-i',
        'color=c=0x${y.toRadixString(16) * 3}:s=1280x720:r=30:d=${lens[i]}',
        '-f', 'lavfi', '-i',
        'sine=f=${300 + i * 200}:r=48000:d=${lens[i]},aformat=channel_layouts=stereo',
        '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', '-t', '${lens[i]}', p.join(work.path, '영상 $i.mp4'),
      ]);
    }
    // 만드는 데 몇 초 걸리는 것. 멈추고 중지해 볼 틈이 있어야 한다.
    for (var i = 0; i < 4; i++) {
      await _ff([
        '-f', 'lavfi', '-i', 'testsrc2=s=2560x1440:r=60:d=12',
        '-f', 'lavfi', '-i', 'sine=f=440:r=48000:d=12',
        '-c:v', 'h264_nvenc', '-b:v', '30M', '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', p.join(work.path, '긴 영상 $i.mp4'),
      ]);
    }
  });
  tearDownAll(() => forceDeleteDir(work));

  Future<List<ClipItem>> clips(List<String> names) async {
    final specs = await Prober(
      _tools,
    ).probeAll([for (final n in names) p.join(work.path, n)]);
    expect(specs.every((s) => s.ok), isTrue);
    return [
      for (var i = 0; i < specs.length; i++) ClipItem(id: '$i', spec: specs[i]),
    ];
  }

  OutputSettings settings(String name, {int w = 1280, int h = 720}) =>
      OutputSettings(
        lossless: false,
        width: w,
        height: h,
        frameRate: const Rational(30, 1),
        videoBitrate: 8000000,
        outputDir: p.join(work.path, 'out'),
        outputName: name,
      );

  final longs = [for (var i = 0; i < 4; i++) '긴 영상 $i.mp4'];

  Executor executor({int? parallel}) => Executor(
    tools: _tools,
    encoders: enc,
    log: JobLog.create(),
    parallel: parallel,
  );

  /// 같은 초에 시작한 작업끼리는 기록 파일을 같이 쓰므로 마지막 것만 본다.
  String logOf(Executor e) =>
      e.log.file.readAsStringSync().split('=== 작업 시작 ===').last;

  /// 진행률이 뒤로 가거나 1 을 넘지 않는지 보면서 끝까지 만든다.
  Future<JobProgress> finish(
    Executor e,
    List<ClipItem> c,
    OutputSettings s, {
    bool steady = true,
  }) async {
    var last = 0.0;
    late JobProgress end;
    await for (final g in e.run(c, s)) {
      end = g;
      if (g.stage == JobStage.failed || g.stage == JobStage.cancelled) break;
      if (steady) expect(g.progress, greaterThanOrEqualTo(last - 1e-9));
      expect(g.progress, lessThanOrEqualTo(1));
      expect(g.fileIndex, lessThanOrEqualTo(c.length));
      last = g.progress;
    }
    expect(e.processIds.length, 0);
    return end;
  }

  Future<void> waitFor(bool Function() ok) async {
    for (var i = 0; i < 200 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(ok(), isTrue);
  }

  bool nvenc() {
    if (enc.h264Nvenc) return true;
    markTestSkipped('엔비디아 그래픽카드가 없다');
    return false;
  }

  test('몇 개씩 만들지: 엔비디아로 다시 만들고 메모리가 넉넉할 때만 둘', () {
    const nv = EncoderSupport(h264Nvenc: true);
    ClipItem clip(int w, int h, {String path = 'C:\\x', int mbps = 20}) => ClipItem(
      id: 'x',
      spec: VideoSpec(
        path: path,
        durationSec: 10,
        fileSize: mbps * 1000000 * 10 ~/ 8,
        fileModified: DateTime(2027),
        fileCreated: DateTime(2027),
        rawWidth: w,
        rawHeight: h,
      ),
    );
    final fhd = [clip(1920, 1080)], uhd = [clip(1920, 1080), clip(3840, 2160)];
    final s = settings('x');
    int n(OutputSettings s, EncoderSupport e, [List<ClipItem>? c, int? gb]) =>
        Executor.parallelFor(
          s,
          e,
          c ?? fhd,
          freeMemory: gb == null ? null : gb * 1024 * 1024 * 1024,
          slowDrive: (p) => p.startsWith('H'),
        );
    expect(n(s, nv), 2);
    expect(n(s, const EncoderSupport(h264Qsv: true)), 1);
    expect(n(s, const EncoderSupport(h264Amf: true)), 1);
    expect(n(s, const EncoderSupport()), 1);
    expect(n(s.clone()..useGpu = false, nv), 1);
    expect(n(s.clone()..lossless = true, nv), 1);
    // H.264 만 되는 옛 그래픽카드로 H.265 를 만들면 CPU 로 압축한다.
    expect(n(s.clone()..codec = CodecChoice.hevc, nv), 1);
    // 메모리: 4K 는 하나에 2GB 남짓 쓴다.
    expect(n(s, nv, fhd, 2), 2);
    expect(n(s, nv, fhd, 1), 1);
    expect(n(s, nv, uhd, 3), 1);
    expect(n(s, nv, uhd, 6), 2);
    final big = settings('x', w: 3840, h: 2160);
    expect(n(big, nv, fhd, 3), 1);
    expect(availableMemory(), greaterThan(100 * 1024 * 1024));
    // 하드디스크(H:)에 있는 큰 영상만 하나씩.
    expect(n(s, nv, [clip(3840, 2160, path: 'C:\\a', mbps: 100)]), 2);
    expect(n(s, nv, [clip(3840, 2160, path: 'H:\\a', mbps: 100)]), 1);
    expect(n(s, nv, [clip(1920, 1080, path: 'H:\\a', mbps: 20)]), 2);
    expect(slowToSeek(r'\\nas\영상\a.mp4'), isTrue);
  });

  test('길이가 제각각이어도 순서·길이·싱크가 하나씩 만든 것과 같다', () async {
    if (!nvenc()) return;
    final c = await clips([for (var i = 0; i < lens.length; i++) '영상 $i.mp4']);
    final results = <int, (int, double, double)>{};
    for (final n in [1, 2]) {
      final e = executor(parallel: n == 2 ? null : 1);
      final s = settings('순서 $n');
      final end = await finish(e, c, s);
      expect(end.stage, JobStage.done, reason: end.message);
      expect(logOf(e), contains('조각을 $n개씩'));
      results[n] = await _measure(s.outputPath);

      var at = 0.0;
      for (var i = 0; i < lens.length; i++) {
        final mid = at + lens[i] / 2;
        at += lens[i];
        final v = await _ff([
          '-ss', '$mid', '-i', s.outputPath, '-frames:v', '1', '-vf',
          'signalstats,metadata=print:key=lavfi.signalstats.YAVG',
          '-f', 'null', '-',
        ]);
        final y = double.parse(RegExp(r'YAVG=([\d.]+)').firstMatch(v)!.group(1)!);
        expect(y, closeTo(16 + (40 + i * 32) * 219 / 255, 4), reason: '$n/$i');
        // 그 영상의 소리 높이만 통과시키면 그대로 크다.
        final a = await _ff([
          '-ss', '${mid - .2}', '-t', '0.4', '-i', s.outputPath, '-af',
          'bandpass=f=${300 + i * 200}:width_type=h:w=40,volumedetect',
          '-f', 'null', '-',
        ]);
        final db = double.parse(
          RegExp(r'mean_volume: (-?[\d.]+) dB').firstMatch(a)!.group(1)!,
        );
        expect(db, greaterThan(-28), reason: '$n/$i 소리 높이');
      }
    }
    expect(results[2], results[1]);
    final total = lens.fold(0.0, (a, b) => a + b);
    expect(results[2]!.$1, (total * 30).round());
    // 소리는 1024 표본 단위라 이음매마다 0.021~0.043초 늘어난다. 화면도 같이 간다.
    expect(results[2]!.$2, closeTo(total, 0.043 * lens.length));
    expect(results[2]!.$3, closeTo(results[2]!.$2, 0.05));
    // 화면도 하나하나 같다.
    final d = await _ff([
      '-i', settings('순서 1').outputPath, '-i', settings('순서 2').outputPath,
      '-lavfi', '[0:v][1:v]psnr', '-f', 'null', '-',
    ]);
    expect(d, contains('average:inf'));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('일시정지하면 둘 다 멈추고, 계속하면 끝까지 만든다', () async {
    if (!nvenc()) return;
    final c = await clips(longs);
    final s = settings('멈춤', w: 2560, h: 1440);
    final e = executor();
    var events = 0;
    var last = 0.0;
    final done = Completer<JobProgress>();
    e.run(c, s).listen((g) {
      events++;
      expect(g.progress, greaterThanOrEqualTo(last - 1e-9));
      last = g.progress;
      if (g.isTerminal) done.complete(g);
    });
    await waitFor(() => e.processIds.length == 2 && last > 0.02);
    e.pause();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final at = events;
    int bytes() => work
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.ts'))
        .fold(0, (a, f) => a + f.lengthSync());
    final size = bytes();
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(e.processIds.length, 2);
    expect(events, at, reason: '멈춘 동안 진행 소식이 없어야 한다');
    expect(bytes(), size, reason: '멈춘 동안 파일이 늘지 않아야 한다');
    e.resume();
    final end = await done.future;
    expect(end.stage, JobStage.done, reason: end.message);
    expect((await _measure(s.outputPath)).$1, 4 * 12 * 30);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('중지하면 둘 다 바로 꺼지고, 다시 하면 만들어 둔 조각부터 잇는다', () async {
    if (!nvenc()) return;
    final c = await clips(longs);
    final s = settings('이어하기', w: 2560, h: 1440);
    final e = executor();
    JobProgress? end;
    var last = 0.0;
    final closed = Completer<void>();
    e.run(c, s).listen((g) {
      last = math.max(last, g.progress);
      end = g;
    }, onDone: closed.complete);
    // 앞의 둘이 끝나고 다음 둘을 만드는 중에 멈춘 채로 중지한다.
    await waitFor(() => last > 0.5 && e.processIds.length == 2);
    e.pause();
    final t = Stopwatch()..start();
    await e.cancel();
    await closed.future;
    expect(t.elapsedMilliseconds, lessThan(3000));
    expect(end!.stage, JobStage.cancelled);
    expect(e.processIds.length, 0);
    expect(File(s.outputPath).existsSync(), isFalse);

    final again = executor();
    final first = Completer<JobProgress>();
    final fin = Completer<JobProgress>();
    again.run(c, s).listen((g) {
      if (g.stage == JobStage.normalizing && !first.isCompleted) {
        first.complete(g);
      }
      if (g.isTerminal) end = g;
    }, onDone: () => fin.complete(end));
    expect((await first.future).progress, greaterThan(0.4));
    final g = await fin.future;
    expect(g.stage, JobStage.done, reason: g.message);
    expect('이미 완료됨'.allMatches(logOf(again)).length, 2);
    expect((await _measure(s.outputPath)).$1, 4 * 12 * 30);
    expect(
      Directory(p.join(work.path, 'out', '.videojoin_temp')).existsSync(),
      isFalse,
      reason: '다 만들면 작업 폴더가 남지 않는다',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('하나가 실패하면 함께 만들던 것도 멈추고, 실패한 영상을 알려 준다', () async {
    if (!nvenc()) return;
    File(
      p.join(work.path, longs[1]),
    ).copySync(p.join(work.path, '사라질 영상.mp4'));
    final c = await clips([longs[0], '사라질 영상.mp4', longs[2]]);
    File(p.join(work.path, '사라질 영상.mp4')).deleteSync();
    final t = Stopwatch()..start();
    final e = executor();
    final end = await finish(e, c, settings('실패', w: 2560, h: 1440));
    expect(end.stage, JobStage.failed);
    expect(end.message, contains('찾을 수 없습니다'));
    expect(end.errorMessage, '사라질 영상.mp4');
    expect(end.reportable, isFalse);
    expect(e.processIds.length, 0);
    expect(t.elapsedMilliseconds, lessThan(4000), reason: '남은 것을 기다리지 않는다');
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('그래픽카드가 거절하면 하나씩, 그래도 안 되면 CPU 로 만든다', () async {
    if (!nvenc()) return;
    // 엔비디아는 이렇게 작은 화면을 만들지 못한다.
    final c = await clips([for (var i = 0; i < lens.length; i++) '영상 $i.mp4']);
    final e = executor();
    final s = settings('거절', w: 128, h: 72);
    // 다시 만드는 조각만큼은 진행률이 잠깐 뒤로 간다.
    final end = await finish(e, c, s, steady: false);
    expect(end.stage, JobStage.done, reason: end.message);
    expect(logOf(e), contains('하나씩 다시'));
    expect(logOf(e), contains('CPU 로 전환'));
    expect('CPU 로 전환'.allMatches(logOf(e)).length, 1);
    expect(
      (await _measure(s.outputPath)).$1,
      (lens.fold(0.0, (a, b) => a + b) * 30).round(),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('진행이 멎은 것은 끄고 혼자서 다시 만든다', () async {
    if (!nvenc()) return;
    final was = Executor.gpuStallAfter;
    Executor.gpuStallAfter = const Duration(seconds: 10);
    addTearDown(() => Executor.gpuStallAfter = was);
    final c = await clips(longs);
    final s = settings('멎음', w: 2560, h: 1440);
    final e = executor();
    var frozen = 0;
    late JobProgress end;
    await for (final g in e.run(c, s)) {
      end = g;
      if (frozen == 0 && g.progress > 0.02 && e.processIds.length == 2) {
        // 실행기 모르게 얼려서 그래픽카드가 대답하지 않는 것처럼 만든다.
        frozen = e.processIds.last;
        expect(ProcessFreezer.freeze(frozen), isTrue);
      }
    }
    expect(end.stage, JobStage.done, reason: end.message);
    expect(logOf(e), contains('초 동안 없어 끕니다 (pid $frozen)'));
    expect(logOf(e), contains('하나씩 다시'));
    expect(logOf(e), isNot(contains('CPU 로 전환')));
    expect((await _measure(s.outputPath)).$1, 4 * 12 * 30);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('편집하는 동안만 만드는 쪽 우선순위를 낮춘다', () async {
    if (!nvenc()) return;
    const normal = 0x20, below = 0x4000;
    final c = await clips(longs);
    final e = executor();
    final closed = Completer<void>();
    e.run(c, settings('우선순위', w: 2560, h: 1440)).listen(
      (_) {},
      onDone: closed.complete,
    );
    await waitFor(() => e.processIds.length == 2);
    List<int> now() => [for (final p in e.processIds) EncodePriority.classOf(p)];
    expect(now(), [normal, normal]);
    await EncodePriority.whileBusy(() async {
      expect(now(), [below, below]);
      // 겹쳐 불러도 마지막 것이 끝나야 돌아온다.
      await EncodePriority.whileBusy(() async {});
      expect(now(), [below, below]);
      // 그동안 새로 시작한 것도 낮다.
      final first = e.processIds.toSet();
      await waitFor(
        () => e.processIds.length == 2 && !first.containsAll(e.processIds),
      );
      expect(now(), everyElement(below));
    });
    expect(now(), everyElement(normal));
    await e.cancel();
    await closed.future;
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('H.265 는 압축기나 설정이 다른 조각과 붙이지 않는다', () {
    OutputSettings hevc(String name, {int w = 1280, int h = 720}) =>
        settings(name, w: w, h: h)..codec = CodecChoice.hevc;
    final names = [for (var i = 0; i < lens.length; i++) '영상 $i.mp4'];

    /// 원본을 이어 놓은 것과 화면이 비슷한가(섞이면 깨져 크게 달라진다).
    Future<void> intact(String out, List<ClipItem> c, int w, int h) async {
      final err = await _ff([
        '-i', out,
        for (final x in c) ...['-i', x.spec.path],
        '-filter_complex',
        '${[for (var i = 1; i <= c.length; i++) '[$i:v]scale=$w:$h,setsar=1,format=yuv420p[v$i]'].join(';')};'
            '${[for (var i = 1; i <= c.length; i++) '[v$i]'].join()}'
            'concat=n=${c.length}:v=1[s];[s]settb=1/30,setpts=N[a];'
            '[0:v]settb=1/30,setpts=N[b];[b][a]psnr',
        '-f', 'null', '-',
      ]);
      final m = RegExp(r'PSNR.* min:(\S+)').firstMatch(err)!.group(1)!;
      expect(m == 'inf' ? 99 : double.parse(m), greaterThan(30));
      expect(
        (await _measure(out)).$1,
        (lens.fold(0.0, (a, b) => a + b) * 30).round(),
      );
    }

    Directory jobDir(List<ClipItem> c, OutputSettings s) => Directory(
      p.join(s.outputDir, '.videojoin_temp', Executor.jobIdFor(c, s)),
    )..createSync(recursive: true);

    test('만들다 만 작업을 다른 압축기로 이어하면 처음부터 만든다', () async {
      if (!nvenc() || !enc.hevcNvenc) return;
      final c = await clips(names);
      final s = hevc('265 이어하기');
      final e = executor();
      var cancelled = false;
      await for (final g in e.run(c, s)) {
        if (g.progress > 0.45 && !cancelled) {
          cancelled = true;
          await e.cancel();
        }
      }
      final made = jobDir(c, s)
          .listSync()
          .map((f) => p.basename(f.path))
          .where((n) => n.endsWith('.done'))
          .toList();
      expect(made, isNotEmpty);
      expect(made, everyElement(contains('_hevc_nvenc_p4')));

      // 같은 방식이면 잇고
      final same = executor();
      var stop = false;
      await for (final g in same.run(c, s)) {
        if (g.progress > 0 && !stop) {
          stop = true;
          await same.cancel();
        }
      }
      expect(logOf(same), contains('이미 완료됨'));

      // 다른 방식(그래픽카드를 끔)이면 잇지 않는다.
      final cpu = executor();
      final end = await finish(cpu, c, s..useGpu = false);
      expect(end.stage, JobStage.done, reason: end.message);
      expect(logOf(cpu), isNot(contains('이미 완료됨')));
      await intact(s.outputPath, c, 1280, 720);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('옛 버전이 만들다 만 조각은 쓰지 않는다', () async {
      if (!nvenc() || !enc.hevcNvenc) return;
      final c = await clips(names);
      final s = hevc('265 옛것');
      final dir = jobDir(c, s);
      for (final n in ['000', '002']) {
        File(p.join(dir.path, '$n.ts')).writeAsStringSync('옛 조각');
        File(p.join(dir.path, '$n.ts.done')).writeAsStringSync('ok');
      }
      final e = executor();
      final end = await finish(e, c, s);
      expect(end.stage, JobStage.done, reason: end.message);
      expect(logOf(e), isNot(contains('이미 완료됨')));
      await intact(s.outputPath, c, 1280, 720);
      expect(dir.existsSync(), isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('도중에 CPU 로 넘어가면 그래픽카드로 만든 조각을 버린다', () async {
      if (!nvenc() || !enc.hevcNvenc) return;
      final c = await clips(names);
      // 이 크기는 그래픽카드가 거절한다.
      final s = hevc('265 거절', w: 128, h: 72);
      final dir = jobDir(c, s);
      // 그래픽카드로 만들어 둔 것이 있던 셈. 섞이면 이어붙이기가 깨진다.
      File(
        p.join(dir.path, '004_r2_hevc_nvenc_p4.ts'),
      ).writeAsStringSync('그래픽카드 조각');
      File(
        p.join(dir.path, '004_r2_hevc_nvenc_p4.ts.done'),
      ).writeAsStringSync('ok');
      final e = executor();
      final end = await finish(e, c, s, steady: false);
      expect(end.stage, JobStage.done, reason: end.message);
      expect(logOf(e), contains('그래픽카드로 만든 조각은 쓰지 않습니다'));
      await intact(s.outputPath, c, 128, 72);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
