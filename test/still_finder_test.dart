// 멈춘 장면 찾기: 움직이는 장면·멈춘 장면(카메라 잡음)·까만 장면을 섞은 영상으로
// 기준값을 확인한다. 실제 자전거 영상의 적중률은 사용자 확인이 필요하다.
//
//   flutter test test/still_finder_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/prober.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/frame_grabber.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/still_finder.dart';
import 'package:videojoin/state/app_state.dart';
import 'package:videojoin/ui/editor/editor_controller.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

Future<void> _ff(List<String> args) async {
  final r = await Process.run(_tools.ffmpegPath, ['-v', 'error', '-y', ...args]);
  expect(r.exitCode, 0, reason: '${r.stderr}');
}

void main() {
  late Directory dir;
  late String path;

  setUpAll(() async {
    dir = Directory(p.join(_root, 'out', 'still_test'))..createSync(recursive: true);
    // 달림 15초 → 멈춤 40초(잡음) → 천천히 10초 → 멈춤 12초 → 달림 5초
    // → 까만 화면 25초 → 달림 8초
    final parts = <String>[];
    Future<String> part(String name, String src, double d) async {
      final out = p.join(dir.path, '$name.mp4');
      await _ff([
        '-f', 'lavfi', '-i', src,
        '-t', '$d', '-r', '30', '-s', '1280x720',
        '-c:v', 'libx264', '-preset', 'ultrafast', '-g', '30',
        '-pix_fmt', 'yuv420p', out,
      ]);
      parts.add(out);
      return out;
    }

    // 멈춘 장면: 한 장의 그림에 강한 카메라 잡음(noise)을 얹는다.
    const still = 'testsrc2=size=1280x720:rate=30,'
        'trim=start=1:end=1.04,loop=loop=-1:size=1,setpts=N/30/TB,'
        'noise=alls=10:allf=t';
    // 달리는 장면: 큰 그림을 가로로 훑는다(자전거 카메라처럼 화면이 흘러감).
    const ride = "testsrc2=size=3840x720:rate=30,"
        "crop=1280:720:x='mod(t*300\,2560)':y=0";
    // 천천히 걷는 정도의 움직임.
    const slow = "testsrc2=size=3840x720:rate=30,"
        "crop=1280:720:x='mod(t*40\,2560)':y=0";
    await part('a', ride, 15);
    await part('b', still, 40);
    await part('c', slow, 10);
    await part('d', still, 12);
    await part('d2', ride, 5);
    await part('e', 'color=c=black:s=1280x720:r=30,noise=alls=4:allf=t', 25);
    await part('f', ride, 8);
    final list = File(p.join(dir.path, 'list.txt'))
      ..writeAsStringSync(parts.map((e) => "file '${e.replaceAll('\\', '/')}'").join('\n'));
    path = p.join(dir.path, 'mix.mp4');
    await _ff(['-f', 'concat', '-safe', '0', '-i', list.path, '-c', 'copy', path]);
  });
  tearDownAll(() => forceDeleteDir(dir));

  test('멈춘 곳 40초·까만 곳 25초는 찾고, 12초짜리는 20초 기준에서 뺀다', () async {
    final spec = await Prober(_tools).probe(path);
    final samples = await StillFinder(_tools).measure(spec);
    // ignore: avoid_print
    print('키프레임 ${samples.length}개, diff 예: ${samples.take(20).map((s) => s.diff.toStringAsFixed(1)).join(' ')}');
    final spans = StillFinder.spansFrom(samples, minSec: 20, duration: spec.durationSec);
    // ignore: avoid_print
    print(spans);
    expect(spans.length, 2);
    expect(spans[0].start, closeTo(15, 1.5));
    expect(spans[0].end, closeTo(55, 1.5));
    expect(spans[0].dark, isFalse);
    expect(spans[1].start, closeTo(82, 1.5));
    expect(spans[1].end, closeTo(107, 1.5));
    expect(spans[1].dark, isTrue);

    final short = StillFinder.spansFrom(samples, minSec: 10, duration: spec.durationSec);
    expect(short.length, 3, reason: '10초 기준이면 12초짜리도 잡힌다');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('모든 장면이 키프레임인 영상도 움직이는 곳을 멈춘 것으로 보지 않는다', () async {
    final f = p.join(dir.path, 'allintra.mov');
    // 천천히 움직임 15초 + 멈춤 15초 + 천천히 움직임 15초.
    final r = await Process.run(_tools.ffmpegPath, [
      '-v', 'error', '-y', '-f', 'lavfi',
      '-i', 'testsrc2=s=640x360:r=30:d=45',
      '-vf',
      "setpts=PTS,select='lt(t,15)+gte(t,30)',setpts='if(lt(N,450),N,N+450)/30/TB',fps=30",
      '-c:v', 'mjpeg', '-q:v', '5', f,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final spec = await Prober(_tools).probe(f);
    final s = await StillFinder(_tools).measure(spec);
    final spans = StillFinder.spansFrom(s, minSec: 5, duration: spec.durationSec);
    expect(spans, hasLength(1), reason: '$spans');
    expect(spans.single.start, closeTo(15, 1));
    expect(spans.single.end, closeTo(30, 1));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('잰 값을 남겨 두고 다시 쓴다. 바뀐 파일·깨진 값은 다시 잰다', () async {
    final cache = Directory(p.join(dir.path, 'cache'));
    StillFinder.cacheDirOverride = cache;
    addTearDown(() => StillFinder.cacheDirOverride = null);
    final spec = await Prober(_tools).probe(path);
    final a = await StillFinder(_tools).measure(spec);
    final f = cache.listSync().whereType<File>().single;
    // ignore: avoid_print
    print('영상 ${spec.durationSec.round()}초, 값 ${a.length}개 → ${f.lengthSync()} 바이트');
    // ffmpeg 이 없어도 남겨 둔 값으로 나온다.
    final none = FFTools(ffmpegPath: 'none.exe', ffprobePath: 'none.exe');
    final b = await StillFinder(none).measure(spec);
    expect([for (final x in b) (x.t, x.diff, x.luma)], [
      for (final x in a) (x.t, x.diff, x.luma),
    ]);
    await expectLater(
      StillFinder(none).measure(spec, fresh: true),
      throwsA(isA<ProcessException>()),
    );
    f.writeAsStringSync('깨짐');
    expect((await StillFinder(_tools).measure(spec)).length, a.length);
    File(path).setLastModifiedSync(DateTime(2020));
    final changed = await Prober(_tools).probe(path);
    await expectLater(
      StillFinder(none).measure(changed),
      throwsA(isA<ProcessException>()),
    );
    // 중간에 멈춘 것은 남기지 않는다.
    await StillFinder(_tools).measure(changed, cancelled: () => true);
    expect(cache.listSync().length, 1);
    // 90일 넘게 안 쓴 것만 지운다. 쓰면 다시 90일.
    final old = DateTime.now().subtract(const Duration(days: 91));
    f.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 89)));
    StillFinder.prune();
    expect(f.existsSync(), isTrue);
    File(path).setLastModifiedSync(spec.fileModified);
    f.setLastModifiedSync(old);
    await StillFinder(none).measure(await Prober(_tools).probe(path));
    StillFinder.prune();
    expect(f.existsSync(), isTrue, reason: '방금 썼다');
    f.setLastModifiedSync(old);
    StillFinder.prune();
    expect(f.existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('짧은 움직임(3초 이하)은 다리를 놓아 한 구간으로', () {
    final s = <StillSample>[
      for (var t = 0; t <= 60; t++)
        StillSample(t.toDouble(), (t >= 30 && t <= 32) ? 9 : 0.3, 120),
    ];
    final spans = StillFinder.spansFrom(s, minSec: 20, duration: 60);
    expect(spans.length, 1);
    expect(spans.first.start, 0);
    expect(spans.first.end, 60);
  });

  test('편집 창: 찾기 → 길이 기준 → 모두 빼기 → 되돌리기', () async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();
    final spec = await Prober(_tools).probe(path);
    final clip = ClipItem(id: 's', spec: spec);
    state.clips.add(clip);
    final c = ClipEditorController(
      state: state,
      clip: clip,
      grabber: FrameGrabber(_tools),
      createPlayer: false,
    );
    expect(c.stillSpans, isEmpty);
    await c.findStills();
    expect(c.stillSpans.length, 1, reason: '기본 30초 기준: 40초짜리만');
    c.setStillMinSec(300);
    expect(c.stillSpans, isEmpty, reason: '5분 기준이면 없다');
    c.setStillMinSec(10);
    expect(c.stillSpans.length, 3);
    expect(c.stillCheckedLeft.length, 3, reason: '찾으면 모두 체크된 상태');
    c.toggleStill(c.stillSpans[1]);
    expect(c.stillCheckedLeft.length, 2);
    c.toggleStill(c.stillSpans[1]);
    c.selectStill(c.stillSpans.first);
    expect(c.sel!.lo, closeTo(15, 1.5));
    c.removeStills(c.stillCheckedLeft);
    expect(c.stillCheckedLeft, isEmpty);
    expect(c.stillSpans.every(c.stillRemoved), isTrue);
    final keep = c.currentEdit.keep;
    // ignore: avoid_print
    print(keep);
    expect(keep.length, 4, reason: '세 곳을 빼면 네 토막이 남는다');
    c.undo();
    expect(c.currentEdit.keep, isEmpty, reason: '되돌리면 처음 상태');
    // [닫기]: 처음 모습(목록 없음)으로, 고른 구간도 풀림. 다시 찾으면 바로 나온다.
    c.selectStill(c.stillSpans.first);
    c.closeStills();
    expect(c.stillSamples, isNull);
    expect(c.sel, isNull);
    await c.findStills();
    expect(c.stillSpans, isNotEmpty);
    // 다시 열면(같은 실행 안) 다시 재지 않고 바로 보인다.
    final c2 = ClipEditorController(
      state: state,
      clip: clip,
      grabber: FrameGrabber(_tools),
      createPlayer: false,
    );
    expect(c2.stillSamples, isNotNull);
    // [다시 찾기]는 지난 결과를 버리고 다시 잰다.
    await c2.findStills(again: true);
    expect(c2.stillSamples, isNotNull);
    c2.dispose();
    c.dispose();
    state.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
