// 소리 실험(사람이 듣지 않고 확인): 매초 0.1초씩 1kHz 삑이 나는 영상으로
//  - 빠르게/느리게 만든 소리에서 삑 간격이 1초 ÷ 배속인지
//  - 음 높이(1kHz)가 그대로인지(곰플레이어처럼)
//  - 아무 자리에서 틀어도 소리 조각의 첫 삑이 화면 시각과 맞는지
//  - 꾹 눌러 2배일 때 소리가 나고, 5배부터는 꺼지는지
// 스피커로 실제로 나가는 시점(장치 지연)은 여기서 재지 못한다.
//
//   flutter test test/audio_speed_check_test.dart

@Retry(2)
library;

import 'dart:io';
import 'dart:math' as math;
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

/// WAV(16비트 모노) 의 샘플.
(Int16List, int) _pcm(String path, {int? offset, int? bytes, int? rate}) {
  final raf = File(path).openSync();
  try {
    final info = AudioPrep.parseHeader(raf)!;
    final off = offset ?? info.dataOffset;
    final n = bytes ?? info.dataBytes;
    raf.setPositionSync(off);
    final b = raf.readSync(n);
    return (
      Int16List.view(b.buffer, b.offsetInBytes, b.length ~/ 2),
      rate ?? info.sampleRate,
    );
  } finally {
    raf.closeSync();
  }
}

/// 삑이 시작하는 시각들(초). 10ms 창의 크기가 문턱을 넘는 순간.
List<double> _onsets(Int16List s, int rate) {
  final win = rate ~/ 100;
  final out = <double>[];
  var on = false;
  for (var i = 0; i + win <= s.length; i += win) {
    var e = 0.0;
    for (var j = i; j < i + win; j++) {
      e += s[j].abs();
    }
    e /= win;
    if (!on && e > 400) {
      on = true;
      out.add(i / rate);
    } else if (on && e < 80) {
      on = false;
    }
  }
  return out;
}

/// 삑 하나의 주파수(영점 교차로). 시작 5ms 뒤부터 [ms] 동안 잰다.
/// 3배면 0.1초 삑이 33ms 로 줄어드니 짧게 재야 한다.
double _freqAt(Int16List s, int rate, double at, {int ms = 40}) {
  final a = (at * rate).round() + rate * 5 ~/ 1000;
  final b = math.min(a + rate * ms ~/ 1000, s.length);
  var z = 0;
  for (var i = a + 1; i < b; i++) {
    if ((s[i - 1] < 0) != (s[i] < 0)) z++;
  }
  return z / 2 / ((b - a) / rate);
}

void main() {
  late Directory dir;
  late String clipPath;
  late AudioTrack base;

  setUpAll(() async {
    dir = Directory(p.join(_root, 'out', 'audio_speed'))..createSync(recursive: true);
    clipPath = p.join(dir.path, 'beep.mp4');
    final r = await Process.run(_tools.ffmpegPath, [
      '-v', 'error', '-y',
      '-f', 'lavfi', '-i', 'color=c=gray:s=320x180:r=30:d=12',
      '-f', 'lavfi',
      '-i', "sine=f=1000:r=48000:d=12,volume='if(lt(mod(t,1),0.1),0.5,0)':eval=frame",
      '-c:v', 'libx264', '-preset', 'ultrafast', '-c:a', 'aac', '-shortest',
      clipPath,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final spec = await Prober(_tools).probe(clipPath);
    base = (await AudioPrep(_tools, cacheDirOverride: dir).prepare(spec))!;
  });
  tearDownAll(() {
    AudioOut.stop();
    forceDeleteDir(dir);
  });

  for (final speed in [0.5, 1.5, 2.0, 3.0]) {
    test('$speed배 소리: 삑 간격 ${(1 / speed).toStringAsFixed(2)}초, 음 높이 1kHz 그대로', () async {
      final t = (await AudioPrep(_tools, cacheDirOverride: dir)
          .prepareSpeed(base, speed))!;
      final (s, rate) = _pcm(t.wavPath);
      final on = _onsets(s, rate);
      final gaps = [for (var i = 1; i < on.length; i++) on[i] - on[i - 1]];
      // 삑 길이(0.1초 ÷ 배속)보다 짧게 잰다.
      final ms = math.min(40, (100 / speed).floor() - 10);
      final freqs = [for (final o in on.take(6)) _freqAt(s, rate, o, ms: ms)];
      // ignore: avoid_print
      print('$speed배: 삑 ${on.length}개, 간격 ${gaps.take(5).map((g) => g.toStringAsFixed(3)).join(' ')}'
          ', 높이 ${freqs.map((f) => f.round()).join(' ')}Hz');
      expect(on.length, closeTo(12, 1));
      // 하나하나의 간격보다 "갈수록 밀리지 않는가" 를 본다: k 번째 삑은 첫 삑 +
      // k ÷ 배속 자리에 있어야 한다(소리를 늘리는 방식이 시작을 수십 ms 흐린다).
      var worst = 0.0;
      for (var k = 0; k < on.length; k++) {
        final dev = (on[k] - on.first - k / speed).abs();
        if (dev > worst) worst = dev;
      }
      // ignore: avoid_print
      print('  가장 큰 어긋남 ${(worst * 1000).round()}ms');
      expect(worst, lessThan(0.06));
      expect(gaps, isNotEmpty);
      // 삑 가장자리에 걸린 측정 한두 개는 튈 수 있어 가운데 값으로 본다.
      final sorted = [...freqs]..sort();
      final median = sorted[sorted.length ~/ 2];
      expect(median, closeTo(1000, 50), reason: '음 높이가 바뀌면 안 된다');
    });
  }

  test('아무 자리에서 틀어도 소리 조각의 첫 삑이 화면 시각과 맞다(2배, 3.3초부터)', () async {
    final sped = (await AudioPrep(_tools, cacheDirOverride: dir)
        .prepareSpeed(base, 2.0))!;
    // ClipPlayer 와 같은 계산: 원본 3.3초 → 소리 파일 1.65초.
    const from = 3.3;
    final chunk = (await AudioOut.prepare(sped, from / 2.0, first: true))!;
    final (s, rate) = _pcm(chunk.path);
    final on = _onsets(s, rate);
    // 원본 4초의 삑은 (4 - 3.3) / 2 = 0.35초 뒤에 들려야 한다.
    // ignore: avoid_print
    print('첫 삑 ${on.first.toStringAsFixed(3)}초 (기대 0.350), 다음 ${on[1].toStringAsFixed(3)} (기대 0.850)');
    expect(on.first, closeTo(0.35, 0.025));
    expect(on[1], closeTo(0.85, 0.025));
  });

  test('꾹 눌러 2배면 소리가 나고, 5배로 넘어가면 꺼진다', () async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();
    final spec = await Prober(_tools).probe(clipPath);
    final clip = ClipItem(id: 'b', spec: spec);
    state.clips.add(clip);
    final c = ClipEditorController(
      state: state,
      clip: clip,
      grabber: FrameGrabber(_tools),
    );
    // 소리 준비 + 2배 소리 미리 만들기
    for (var i = 0; i < 60 && (c.audio == null || !c.player!.spedAudio.containsKey(2.0)); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(c.player!.spedAudio.containsKey(2.0), isTrue, reason: '2배 소리를 미리 만들어 둔다');
    c.startHold(1);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(AudioOut.started, isTrue, reason: '2배는 소리가 난다');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(c.holdSpeed, 5);
    expect(AudioOut.started, isFalse, reason: '5배부터는 소리를 끈다');
    c.endHold();
    c.dispose();
    state.dispose();
  }, timeout: const Timeout(Duration(minutes: 1)));
}
