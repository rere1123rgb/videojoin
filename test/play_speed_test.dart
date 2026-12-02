// 재생 중 자리를 옮겨도 계속 재생, 빨리 보기(재생 속도).
// 실제 ffmpeg·실제 시간으로 돈다(testWidgets 의 가짜 시간을 쓰지 않는다).
//
//   flutter test test/play_speed_test.dart

@Retry(2)
library;

import 'dart:async';
import 'dart:io';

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
import 'package:videojoin/player/clip_player.dart';
import 'package:videojoin/player/frame_pump.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/editor/editor_controller.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

Future<VideoSpec> _spec(String name) =>
    Prober(_tools).probe(p.join(_root, 'testdata', name));

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late Directory cache;

  setUpAll(() {
    cache = Directory(p.join(_root, 'out', 'play_speed_test'));
    forceDeleteDir(cache);
    cache.createSync(recursive: true);
  });
  tearDownAll(() {
    AudioOut.stop();
    forceDeleteDir(cache);
  });

  test('빨리 보기 인자: 2배면 fps 앞에 setpts=PTS/2, 1배면 없음', () async {
    final spec = await _spec('same_a.mp4');
    final g = PlayGeometry.of(spec);
    final two = framePumpArgs(spec, g, fromSec: 1, speed: 2).join(' ');
    expect(two, contains('setpts=PTS/2,fps='));
    final one = framePumpArgs(spec, g, fromSec: 1).join(' ');
    expect(one, isNot(contains('setpts')));
    expect(framePumpArgs(spec, g, fromSec: 1, speed: 1.5).join(' '),
        contains('setpts=PTS/1.5'));
  });

  test('FramePump 2배: 원본 2초 구간이 실제 1초에 끝나고 장수도 1초 분량', () async {
    final spec = await _spec('same_a.mp4');
    final pump = FramePump(
        tools: _tools, spec: spec, fromSec: 0.5, untilSec: 2.5, speed: 2);
    final ended = Completer<void>();
    pump.onEnded = ended.complete;
    final sw = Stopwatch();
    pump.onStarted = sw.start;
    await pump.start();
    await ended.future.timeout(const Duration(seconds: 10));
    final wall = sw.elapsedMilliseconds / 1000;
    final frames = pump.framesShown + pump.framesDropped;
    final fps = pump.geometry.fps.toDouble();
    // ignore: avoid_print
    print('2배: 실제 ${wall.toStringAsFixed(2)}s, 장수 $frames (기대 ${fps.round()})');
    expect(wall, closeTo(1.0, 0.3));
    expect(frames, closeTo(fps, fps * 0.25));
  });

  test('FramePump 0.5배: 원본 1초 구간이 실제 2초에 끝난다', () async {
    final spec = await _spec('same_a.mp4');
    final pump = FramePump(
        tools: _tools, spec: spec, fromSec: 0.5, untilSec: 1.5, speed: 0.5);
    final ended = Completer<void>();
    pump.onEnded = ended.complete;
    final sw = Stopwatch();
    pump.onStarted = sw.start;
    await pump.start();
    await ended.future.timeout(const Duration(seconds: 10));
    final wall = sw.elapsedMilliseconds / 1000;
    // ignore: avoid_print
    print('0.5배: 실제 ${wall.toStringAsFixed(2)}s');
    expect(wall, closeTo(2.0, 0.3));
  });

  test('빨리 보기 소리: 길이가 원본 ÷ 속도, 두 번째는 캐시', () async {
    final spec = await _spec('same_a.mp4');
    final prep = AudioPrep(_tools, cacheDirOverride: cache);
    final base = (await prep.prepare(spec))!;
    for (final s in [0.5, 1.5, 2.0, 3.0]) {
      final t = (await prep.prepareSpeed(base, s))!;
      expect(t.durationSec, closeTo(base.durationSec / s, 0.08),
          reason: '$s배');
      expect(t.wavPath, isNot(base.wavPath));
    }
    final again = await prep.prepareSpeed(base, 2.0);
    expect(again!.wavPath, endsWith('_x2.wav'));
  });

  test('ClipPlayer 2배(소리 포함): 원본 2초를 약 1초에 틀고 끝 위치가 맞다', () async {
    final spec = await _spec('same_a.mp4');
    final player = ClipPlayer(tools: _tools, spec: spec);
    final prep = AudioPrep(_tools, cacheDirOverride: cache);
    player.audio = await prep.prepare(spec);
    player.spedAudio[2.0] = (await prep.prepareSpeed(player.audio!, 2.0))!;
    final ended = Completer<void>();
    player.onEnded = ended.complete;
    var soundWithFrame = false;
    final mid = <double>[];
    player.frame.addListener(() {
      soundWithFrame = soundWithFrame || AudioOut.started;
      mid.add(player.position.value);
    });
    final sw = Stopwatch()..start();
    await player.play(1.0, untilSec: 3.0, speed: 2);
    await ended.future.timeout(const Duration(seconds: 10));
    final wall = sw.elapsedMilliseconds / 1000;
    // ignore: avoid_print
    print('ClipPlayer 2배: 실제 ${wall.toStringAsFixed(2)}s, 위치 ${mid.first}→${mid.last}');
    expect(soundWithFrame, isTrue, reason: '빠른 소리도 그림과 함께 나야 한다');
    expect(wall, lessThan(1.8), reason: '1배였다면 2초+');
    expect(player.position.value, closeTo(3.0, 0.05));
    expect(mid.last, greaterThan(2.5));
    player.dispose();
  });

  group('편집 창: 재생 중 자리를 옮겨도 계속 재생', () {
    late AppState state;
    late ClipEditorController c;
    late ClipItem clip;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      state = AppState();
      final spec = await _spec('same_a.mp4');
      clip = ClipItem(id: 'x', spec: spec);
      state.clips.add(clip);
      c = ClipEditorController(
        state: state,
        clip: clip,
        grabber: FrameGrabber(_tools),
        loadAudio: false,
      );
      // 속도는 실행 안에서 이어지므로(앞 시험·재시도의 값) 1배로 시작한다.
      c.setSpeed(1.0);
    });
    tearDown(() async {
      c.dispose();
      state.dispose();
      await _wait(300);
    });

    test('1초 ▶ 를 연달아 눌러도 마지막 자리에서 다시 재생된다', () async {
      c.play();
      await _wait(700);
      expect(c.playing, isTrue);
      c.seek(c.pos + 1, immediate: true);
      expect(c.playing, isTrue, reason: '다시 틀기를 기다리는 동안도 재생 중');
      c.seek(c.pos + 1, immediate: true);
      final target = c.pos;
      await _wait(900);
      expect(c.player!.playing.value, isTrue, reason: '새 자리에서 다시 재생');
      expect(c.pos, greaterThan(target), reason: '옮긴 자리부터 앞으로 간다');
      expect(c.pos, lessThan(target + 1.2));
    });

    test('멈춘 상태에서 옮기면 멈춘 그대로', () async {
      c.seek(2, immediate: true);
      await _wait(500);
      expect(c.playing, isFalse);
      expect(c.pos, closeTo(2, 0.01));
    });

    test('옮긴 직후 [멈춤] 을 누르면 다시 재생하지 않는다', () async {
      c.play();
      await _wait(600);
      c.seek(c.pos + 1, immediate: true);
      c.togglePlay();
      await _wait(700);
      expect(c.playing, isFalse);
    });

    test('I·O 를 찍어도 재생이 계속된다', () async {
      c.play();
      await _wait(600);
      c.markIn();
      await _wait(800);
      c.markOut();
      expect(c.sel, isNotNull);
      expect(c.player!.playing.value, isTrue);
    });

    test('[구간을 고를 때 재생 멈추기] 를 켜면 I 를 찍을 때 멈춘다', () async {
      c.setStopOnMark(true);
      c.play();
      await _wait(600);
      c.markIn();
      await _wait(300);
      expect(c.playing, isFalse);
      expect(c.selA, isNotNull);
      c.setStopOnMark(false);
    });

    test('장면 띠를 끌어 고르기: 체크 끔이면 고른 처음부터 이어 재생, 켬이면 멈춤', () async {
      c.play();
      await _wait(600);
      c.beginDrag(1.0);
      c.updateDrag(2.5);
      c.endDrag();
      await _wait(700);
      expect(c.playing, isTrue, reason: '체크가 꺼져 있으면 이어 재생');
      expect(c.pos, greaterThan(1.0));
      expect(c.pos, lessThan(2.2));
      c.setStopOnMark(true);
      c.beginDrag(1.0);
      c.updateDrag(2.5);
      c.endDrag();
      await _wait(500);
      expect(c.playing, isFalse, reason: '체크가 켜져 있으면 멈춘 채');
      c.setStopOnMark(false);
    });

    test('재생 중 뺀 구간을 누르면 멈추고 그 구간을 고른다', () async {
      c.seek(1, immediate: true);
      c.markIn();
      c.seek(2, immediate: true);
      c.markOut();
      c.applySelection(false);
      c.seek(0, immediate: true);
      c.play();
      await _wait(500);
      c.tapStrip(1.5);
      await _wait(500);
      expect(c.playing, isFalse);
      expect(c.sel!.lo, closeTo(1, 0.01));
      expect(c.sel!.hi, closeTo(2, 0.01));
    });

    test('속도 바꾸기: 재생 중이면 그 자리에서 새 속도로 이어 가고, 단축키도 같다', () async {
      expect(c.speed, 1.0);
      c.play();
      await _wait(500);
      c.setSpeed(2.0);
      // 다시 띄우는 시간(PC 가 바쁘면 길어짐)은 빼고, 실제로 움직이기 시작한
      // 뒤부터 잰다.
      await _wait(300);
      for (var i = 0; i < 60; i++) {
        final p0 = c.pos;
        await _wait(50);
        if (c.player!.playing.value && c.pos > p0) break;
      }
      final a = c.pos;
      await _wait(1000);
      final moved = c.pos - a;
      // ignore: avoid_print
      print('2배로 1초 동안 ${moved.toStringAsFixed(2)}초 이동');
      expect(c.playing, isTrue);
      expect(moved, closeTo(2.0, 0.5));
      c.faster();
      expect(c.speed, 3.0);
      c.faster();
      expect(c.speed, 3.0, reason: '끝 단계에서 더 안 올라간다');
      c.slower();
      expect(c.speed, 2.0);
      c.normalSpeed();
      expect(c.speed, 1.0);
      c.slower();
      expect(c.speed, 0.5, reason: '느리게 보기(0.5배)');
      c.slower();
      expect(c.speed, 0.5, reason: '처음 단계에서 더 안 내려간다');
      c.normalSpeed();
    });

    test('속도는 다음 편집 창에도 이어진다(같은 실행 안에서)', () async {
      c.setSpeed(1.5);
      final c2 = ClipEditorController(
        state: state,
        clip: clip,
        grabber: FrameGrabber(_tools),
        createPlayer: false,
      );
      expect(c2.speed, 1.5);
      c2.dispose();
      c.setSpeed(1.0);
    });
  });

  group('꾹 눌러 훑기', () {
    late AppState state;
    late ClipEditorController c;
    late String longPath;

    setUpAll(() async {
      // 40초, 키프레임 0.5초마다, 소리 있음.
      longPath = p.join(cache.path, 'long40.mp4');
      final r = await Process.run(_tools.ffmpegPath, [
        '-v', 'error', '-y',
        '-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=30:d=40',
        '-f', 'lavfi', '-i', 'sine=f=440:r=48000:d=40',
        '-c:v', 'libx264', '-preset', 'ultrafast', '-g', '15',
        '-pix_fmt', 'yuv420p', '-c:a', 'aac', longPath,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      state = AppState();
      final spec = await Prober(_tools).probe(longPath);
      final clip = ClipItem(id: 'h', spec: spec);
      state.clips.add(clip);
      c = ClipEditorController(
        state: state,
        clip: clip,
        grabber: FrameGrabber(_tools),
        loadAudio: false,
      );
      c.setSpeed(1.0);
    });
    tearDown(() async {
      c.endHold();
      c.dispose();
      state.dispose();
      await _wait(300);
    });

    test('누른 시간에 따른 배속: 2.5초 전 2배, 5초 전 5배, 그 뒤 10배', () {
      double at(int ms) =>
          ClipEditorController.holdSpeedFor(Duration(milliseconds: ms));
      expect(at(0), 2);
      expect(at(2400), 2);
      expect(at(2500), 5);
      expect(at(4900), 5);
      expect(at(5000), 10);
    });

    test('멈춘 상태에서 앞으로 꾹: 2배로 가다가 2.5초 뒤 5배(키프레임), 떼면 멈춤', () async {
      c.seek(2, immediate: true);
      c.startHold(1);
      expect(c.holding, isTrue);
      expect(c.holdSpeed, 2);
      await _wait(2200);
      final at22 = c.pos;
      // ignore: avoid_print
      print('2배 2.2초 뒤 위치 ${at22.toStringAsFixed(2)}');
      expect(at22, greaterThan(4.5), reason: '2초에서 2배로 2.2초 → 약 6초(다시 띄우는 시간 빼고)');
      await _wait(1000);
      expect(c.holdSpeed, 5);
      final a = c.pos;
      await _wait(1000);
      final moved = c.pos - a;
      // ignore: avoid_print
      print('5배 1초 동안 ${moved.toStringAsFixed(2)}초');
      expect(moved, greaterThan(3.0));
      c.endHold();
      await _wait(600);
      expect(c.holding, isFalse);
      expect(c.playing, isFalse, reason: '원래 멈춰 있었으니 멈춘다');
    });

    test('재생 중에 꾹 → 떼면 원래 속도로 이어 재생', () async {
      c.play();
      await _wait(600);
      c.startHold(1);
      await _wait(1200);
      c.endHold();
      await _wait(700);
      expect(c.playing, isTrue);
      final a = c.pos;
      await _wait(1000);
      expect(c.pos - a, closeTo(1.0, 0.4), reason: '1배로 돌아왔다');
    });

    test('뒤로 꾹: 장면을 보여 주며 뒤로 가고, 떼면 그 자리에 멈춤', () async {
      c.seek(30, immediate: true);
      await _wait(400);
      final before = c.frame;
      c.startHold(-1);
      await _wait(1500);
      final pos = c.pos;
      // ignore: avoid_print
      print('뒤로 1.5초 동안 30 → ${pos.toStringAsFixed(2)}');
      expect(pos, lessThan(28.5));
      expect(pos, greaterThan(25.0));
      expect(c.frame, isNot(before), reason: '뒤로 가면서 장면이 바뀐다');
      c.endHold();
      await _wait(300);
      expect(c.playing, isFalse);
      expect(c.pos, closeTo(pos, 0.6));
    });
  });
}
