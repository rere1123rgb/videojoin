// 더 다듬기(소리 크기 맞추기·바람 소리·흔들림): 필터 모양, 저장·대기열 왕복,
// 무손실 판단, 작업 폴더 이름(이어하기)까지. 실제로 만들어 보는 시험은
// polish_render_e2e_test.dart.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/executor.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/job_queue.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/queue_store.dart';
import 'package:videojoin/engine/rational.dart';

VideoSpec _spec(String path, double duration) => VideoSpec(
  path: path,
  fileSize: 1000000,
  fileModified: DateTime(2024, 1, 1),
  fileCreated: DateTime(2024, 1, 1),
  rawWidth: 1920,
  rawHeight: 1080,
  durationSec: duration,
  videoCodec: 'h264',
  pixFmt: 'yuv420p',
  hasAudio: true,
  audioCodec: 'aac',
  audioSampleRate: 48000,
  audioChannels: 2,
);

ClipItem _clip(String id, {double duration = 10}) =>
    ClipItem(id: id, spec: _spec('C:\\v\\$id.mp4', duration));

/// 필터 체인에서 [name] 앞의 필터들.
List<String> _before(String chain, String name) {
  final parts = chain.split(',');
  return parts.sublist(0, parts.indexWhere((x) => x.startsWith(name)));
}

OutputSettings _settings({Polish polish = Polish.none}) => OutputSettings(
  lossless: false,
  width: 1920,
  height: 1080,
  frameRate: const Rational(30, 1),
  videoBitrate: 8000000,
  polish: polish,
  outputDir: 'C:\\out',
  outputName: 'x',
);

void main() {
  group('소리 필터', () {
    test('바람 소리는 맨 앞(속도·크기보다 먼저)', () {
      final af = Executor.buildAudioFilter(
        const Fx(speed: 2, volume: VolumeLevel.low),
        wind: true,
      );
      expect(af, startsWith('highpass='));
      expect(af.indexOf('afftdn'), lessThan(af.indexOf('atempo')));
      expect(af.indexOf('atempo'), lessThan(af.indexOf('volume')));
    });

    test('보정값은 사용자가 고른 크기에 곱한다', () {
      // +6 dB ≈ 2배, 작게(0.5)와 곱하면 약 1.0 → 리미터 없음.
      final af = Executor.buildAudioFilter(
        const Fx(volume: VolumeLevel.low),
        gainDb: 6,
      );
      final v = double.parse(RegExp(r'volume=([\d.]+)').firstMatch(af)!.group(1)!);
      expect(v, closeTo(0.5 * 1.995, 0.01));
      // 키우는 쪽이면 리미터
      final up = Executor.buildAudioFilter(Fx.none, gainDb: 6);
      expect(up, contains('alimiter'));
      // 줄이는 쪽이면 리미터 없음
      final down = Executor.buildAudioFilter(Fx.none, gainDb: -6);
      expect(down, isNot(contains('alimiter')));
    });

    test('소리 끄기는 보정해도 끔', () {
      final af = Executor.buildAudioFilter(
        const Fx(volume: VolumeLevel.mute),
        gainDb: 10,
      );
      expect(af, contains('volume=0.000'));
    });

    test('보정 없음 + 기본 크기면 volume 없음(예전과 같음)', () {
      expect(Executor.buildAudioFilter(Fx.none), '');
      expect(Executor.buildAudioFilter(Fx.none, gainDb: 0), '');
    });

    test('잰 크기 → 보정값: 목표 -16, ±12 제한, 거의 무음은 그대로', () {
      expect(Executor.loudnessGainDb(-23), closeTo(7, 1e-9));
      expect(Executor.loudnessGainDb(-10), closeTo(-6, 1e-9));
      expect(Executor.loudnessGainDb(-40), 12);
      expect(Executor.loudnessGainDb(0), -12);
      expect(Executor.loudnessGainDb(-70), 0);
      expect(Executor.loudnessGainDb(double.nan), 0);
    });
  });

  group('화면 필터(흔들림)', () {
    test('재기는 크기 맞춤 전에서 끝나고, 다듬기는 같은 자리에 들어간다', () {
      final c = _clip('a');
      final s = _settings(polish: const Polish(stabilize: true));
      final detect = Executor.buildFilterChain(c, s, stabDetect: '000a.trf');
      expect(detect, endsWith('vidstabdetect=shakiness=6:accuracy=12:result=000a.trf'));
      expect(detect, isNot(contains('scale=1920')));
      final tr = Executor.buildFilterChain(c, s, stabFile: '000a.trf');
      expect(tr, contains('vidstabtransform=input=000a.trf'));
      expect(
        tr.indexOf('vidstabtransform'),
        lessThan(tr.indexOf('scale=1920')),
      );
      // 재기 체인은 다듬기 체인의 앞부분과 똑같아야 프레임이 맞는다.
      expect(_before(detect, 'vidstabdetect'), _before(tr, 'vidstabtransform'));
    });

    test('회전·속도가 있어도 재기 체인 = 다듬기 앞부분', () {
      final c = _clip('a')..userRotation = 90;
      final s = _settings(polish: const Polish(stabilize: true));
      const fx = Fx(rotation: 90, speed: 4);
      final detect = Executor.buildFilterChain(c, s, fx: fx, stabDetect: 't');
      final tr = Executor.buildFilterChain(c, s, fx: fx, stabFile: 't');
      expect(detect, contains('transpose=1'));
      expect(_before(detect, 'vidstabdetect'), _before(tr, 'vidstabtransform'));
    });

    test('흔들림 파일이 없으면(끔) 필터도 없다', () {
      final tr = Executor.buildFilterChain(_clip('a'), _settings());
      expect(tr, isNot(contains('vidstab')));
    });
  });

  group('계획·저장', () {
    test('하나라도 켜면 무손실을 막는다(이유 문구)', () {
      final clips = [_clip('a'), _clip('b')];
      expect(JobPlan.analyze(clips).losslessPossible, isTrue);
      for (final p in const [
        Polish(loudness: true),
        Polish(wind: true),
        Polish(stabilize: true),
      ]) {
        final plan = JobPlan.analyze(clips, polish: p);
        expect(plan.losslessPossible, isFalse);
        expect(plan.losslessBlockedReason, contains('영상·소리 보정'));
      }
    });

    test('흔들림 줄이기는 예상 시간을 늘린다', () {
      final clips = [_clip('a', duration: 600)];
      final plan = JobPlan.analyze(clips);
      final a = plan.estimateSeconds(_settings());
      final b = plan.estimateSeconds(
        _settings(polish: const Polish(stabilize: true)),
      );
      expect(b, greaterThan(a * 2));
    });

    test('Polish json 왕복, 옛 값(없음)은 모두 꺼짐', () {
      const p0 = Polish(loudness: true, stabilize: true);
      expect(Polish.fromJson(p0.toJson()), p0);
      expect(Polish.fromJson(null), Polish.none);
      expect(Polish.fromJson(const {}), Polish.none);
      expect(Polish.none.toJson(), isEmpty);
    });

    test('대기열 왕복과 clone', () {
      final dir = Directory.systemTemp.createTempSync('vj_polish_');
      addTearDown(() => forceDeleteDir(dir));
      final s = _settings(polish: const Polish(wind: true, stabilize: true));
      expect(s.clone().polish, s.polish);
      final clips = [_clip('a')];
      final store = QueueStore(p.join(dir.path, 'q.json'));
      store.save([
        QueuedJob(
          id: 'q1',
          clips: clips,
          settings: s,
          plan: JobPlan.analyze(clips, polish: s.polish),
        ),
      ]);
      expect(store.load().single.settings.polish, s.polish);
    });
  });
}
