import 'dart:async';
import 'dart:io';

import 'editor_controller.dart';

/// 진단용. 환경 변수 `VIDEOJOIN_DEBUG_EDIT` 값. 없으면 빈 문자열.
String get editorDebugMode =>
    Platform.environment['VIDEOJOIN_DEBUG_EDIT'] ?? '';

/// 진단 모드가 켜져 있는가. 켜져 있으면 홈 화면이 첫 영상의 손보기 창을
/// 클릭 없이 바로 띄운다.
bool get editorDebugEnabled =>
    Platform.environment['VIDEOJOIN_DEBUG_EDIT'] != null;

/// [mode] 에 따라 화면 상태를 만들어 둔다. 기본값은 환경 변수.
///  - demo: 가운데를 하나 빼고, 다른 구간을 골라 둔 상태
///  - mark: 구간 시작만 찍어 둔 상태
///  - play: 1.5초 뒤 재생 시작, 3.5초에 정지
///
/// 창이 닫힌 뒤에 타이머가 울려도 컨트롤러가 알아서 무시한다(dispose 후 no-op).
void applyEditorDebugScenario(ClipEditorController c, {String? mode}) {
  final m = mode ?? editorDebugMode;
  if (m.contains('demo') && c.canTrim) {
    final dur = c.dur;
    c.pieces.setRange(dur * 0.30, dur * 0.45, false);
    c.selA = dur * 0.62;
    c.selB = dur * 0.78;
    c.pos = dur * 0.55;
  }
  if (m.contains('mark') && c.canTrim) {
    c.selA = c.dur * 0.40;
    c.selB = null;
    c.pos = c.dur * 0.55;
  }
  // eval: 재생 중 이동·속도 바꾸기를 클릭 없이 차례로 하고, 50ms 마다 상태를
  // VIDEOJOIN_DEBUG_LOG 파일에 적는다(실제 창을 녹화해 결과물로 평가하는 용도).
  if (m.contains('eval')) {
    final logPath = Platform.environment['VIDEOJOIN_DEBUG_LOG'];
    final sw = Stopwatch()..start();
    final out = logPath == null ? null : File(logPath).openWrite();
    void ev(String what) =>
        out?.writeln('${sw.elapsedMilliseconds}\tEVENT\t$what');
    final tick = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (c.disposed) return;
      out?.writeln(
        '${sw.elapsedMilliseconds}\t${c.pos.toStringAsFixed(3)}\t'
        '${c.player?.playing.value ?? false}\t${c.playing}\t${c.speed}\t'
        '${c.speedAudioLoading}',
      );
    });
    final steps = <int, void Function()>{
      1500: () {
        ev('play');
        c.play();
      },
      4000: () {
        ev('seek+5');
        c.seek(c.pos + 5, immediate: true);
      },
      4150: () {
        ev('seek+1');
        c.seek(c.pos + 1, immediate: true);
      },
      7000: () {
        ev('speed2');
        c.setSpeed(2);
      },
      10000: () {
        ev('seek-6');
        c.seek(c.pos - 6, immediate: true);
      },
      12500: () {
        ev('markIn');
        c.markIn();
      },
      13500: () {
        ev('speed3');
        c.setSpeed(3);
      },
      15500: () {
        ev('speed1');
        c.setSpeed(1);
      },
      18000: () {
        ev('stop');
        c.stop();
      },
    };
    steps.forEach(
      (ms, f) => Timer(Duration(milliseconds: ms), () {
        if (!c.disposed) f();
      }),
    );
    Timer(const Duration(milliseconds: 19000), () {
      tick.cancel();
      out?.close();
    });
  }
  // still: 멈춘 장면 찾기를 바로 누른 상태(10초 기준).
  if (m.contains('still')) {
    Timer(const Duration(milliseconds: 800), () async {
      if (c.disposed) return;
      await c.findStills();
      if (!c.disposed) c.setStillMinSec(10);
    });
  }
  // hold: 앞으로 꾹 7초(2배 → 5배 → 10배) → 떼기 → 뒤로 꾹 3초 → 떼기.
  if (m.contains('hold')) {
    Timer(const Duration(milliseconds: 1500), () {
      if (!c.disposed) c.startHold(1);
    });
    Timer(const Duration(milliseconds: 8500), () {
      if (!c.disposed) c.endHold();
    });
    Timer(const Duration(milliseconds: 9500), () {
      if (!c.disposed) c.startHold(-1);
    });
    Timer(const Duration(milliseconds: 12500), () {
      if (!c.disposed) c.endHold();
    });
  }
  if (m.contains('play')) {
    Timer(const Duration(milliseconds: 1500), () {
      if (!c.disposed) c.play();
    });
    Timer(const Duration(milliseconds: 3500), () {
      if (!c.disposed) c.stop();
    });
  }
}
