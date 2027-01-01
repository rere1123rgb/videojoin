import '../../engine/auto_trim.dart';
import '../../engine/models.dart';
import '../../engine/still_finder.dart';
import '../../state/app_state.dart';
import '../format.dart';
import 'editor_controller.dart';

/// 구간 고르기와 자르기 동작. 컨트롤러가 너무 길어져 따로 뒀다(같은 객체의
/// 일부로 쓴다 — `editor_controller.dart` 가 이 파일을 다시 내보낸다).
extension ClipEditorCutActions on ClipEditorController {
  // --- 구간 고르기 ---

  bool get _dragWasPlaying =>
      ClipEditorController.dragWasPlaying[this] ?? false;
  set _dragWasPlaying(bool v) => ClipEditorController.dragWasPlaying[this] = v;

  void clearSelection() {
    selA = selB = null;
    refresh();
  }

  void beginDrag(double t) {
    // 끄는 동안은 잠깐 멈춘다. [구간을 고를 때 재생 멈추기] 가 꺼져 있으면
    // 손을 뗄 때 고른 구간 처음부터 이어서 튼다.
    _dragWasPlaying = playing;
    stop();
    dragStart = t;
    selA = t;
    selB = t;
    pos = t;
    refresh();
    requestFrame();
  }

  void updateDrag(double t) {
    selB = t;
    pos = t.clamp(0.0, dur <= 0.05 ? 0.0 : dur - 0.05);
    refresh();
    requestFrame();
  }

  void endDrag() {
    dragStart = null;
    if (sel == null) selA = selB = null;
    refresh();
    final s = sel;
    if (_dragWasPlaying && !state.stopOnMark) {
      playFrom(s?.lo ?? pos);
    }
    _dragWasPlaying = false;
  }

  /// 띠를 한 번 눌렀을 때. 뺀 구간을 누르면 그 구간이 통째로 골라져서
  /// 바로 [고른 구간 다시 넣기] 를 누를 수 있다. 그 밖에는 그 자리로 이동한다.
  void tapStrip(double t) {
    final p = pieces.pieces[pieces.indexAt(t)];
    if (!p.keep) {
      // 뺀 구간을 누르면 멈추고 그 구간을 통째로 고른다. 재생 중이어도 다음
      // 남은 구간으로 건너뛰어 엉뚱한 곳이 나오지 않게 멈춘다.
      stop();
      selA = p.start;
      selB = p.end;
      pos = t.clamp(0.0, dur <= 0.05 ? 0.0 : dur - 0.05);
      refresh();
      requestFrame(immediate: true);
      return;
    }
    // 남는 곳을 누르면 자리만 옮긴다(재생 중이면 거기서 이어서 튼다). 고르던
    // 구간은 지우지 않는다 — [여기를 구간 시작으로]를 누른 뒤 띠를 눌러 끝 자리로
    // 가는 게 자연스러운 순서다.
    seek(t, immediate: true);
  }

  /// 지금 자리를 고를 구간의 시작으로. 긴 영상에서는 끌기보다 정확하다
  /// (0.1초 단위로 맞춘 뒤 누름). 프리미어의 I 키와 같다.
  void setStopOnMark(bool v) {
    state.setStopOnMark(v);
    refresh();
  }

  void markIn() {
    // 기본은 재생을 멈추지 않는다(프리미어처럼 보면서 I·O 를 찍는다).
    // 사용자가 [구간을 고를 때 재생 멈추기]를 켰으면 멈춘다.
    if (state.stopOnMark) stop();
    selA = pos;
    final b = selB;
    if (b != null && b <= pos) selB = null;
    refresh();
  }

  /// 지금 자리를 고를 구간의 끝으로(O 키).
  void markOut() {
    if (state.stopOnMark) stop();
    final a = selA;
    if (a == null) {
      showHint('먼저 [여기를 구간 시작으로]를 누르세요.');
      return;
    }
    // 끝을 시작보다 앞에 찍어도 받아 준다(둘을 바꿔 쓴다).
    if ((pos - a).abs() < kMinRangeSec) {
      showHint('구간 끝은 시작에서 0.5초 이상 떨어져야 합니다. 조금 더 옮긴 뒤 누르세요.');
      return;
    }
    if (pos < a) {
      selB = a;
      selA = pos;
    } else {
      selB = pos;
    }
    refresh();
  }

  /// 고른 구간을 빼거나([keep] false) 다시 넣는다.
  void applySelection(bool keep) {
    final s = sel;
    if (s == null) {
      showHint('먼저 아래 타임라인을 마우스로 끌어서 구간을 선택하세요.');
      return;
    }
    stop();
    final next = pieces.copy()..setRange(s.lo, s.hi, keep);
    if (!next.pieces.any((p) => p.keep)) {
      showHint('전부 빼면 남는 것이 없습니다.');
      return;
    }
    remember();
    pieces = next;
    selA = selB = null;
    refresh();
    if (!keep) {
      showHint(
        '${formatClock(s.lo)} ~ ${formatClock(s.hi)} 구간을 뺐습니다. '
        '잘못 뺐으면 [되돌리기].',
      );
    }
  }

  /// 고른 구간만 남기고 앞뒤를 뺀다. 고른 구간 안에서 이미 뺀 곳은 그대로 둔다.
  void keepOnlySelection() {
    final s = sel;
    if (s == null) {
      showHint('먼저 아래 타임라인을 마우스로 끌어서 구간을 선택하세요.');
      return;
    }
    stop();
    final next = pieces.copy()
      ..setRange(0, s.lo, false)
      ..setRange(s.hi, dur, false)
      ..mergeSame();
    if (!next.pieces.any((p) => p.keep)) {
      showHint('선택한 구간은 이미 다 뺀 곳이라 남는 것이 없습니다.');
      return;
    }
    remember();
    pieces = next;
    selA = selB = null;
    pos = s.lo;
    refresh();
    requestFrame(immediate: true);
    showHint(
      '${formatClock(s.lo)} ~ ${formatClock(s.hi)} 만 남겼습니다. '
      '잘못했으면 [되돌리기].',
    );
  }

  // --- 멈춘 장면 찾기 ---

  /// 찾은 멈춘 장면(지금 고른 길이 기준). 아직 안 찾았으면 빈 목록.
  List<StillSpan> get stillSpans {
    final s = stillSamples;
    if (s == null) return const [];
    return StillFinder.spansFrom(s, minSec: stillMinSec, duration: dur);
  }

  /// 이미 다 뺀 구간인가.
  bool stillRemoved(StillSpan s) {
    for (final p in pieces.pieces) {
      final lo = p.start > s.start ? p.start : s.start;
      final hi = p.end < s.end ? p.end : s.end;
      if (p.keep && hi - lo > 0.3) return false;
    }
    return true;
  }

  /// [again] 이면 지난번 결과를 버리고 다시 잰다(편집한 뒤 다시 보고 싶을 때).
  Future<void> findStills({bool again = false}) async {
    if (stillSearching || dur <= 0) return;
    stillUnchecked.clear();
    if (again) ClipEditorController.stillCache.remove(stillKey);
    final cached = ClipEditorController.stillCache[stillKey];
    if (cached != null) {
      stillSamples = cached;
      refresh();
      return;
    }
    stillSearching = true;
    stillProgress = 0;
    refresh();
    final samples = await StillFinder(grabber.tools).measure(
      spec,
      onProgress: (v) {
        stillProgress = v;
        refresh();
      },
      cancelled: () => disposed,
      fresh: again,
    );
    if (disposed) return;
    stillSearching = false;
    stillSamples = samples;
    ClipEditorController.stillCache[stillKey] = samples;
    refresh();
  }

  /// 목록을 닫고 처음 모습(버튼)으로. 고른 구간·체크도 푼다. 이미 뺀 것은 그대로.
  /// 잰 값은 캐시에 남아 다시 찾으면 바로 나온다.
  void closeStills() {
    stillSamples = null;
    stillUnchecked.clear();
    selA = selB = null;
    refresh();
  }

  void setStillMinSec(double v) {
    if (v < 1) return;
    stillMinSec = v;
    refresh();
  }

  bool stillChecked(StillSpan s) => !stillUnchecked.contains(s.start);

  void toggleStill(StillSpan s) {
    if (!stillUnchecked.remove(s.start)) stillUnchecked.add(s.start);
    refresh();
  }

  /// 체크된(아직 안 뺀) 구간.
  List<StillSpan> get stillCheckedLeft => [
    for (final s in stillSpans)
      if (stillChecked(s) && !stillRemoved(s)) s,
  ];

  /// 그 구간 처음으로 가서 틀어 본다(확인용). 구간은 골라 둔다.
  void previewStill(StillSpan s) {
    selectStill(s);
    playFrom(s.start);
  }

  /// 그 구간을 골라 두고 처음으로 옮긴다(재생해서 확인한 뒤 빼면 된다).
  void selectStill(StillSpan s) {
    stop();
    selA = s.start;
    selB = s.end;
    pos = s.start;
    refresh();
    requestFrame(immediate: true);
  }

  void removeStill(StillSpan s) => removeStills([s]);

  void removeStills(List<StillSpan> list) {
    final todo = list.where((s) => !stillRemoved(s)).toList();
    if (todo.isEmpty) return;
    stop();
    final next = pieces.copy();
    for (final s in todo) {
      next.setRange(s.start, s.end, false);
    }
    next.mergeSame();
    if (!next.pieces.any((p) => p.keep)) {
      showHint('전부 빼면 남는 것이 없습니다.');
      return;
    }
    remember();
    pieces = next;
    selA = selB = null;
    refresh();
    showHint(
      todo.length == 1
          ? '${formatClock(todo.first.start)} ~ ${formatClock(todo.first.end)} '
                '멈춘 장면을 뺐습니다. 잘못했으면 [되돌리기].'
          : '멈춘 장면 ${todo.length}곳을 뺐습니다. 잘못했으면 [되돌리기].',
    );
  }

  // --- 처음·끝 자동 다듬기 ---

  /// 맨 앞·맨 끝의 까만 화면·멈춘 화면을 뺀다(engine/auto_trim.dart).
  /// 잰 값은 멈춘 장면 찾기와 같은 캐시를 쓴다.
  Future<void> autoTrimEnds() async {
    if (autoTrimming || stillSearching || dur <= 0) return;
    var samples = ClipEditorController.stillCache[stillKey];
    if (samples == null) {
      autoTrimming = true;
      autoTrimProgress = 0;
      refresh();
      try {
        samples = await StillFinder(grabber.tools).measure(
          spec,
          onProgress: (v) {
            autoTrimProgress = v;
            refresh();
          },
          cancelled: () => disposed,
        );
      } on Object {
        samples = const [];
      }
      if (disposed) return;
      autoTrimming = false;
      if (samples.isNotEmpty) {
        ClipEditorController.stillCache[stillKey] = samples;
      }
      refresh();
    }
    if (samples.isEmpty) {
      showHint('영상을 살펴보지 못했습니다.');
      return;
    }
    // 편집이 끝난 결과(지금 남긴 구간)의 앞뒤를 다듬는다. 이미 뺀 곳은 보지 않는다.
    final kept = [
      for (final p in pieces.pieces)
        if (p.keep) TimeRange(p.start, p.end),
    ];
    final cuts = autoTrimEdited(samples, kept);
    if (cuts == null) {
      showHint('앞뒤에 뺄 곳(검은 화면·멈춘 화면)이 없습니다.');
      return;
    }
    // 결과물 기준으로 앞뒤에서 몇 초가 빠지는지.
    double keptIn(double lo, double hi) => kept.fold<double>(0, (sum, r) {
      final a = r.start > lo ? r.start : lo;
      final b = r.end < hi ? r.end : hi;
      return b > a ? sum + b - a : sum;
    });
    final front = keptIn(0, cuts.keepFrom);
    final back = keptIn(cuts.keepTo, dur);
    final next = pieces.copy();
    if (cuts.keepFrom > 0) next.setRange(0, cuts.keepFrom, false);
    if (cuts.keepTo < dur) next.setRange(cuts.keepTo, dur, false);
    next.mergeSame();
    if (!next.pieces.any((p) => p.keep)) {
      showHint('전부 빼면 남는 것이 없습니다.');
      return;
    }
    if (_sameKeep(next.toKeep(), pieces.toKeep())) {
      showHint('앞뒤의 검은 화면·멈춘 화면은 이미 뺐습니다.');
      return;
    }
    stop();
    remember();
    pieces = next;
    selA = selB = null;
    refresh();
    final parts = [
      if (front >= 0.05) '앞 ${formatClock(front)}',
      if (back >= 0.05) '뒤 ${formatClock(back)}',
    ];
    showHint('${parts.join(' · ')} 를 뺐습니다. 잘못했으면 [되돌리기].');
  }

  static bool _sameKeep(List<TimeRange> a, List<TimeRange> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if ((a[i].start - b[i].start).abs() > 0.01 ||
          (a[i].end - b[i].end).abs() > 0.01) {
        return false;
      }
    }
    return true;
  }

  void startHere() {
    if (pos < kMinRangeSec) {
      showHint('맨 앞입니다. 쓰기 시작할 곳으로 옮긴 뒤 누르세요.');
      return;
    }
    stop();
    remember();
    pieces.startHere(pos);
    pieces.mergeSame();
    selA = selB = null;
    refresh();
    showHint('${formatClock(pos)} 앞부분을 뺐습니다.');
  }

  void endHere() {
    if (dur - pos < kMinRangeSec) {
      showHint('맨 끝입니다. 끝낼 곳으로 옮긴 뒤 누르세요.');
      return;
    }
    stop();
    remember();
    pieces.endHere(pos);
    pieces.mergeSame();
    selA = selB = null;
    refresh();
    showHint('${formatClock(pos)} 뒷부분을 뺐습니다.');
  }
}
