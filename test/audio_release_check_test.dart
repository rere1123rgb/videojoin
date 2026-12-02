// 배포 전 소리 점검(사람이 듣지 않고): 편집 창 미리보기에서 소리가 맞게 나는지.
//   - 재생 중 자리를 옮기면 소리도 새 자리에서 다시 시작한다
//   - 빨리 보기에서도 소리 크기 설정(작게)이 먹는다
//   - '소리 끄기' 면 빨리 보기에서도 조용하다
//   - 꾹 누르기를 떼면 1배 소리로 돌아온다
//   - 편집 창을 닫으면 소리가 멈춘다
//   - 30분짜리 영상의 빠른 소리 준비 시간(샘플이 있을 때만)
//
//   flutter test test/audio_release_check_test.dart

@Retry(2)
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/frame_grabber.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/prober.dart';
import 'package:videojoin/player/audio_out.dart';
import 'package:videojoin/player/audio_track.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/editor/editor_controller.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// WAV 조각의 평균 크기.
double _level(String path) {
  final raf = File(path).openSync();
  try {
    final info = AudioPrep.parseHeader(raf)!;
    raf.setPositionSync(info.dataOffset);
    final b = raf.readSync(info.dataBytes);
    final s = Int16List.view(b.buffer, b.offsetInBytes, b.length ~/ 2);
    var e = 0.0;
    for (final v in s) {
      e += v.abs();
    }
    return e / s.length;
  } finally {
    raf.closeSync();
  }
}

void main() {
  late Directory dir;
  late String clipPath;

  setUpAll(() async {
    dir = Directory(p.join(_root, 'out', 'audio_release'))..createSync(recursive: true);
    clipPath = p.join(dir.path, 'tone30.mp4');
    final r = await Process.run(_tools.ffmpegPath, [
      '-v', 'error', '-y',
      '-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=30:d=30',
      '-f', 'lavfi', '-i', 'sine=f=440:r=48000:d=30',
      '-c:v', 'libx264', '-preset', 'ultrafast', '-g', '15',
      '-pix_fmt', 'yuv420p', '-c:a', 'aac', clipPath,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  });
  tearDownAll(() {
    AudioOut.stop();
    forceDeleteDir(dir);
  });

  late AppState state;
  late ClipEditorController c;

  Future<void> open() async {
    SharedPreferences.setMockInitialValues({});
    state = AppState();
    final spec = await Prober(_tools).probe(clipPath);
    final clip = ClipItem(id: 't', spec: spec);
    state.clips.add(clip);
    c = ClipEditorController(
      state: state,
      clip: clip,
      grabber: FrameGrabber(_tools),
    );
    c.setSpeed(1.0);
    for (var i = 0;
        i < 80 && (c.audio == null || !c.player!.spedAudio.containsKey(2.0));
        i++) {
      await _wait(100);
    }
    expect(c.audio, isNotNull);
  }

  void close() {
    c.dispose();
    state.dispose();
  }

  test('재생 중 자리를 옮기면 소리도 새 자리에서 다시 시작한다(1배·2배)', () async {
    await open();
    for (final sp in [1.0, 2.0]) {
      c.setSpeed(sp);
      c.seek(3, immediate: true);
      c.play();
      await _wait(800);
      c.seek(15, immediate: true);
      await _wait(900);
      final start = c.player!.debugAudioStartSec;
      // ignore: avoid_print
      print('$sp배: 옮긴 뒤 소리 조각 시작 ${start?.toStringAsFixed(2)} (위치 ${c.pos.toStringAsFixed(2)})');
      expect(start, isNotNull, reason: '소리가 다시 나야 한다');
      expect(start!, closeTo(15, 0.15), reason: '새 자리(15초)부터');
      c.stop();
      await _wait(300);
    }
    close();
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('빨리 보기에서도 소리 크기(작게)가 먹는다', () async {
    final spec = await Prober(_tools).probe(clipPath);
    final prep = AudioPrep(_tools, cacheDirOverride: dir);
    final base = (await prep.prepare(spec))!;
    final sped = (await prep.prepareSpeed(base, 2.0))!;
    final loud = (await AudioOut.prepare(sped, 1, untilSec: 3, gain: 1.0))!;
    final l1 = _level(loud.path);
    final low = (await AudioOut.prepare(sped, 1,
        untilSec: 3, gain: VolumeLevel.low.gain))!;
    final l2 = _level(low.path);
    // ignore: avoid_print
    print('2배 소리 크기: 원래 ${l1.round()}, 작게 ${l2.round()} (비 ${(l2 / l1).toStringAsFixed(2)}, 설정 ${VolumeLevel.low.gain})');
    expect(l2 / l1, closeTo(VolumeLevel.low.gain, 0.05));
  });

  test("'소리 끄기' 면 빨리 보기·꾹 누르기에서도 조용하다", () async {
    await open();
    c.setVolume(VolumeLevel.mute);
    c.setSpeed(2.0);
    c.play();
    await _wait(800);
    expect(AudioOut.started, isFalse, reason: '2배 재생');
    c.stop();
    c.setSpeed(1.0);
    c.startHold(1);
    await _wait(800);
    expect(AudioOut.started, isFalse, reason: '꾹 2배');
    c.endHold();
    close();
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('꾹 누르기를 떼면 1배 소리로 돌아오고, 편집 창을 닫으면 소리가 멈춘다', () async {
    await open();
    c.seek(2, immediate: true);
    c.play();
    await _wait(700);
    c.startHold(1);
    await _wait(1200);
    expect(AudioOut.started, isTrue, reason: '꾹 2배도 소리');
    c.endHold();
    await _wait(900);
    expect(c.playing, isTrue);
    expect(AudioOut.started, isTrue, reason: '떼면 1배 소리');
    final start = c.player!.debugAudioStartSec!;
    expect((start - c.pos).abs(), lessThan(1.2), reason: '1배 소리가 지금 자리 근처부터');
    close();
    await _wait(400);
    expect(AudioOut.started, isFalse, reason: '창을 닫으면 소리도 멈춘다');
  }, timeout: const Timeout(Duration(minutes: 1)));

  final long = p.join(_root, '샘플비디오', '06_긴영상', '긴영상_30분_1080p.mp4');
  test('30분짜리 영상: 소리 뽑기·2배 소리 만들기 시간', () async {
    final spec = await Prober(_tools).probe(long);
    final prep = AudioPrep(_tools, cacheDirOverride: dir);
    final sw = Stopwatch()..start();
    final base = (await prep.prepare(spec))!;
    final t1 = sw.elapsedMilliseconds;
    final sped = (await prep.prepareSpeed(base, 2.0))!;
    final t2 = sw.elapsedMilliseconds - t1;
    // ignore: avoid_print
    print('30분: 소리 뽑기 ${t1}ms, 2배 소리 ${t2}ms, 길이 ${base.durationSec.round()}s → ${sped.durationSec.round()}s');
    expect(sped.durationSec, closeTo(base.durationSec / 2, 1));
    expect(t2, lessThan(30000), reason: '30초 넘게 걸리면 "소리 준비 중"이 너무 길다');
  },
      timeout: const Timeout(Duration(minutes: 5)),
      skip: File(long).existsSync() ? null : '샘플 없음');
}
