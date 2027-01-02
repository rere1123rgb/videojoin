// 캠코더 형식(.mts·.mpg)은 키프레임 위치가 없어 중간부터 읽으면 그림이 늦게
// 시작한다. 자른 결과·전환·미리보기가 모두 정확한 시각에서 시작하는지 잰다.
//
//   flutter test test/seek_ts_e2e_test.dart

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/encoder_support.dart';
import 'package:videojoin/engine/executor.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/frame_grabber.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/job_log.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/prober.dart';
import 'package:videojoin/engine/rational.dart';
import 'package:videojoin/engine/transition_style.dart';
import 'package:videojoin/player/frame_pump.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

/// 화면 밝기가 시각을 나타내는 영상: 1초에 10씩 밝아진다(색 잡음으로 파일을 키운다).
Future<VideoSpec> _make(String path, List<String> codec) async {
  final r = await Process.run(_tools.ffmpegPath, [
    '-v', 'error', '-y',
    '-f', 'lavfi', '-i',
    "color=black:s=640x360:r=25:d=20,geq=lum='16+10*N/25':cb=128:cr=128,"
        'noise=c1s=100:c1f=t:c2s=100:c2f=t',
    '-f', 'lavfi', '-i', 'sine=f=440:r=48000:d=20',
    // 색 규칙을 적어 둔다. 없으면 만들 때 색을 바꾸는데, 이 잡음은 화면에 담을 수
    // 없는 색이라 밝기까지 달라진다.
    '-vf', 'setparams=colorspace=bt709',
    '-pix_fmt', 'yuv420p', ...codec, path,
  ]);
  expect(File(path).existsSync(), isTrue, reason: '${r.stderr}');
  return Prober(_tools).probe(path);
}

/// [args] 로 만든 첫 장면의 평균 밝기(0~255, 16~235 범위 그대로).
Future<double> _luma(List<String> args) async {
  final r = await Process.run(_tools.ffmpegPath, [
    '-v', 'error', ...args,
    '-frames:v', '1', '-vf', 'scale=16:16:flags=area,format=yuv420p',
    '-f', 'rawvideo', '-',
  ], stdoutEncoding: null);
  final b = Uint8List.fromList(r.stdout as List<int>);
  return b.take(256).reduce((a, c) => a + c) / 256;
}

double _sec(double luma) => (luma - 16) / 10;

void main() {
  late Directory work;
  late List<VideoSpec> specs;
  setUpAll(() async {
    work = Directory.systemTemp.createTempSync('vj_seek_');
    specs = [
      await _make(p.join(work.path, 'a.mts'), [
        '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '20', '-g', '25',
        '-bf', '2', '-c:a', 'ac3',
      ]),
      await _make(p.join(work.path, 'b.mpg'), [
        '-c:v', 'mpeg2video', '-q:v', '2', '-g', '12', '-c:a', 'mp2',
      ]),
      await _make(p.join(work.path, 'c.mp4'), [
        '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '20', '-g', '25',
        '-c:a', 'aac',
      ]),
    ];
    expect(specs.every((s) => s.ok), isTrue);
  });
  tearDownAll(() => forceDeleteDir(work));

  OutputSettings settings(String name, {bool smooth = false}) => OutputSettings(
        lossless: false,
        width: 640,
        height: 360,
        frameRate: Rational(25, 1),
        videoBitrate: 20000000,
        codec: CodecChoice.h264,
        fitMode: FitMode.pad,
        useGpu: false,
        outputDir: work.path,
        outputName: name,
        smoothTransitions: smooth,
        transitionStyle: TransitionStyle.wipe,
      );

  /// 두 구간을 잘라 이은 결과에서 0.25초마다 어느 시각의 장면인지.
  Future<List<double>> scenes(VideoSpec spec, {required bool smooth}) async {
    final clips = [
      ClipItem(
        id: 'x',
        spec: spec,
        edit: const ClipEdit(keep: [TimeRange(3.3, 5.3), TimeRange(16.44, 18.44)]),
      ),
    ];
    final name = '${p.extension(spec.path).substring(1)}_$smooth';
    final last = await Executor(
      tools: _tools,
      encoders: const EncoderSupport(),
      log: JobLog.create(),
    ).run(clips, settings(name, smooth: smooth)).last;
    expect(last.stage, JobStage.done, reason: last.message);
    return [
      for (var t = 0.08; t < (smooth ? 2.6 : 3.8); t += 0.25)
        _sec(await _luma(['-ss', t.toStringAsFixed(3), '-i', last.outputPath!])),
    ];
  }

  for (final smooth in [false, true]) {
    test('자른 결과가 mp4 와 같다 (${smooth ? '겹치기 전환' : '그냥 잇기'})', () async {
      final want = await scenes(specs.last, smooth: smooth);
      expect(want.first, closeTo(3.38, 0.25));
      // ignore: avoid_print
      print('mp4 ${want.map((v) => v.toStringAsFixed(1)).join(' ')}');
      for (final s in specs.take(2)) {
        final got = await scenes(s, smooth: smooth);
        // ignore: avoid_print
        print('${p.extension(s.path)} ${got.map((v) => v.toStringAsFixed(1)).join(' ')}');
        for (var i = 0; i < got.length; i++) {
          expect(got[i], closeTo(want[i], 0.25), reason: '${s.path} $i 번째');
        }
      }
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  test('미리보기 장면·재생도 그 시각이다', () async {
    for (final s in specs) {
      for (final t in [3.3, 11.9, 16.44]) {
        final jpg = await FrameGrabber(_tools).frameAt(s, t);
        // jpg 는 밝기를 0~255 로 펴서 담는다.
        final full = await _luma(['-i', jpg!]);
        expect(_sec(full * 219 / 255 + 16), closeTo(t, 0.25),
            reason: '${s.path} $t 장면');
        File(jpg).deleteSync();

        final g = PlayGeometry(320, 180, Rational(25, 1));
        final r = await Process.run(
          _tools.ffmpegPath,
          framePumpArgs(s, g, fromSec: t, untilSec: t + 1),
          stdoutEncoding: null,
        );
        final b = Uint8List.fromList(r.stdout as List<int>);
        const frame = 320 * 180 * 4;
        expect(b.length / frame, closeTo(25, 1), reason: '${s.path} $t 장수');
        // 초록은 밝기와 거의 같다. 전체 범위(0~255)로 펴져 나온다.
        var sum = 0;
        for (var i = 1; i < frame; i += 4) {
          sum += b[i];
        }
        final y = sum / (frame / 4) * 219 / 255 + 16;
        expect(_sec(y), closeTo(t, 0.4), reason: '${s.path} $t 재생 첫 장면');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
