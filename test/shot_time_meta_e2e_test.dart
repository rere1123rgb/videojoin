// 결과물에 원래 찍은 시각을 적어 둔다: 우리가 만든 영상을 다시 재료로 써도
// '찍은 날짜'(정렬·이름)가 만든 날이 아니라 원래 찍은 날로 나와야 한다.
//
//   flutter test test/shot_time_meta_e2e_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/encoder_support.dart';
import 'package:videojoin/engine/executor.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/job_log.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/prober.dart';
import 'package:videojoin/engine/rational.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

void main() {
  late Directory work;
  setUpAll(() => work = Directory.systemTemp.createTempSync('vj_shot_meta_'));
  tearDownAll(() => forceDeleteDir(work));

  test('촬영 시각 값 형식', () {
    expect(
      Executor.creationTimeValue(DateTime.utc(2026, 11, 3, 1, 15, 12)),
      '2026-11-03T01:15:12.000000Z',
    );
  });

  test('재료 중 가장 이른 찍은 시각이 결과물에 들어가고, 다시 읽으면 그 날이다', () async {
    // 촬영 시각 정보가 없는 영상 두 개(파일 날짜만 다르게).
    final a = File(p.join(work.path, 'a.mp4'));
    final b = File(p.join(work.path, 'b.mp4'));
    File(p.join(_root, 'testdata', 'same_a.mp4')).copySync(a.path);
    File(p.join(_root, 'testdata', 'same_b.mp4')).copySync(b.path);
    final early = DateTime(2025, 7, 9, 8, 30);
    a.setLastModifiedSync(DateTime(2025, 7, 10, 9, 0));
    b.setLastModifiedSync(early);

    final specs = await Prober(_tools).probeAll([a.path, b.path]);
    // testdata 영상에 촬영 시각이 있으면 이 시험의 전제가 깨진다.
    final noMeta = specs.every((s) => s.metaCreationTime == null);
    final clips = [
      for (var i = 0; i < specs.length; i++) ClipItem(id: '$i', spec: specs[i]),
    ];
    final expected = noMeta
        ? early
        : specs
              .map((s) => s.metaCreationTime!)
              .reduce((x, y) => x.isBefore(y) ? x : y);

    for (final lossless in [true, false]) {
      final settings = OutputSettings(
        lossless: lossless,
        width: 640,
        height: 360,
        frameRate: const Rational(30, 1),
        videoBitrate: 1500000,
        useGpu: false,
        outputDir: work.path,
        outputName: 'out_$lossless',
      );
      final ex = Executor(
        tools: _tools,
        encoders: const EncoderSupport(),
        log: JobLog(File(p.join(work.path, 'job_$lossless.log'))),
      );
      final ev = await ex.run(clips, settings).toList();
      expect(ev.last.stage, JobStage.done, reason: '${ev.last.errorMessage}');

      final out = (await Prober(_tools).probeAll([settings.outputPath])).single;
      expect(out.metaCreationTime, isNotNull, reason: 'lossless=$lossless');
      // 초 단위까지 같다(로컬 시각으로 읽힌다).
      expect(
        out.metaCreationTime!.difference(expected).inSeconds.abs(),
        lessThanOrEqualTo(1),
        reason: 'lossless=$lossless ${out.metaCreationTime} vs $expected',
      );
      // 이 결과물을 다시 재료로 쓰면 찍은 날짜는 원래 날이다(만든 날인 오늘이 아님).
      final again = shotTimes([ClipItem(id: 'o', spec: out)]).single;
      expect(again.year, expected.year);
      expect(again.month, expected.month);
      expect(again.day, expected.day);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
