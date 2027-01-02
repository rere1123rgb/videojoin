part of 'app_state.dart';

// 확장 메서드 안에서 notifyListeners 를 부르는 건 의도된 것이다. 이 파일들은
// AppState 의 한 부분일 뿐이라 알림 시점과 순서가 원래와 같다.
// ignore_for_file: invalid_use_of_protected_member

/// 목록의 모든 영상에 처음·끝 자동 다듬기(까만 화면·멈춘 화면 빼기).
/// 판단은 engine/auto_trim.dart, 재는 것은 [StillFinder](편집 창과 캐시 공용).
extension AppStateAutoTrim on AppState {
  /// 한 번에 재는 영상 수.
  static const int _parallel = 3;

  /// 모든 영상의 앞뒤를 다듬는다. 이미 자른 곳은 그대로 두고(겹치는 곳만 남김)
  /// 바뀐 영상 수와 살펴본 영상 수를 돌려준다.
  ///
  /// [cancelAutoTrimAll] 을 부르거나, 살펴볼 영상이 목록에서 빠지면 멈춘다
  /// (`stopped`). 그때까지 다듬은 것은 남고 [undoAutoTrimAll] 로 되돌릴 수 있다.
  Future<({int trimmed, int checked, bool stopped})> autoTrimAll({
    void Function(int done, int total)? onProgress,
  }) async {
    if (autoTrimRunning) return (trimmed: 0, checked: 0, stopped: false);
    final targets = [
      for (final c in clips)
        if (c.spec.ok && c.spec.durationSec > 0) c,
    ];
    if (targets.isEmpty) return (trimmed: 0, checked: 0, stopped: false);

    autoTrimRunning = true;
    _autoTrimStop = false;
    notifyListeners();
    final undo = <String, ClipEdit>{};
    var checked = 0;
    // 살펴볼 영상이 목록에서 빠지면 멈춘다.
    final ids = {for (final c in targets) c.id};
    void watch() {
      final left = {for (final c in clips) c.id};
      if (!left.containsAll(ids)) _autoTrimStop = true;
    }

    addListener(watch);
    bool stop() => _disposed || _autoTrimStop;
    try {
      var done = 0;
      var next = 0;
      onProgress?.call(0, targets.length);

      Future<void> worker() async {
        while (next < targets.length && !stop()) {
          final clip = targets[next++];
          final samples = await _autoTrimSamples(clip.spec, stop);
          done++;
          if (stop()) return;
          onProgress?.call(done, targets.length);
          if (samples == null) continue;
          checked++;
          // 재는 동안 지워졌거나 손봤을 수 있으니 지금 것을 다시 읽는다.
          final now = clips.where((c) => c.id == clip.id).firstOrNull;
          if (now == null) continue;
          // 편집이 끝난 결과(남긴 구간)의 앞뒤를 다듬는다. 이미 뺀 곳은 보지 않는다.
          final cuts = autoTrimEdited(samples, now.ranges);
          if (cuts == null) continue;
          final before = now.edit;
          final keep = _autoTrimKeep(
            now.ranges,
            cuts.keepFrom,
            cuts.keepTo,
            now.spec.durationSec,
          );
          // 남는 것이 없으면(이미 남긴 곳이 전부 앞뒤 군더더기) 손대지 않는다.
          // 빈 목록은 "자르지 않음"이라 오히려 다 살아난다.
          if (keep.isEmpty) continue;
          setClipEdit(now.id, before.copyWith(keep: keep));
          if (now.edit != before) undo[now.id] = before;
        }
      }

      await EncodePriority.whileBusy(
        () => Future.wait([
          for (var i = 0; i < _parallel && i < targets.length; i++) worker(),
        ]),
      );
    } finally {
      removeListener(watch);
      // 아무것도 안 바뀌었으면 지난번 되돌리기는 그대로 둔다.
      if (undo.isNotEmpty) _autoTrimUndo = undo;
      autoTrimRunning = false;
      if (!_disposed) notifyListeners();
    }
    return (trimmed: undo.length, checked: checked, stopped: _autoTrimStop);
  }

  /// 하고 있는 처음·끝 자동 다듬기를 멈춘다(재던 ffmpeg 도 끈다).
  void cancelAutoTrimAll() {
    if (autoTrimRunning) _autoTrimStop = true;
  }

  /// 지난번 자동 다듬기를 되돌릴 수 있는가(바뀐 영상이 아직 목록에 있을 때).
  bool get canUndoAutoTrimAll =>
      !autoTrimRunning && clips.any((c) => _autoTrimUndo.containsKey(c.id));

  /// 지난번 자동 다듬기로 바뀐 영상의 편집을 그 전으로 되돌린다.
  void undoAutoTrimAll() {
    if (autoTrimRunning) return;
    final undo = _autoTrimUndo;
    _autoTrimUndo = const {};
    for (final c in clips) {
      final e = undo[c.id];
      if (e != null) c.edit = AppState._fitEdit(e, c.spec);
    }
    _recomputePlan();
    notifyListeners();
  }

  /// 잰 값. 캐시에 있으면 그것을, 없으면 ffmpeg 로 재서 캐시에 넣는다.
  /// 잴 수 없으면 null.
  Future<List<StillSample>?> _autoTrimSamples(
    VideoSpec spec,
    bool Function() stop,
  ) async {
    final key = StillFinder.keyOf(spec);
    final cached = StillFinder.cache[key];
    if (cached != null) return cached;
    final t = tools;
    if (t == null) return null;
    try {
      final s = await StillFinder(t).measure(spec, cancelled: stop);
      if (s.isEmpty) return null;
      StillFinder.cache[key] = s;
      return s;
    } on Object {
      return null;
    }
  }

  /// 지금 남긴 구간들과 [lo]~[hi] 의 겹치는 곳.
  static List<TimeRange> _autoTrimKeep(
    List<TimeRange> ranges,
    double lo,
    double hi,
    double duration,
  ) {
    return normalizeRanges([
      for (final r in ranges)
        TimeRange(r.start > lo ? r.start : lo, r.end < hi ? r.end : hi),
    ], duration: duration);
  }
}
