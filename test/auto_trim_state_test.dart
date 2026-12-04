// 메인 창의 처음·끝 자동 다듬기(AppState.autoTrimAll). ffmpeg 없이, 잰 값을
// StillFinder.cache 에 미리 넣어 둔다.
//
//   flutter test test/auto_trim_state_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/still_finder.dart';
import 'package:videojoin/state/app_state.dart';

VideoSpec _spec(String name, double dur, {bool ok = true}) => VideoSpec(
  path: 'C:\\nowhere\\$name.mp4',
  fileSize: 1,
  fileModified: DateTime(2026),
  fileCreated: DateTime(2026),
  ok: ok,
  rawWidth: 1920,
  rawHeight: 1080,
  durationSec: dur,
);

/// 1초마다 키프레임. 'm' 움직임, 's' 멈춤, 'd' 까만 화면.
List<StillSample> _samples(int n, String Function(int t) kind) => [
  for (var t = 0; t < n; t++)
    switch (kind(t)) {
      's' => StillSample(t.toDouble(), 0.3, 120),
      'd' => StillSample(t.toDouble(), 0, 5),
      _ => StillSample(t.toDouble(), 20, 120),
    },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState s;

  ClipItem add(String id, double dur, String Function(int t) kind) {
    final c = ClipItem(id: id, spec: _spec(id, dur));
    StillFinder.cache[StillFinder.keyOf(c.spec)] = _samples(
      dur.floor() + 1,
      kind,
    );
    s.clips.add(c);
    return c;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // tools 는 비워 둔다: 캐시에 없는 영상은 잴 수 없어 건너뛴다.
    s = AppState();
  });

  tearDown(() {
    StillFinder.cache.clear();
    s.dispose();
  });

  test('앞뒤를 다듬고, 바뀐 수와 살펴본 수를 돌려준다', () async {
    final a = add('a', 60, (t) => t <= 3 ? 'd' : (t >= 51 ? 's' : 'm'));
    final b = add('b', 60, (_) => 'm');
    final c = add('c', 30, (_) => 's'); // 전부 멈춤 → 손대지 않는다
    final progress = <(int, int)>[];
    final r = await s.autoTrimAll(onProgress: (d, t) => progress.add((d, t)));
    expect(r.trimmed, 1);
    expect(r.checked, 3);
    expect(a.edit.keep, const [TimeRange(3, 50)]);
    expect(b.edit.keep, isEmpty);
    expect(c.edit.keep, isEmpty);
    expect(progress.first, (0, 3));
    expect(progress.last, (3, 3));
    expect(s.autoTrimRunning, isFalse);
    expect(s.canUndoAutoTrimAll, isTrue);
  });

  test('이미 자른 것과 겹치는 곳만 남기고, 다른 편집 값은 그대로', () async {
    final a = add('a', 100, (t) => t <= 10 ? 'd' : (t >= 81 ? 's' : 'm'));
    final before = ClipEdit(
      keep: const [TimeRange(0, 30), TimeRange(40, 90)],
      volume: VolumeLevel.mute,
    );
    s.setClipEdit(a.id, before);
    final r = await s.autoTrimAll();
    expect(r.trimmed, 1);
    expect(a.edit.keep, const [TimeRange(10, 30), TimeRange(40, 80)]);
    expect(a.edit.volume, VolumeLevel.mute);

    s.undoAutoTrimAll();
    expect(a.edit, before);
    expect(s.canUndoAutoTrimAll, isFalse);
  });

  test('이미 다 뺀 곳이면 바뀐 것으로 세지 않는다', () async {
    final a = add('a', 60, (t) => t <= 3 ? 'd' : 'm');
    s.setClipEdit(a.id, const ClipEdit(keep: [TimeRange(10, 50)]));
    final r = await s.autoTrimAll();
    expect(r, (trimmed: 0, checked: 1, stopped: false));
    expect(a.edit.keep, const [TimeRange(10, 50)]);
    expect(s.canUndoAutoTrimAll, isFalse);
  });

  test('남긴 곳이 전부 앞뒤 군더더기면 손대지 않는다(다 살아나지 않게)', () async {
    final a = add('a', 60, (t) => t <= 10 ? 'd' : 'm');
    s.setClipEdit(a.id, const ClipEdit(keep: [TimeRange(2, 8)]));
    final r = await s.autoTrimAll();
    expect(r.trimmed, 0);
    expect(a.edit.keep, const [TimeRange(2, 8)]);
  });

  test('잴 수 없는 영상(길이 모름·못 읽음·캐시 없음)은 건너뛴다', () async {
    s.clips.add(ClipItem(id: 'x', spec: _spec('x', 0)));
    s.clips.add(ClipItem(id: 'y', spec: _spec('y', 50, ok: false)));
    s.clips.add(ClipItem(id: 'z', spec: _spec('z', 50))); // 캐시 없음, tools 없음
    final r = await s.autoTrimAll();
    expect(r, (trimmed: 0, checked: 0, stopped: false));
  });

  test('되돌리기: 지운 영상은 건너뛰고 남은 영상만 살린다', () async {
    final a = add('a', 60, (t) => t <= 5 ? 'd' : 'm');
    final b = add('b', 60, (t) => t >= 50 ? 's' : 'm');
    await s.autoTrimAll();
    expect(a.edit.keep, const [TimeRange(5, 60)]);
    expect(b.edit.keep, const [TimeRange(0, 49)]);

    s.removeClip(a.id);
    expect(s.canUndoAutoTrimAll, isTrue);
    s.undoAutoTrimAll();
    expect(b.edit.keep, isEmpty);
    expect(s.canUndoAutoTrimAll, isFalse);

    s.removeClip(b.id);
    expect(s.canUndoAutoTrimAll, isFalse);
  });

  test('바뀐 것이 없으면 지난번 되돌리기를 그대로 둔다', () async {
    final a = add('a', 60, (t) => t <= 5 ? 'd' : 'm');
    await s.autoTrimAll();
    expect(a.edit.keep, const [TimeRange(5, 60)]);
    final r = await s.autoTrimAll();
    expect(r.trimmed, 0);
    expect(s.canUndoAutoTrimAll, isTrue);
    s.undoAutoTrimAll();
    expect(a.edit.keep, isEmpty);
  });

  test('도는 동안 autoTrimRunning 이 켜지고 알린다', () async {
    add('a', 60, (t) => t <= 5 ? 'd' : 'm');
    final seen = <bool>[];
    s.addListener(() => seen.add(s.autoTrimRunning));
    final f = s.autoTrimAll();
    expect(s.autoTrimRunning, isTrue);
    // 도는 중에 또 부르면 바로 돌아온다.
    expect(await s.autoTrimAll(), (trimmed: 0, checked: 0, stopped: false));
    await f;
    expect(seen.first, isTrue);
    expect(seen.last, isFalse);
  });
}
