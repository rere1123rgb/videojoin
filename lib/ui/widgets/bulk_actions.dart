import 'dart:async';

import 'package:flutter/material.dart';

import '../../engine/models.dart';
import '../../engine/still_finder.dart';
import '../../engine/suspend.dart';
import '../../state/app_state.dart';
import '../editor/editor_controller.dart';
import '../editor/parts/editor_buttons.dart';
import '../format.dart';
import '../theme.dart';
import 'clip_editor.dart';
import 'common.dart';

/// 영상 한 개의 멈춘 장면을 [samples] 에서 뽑는다. 편집 창의 `stillSpans` 와 같은 방식.
/// [kept] 를 주면 편집 결과 기준: 이미 뺀 장면은 빼고(편집 창의 '뺐음'과 같은
/// 기준), 길이는 남긴 부분만 센다.
List<StillSpan> bulkStillSpans(
  List<StillSample> samples,
  double duration, {
  double minSec = 30,
  List<TimeRange>? kept,
}) {
  final all = StillFinder.spansFrom(
    samples,
    minSec: minSec,
    duration: duration,
  );
  if (kept == null) return all;
  return [
    for (final sp in all)
      if (keptPart(sp, kept) > 0.3) sp,
  ];
}

/// 멈춘 장면 중 남긴 구간에 들어 있는 길이.
double keptPart(StillSpan sp, List<TimeRange> kept) =>
    kept.fold<double>(0, (sum, r) {
      final a = r.start > sp.start ? r.start : sp.start;
      final b = r.end < sp.end ? r.end : sp.end;
      return b > a ? sum + b - a : sum;
    });

/// 목록 위의 "모든 영상에서:" 줄. 멈춘 장면 찾기와 처음·끝 자동 다듬기.
class BulkActionsRow extends StatefulWidget {
  final AppState state;

  const BulkActionsRow({super.key, required this.state});

  @override
  State<BulkActionsRow> createState() => _BulkActionsRowState();
}

class _BulkActionsRowState extends State<BulkActionsRow> {
  static const _purple = Color(0xFF8E24AA);

  /// 지금 하는 일의 진행 글. null 이면 쉬는 중.
  String? _busy;

  AppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    state.addListener(_changed);
  }

  @override
  void dispose() {
    state.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  bool get _locked => _busy != null || state.autoTrimRunning;

  /// 멈춘 장면 찾기를 멈춰야 하는지([중지] 또는 찾던 영상이 목록에서 빠짐).
  bool _stillStop = false;

  void _say(
    String text, {
    Color? color,
    int seconds = 5,
    SnackBarAction? action,
  }) {
    if (!mounted) return;
    final d = Dim.of(context);
    final m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(
        content: Text(text, style: TextStyle(fontSize: d.px(17))),
        backgroundColor: color ?? AppColors.success,
        duration: Duration(seconds: seconds),
        action: action,
      ),
    );
  }

  Future<void> _findStills() async {
    final tools = state.tools;
    if (tools == null || _locked) return;
    final clips = state.clips.where((c) => c.spec.ok).toList();
    if (clips.isEmpty) return;
    final finder = StillFinder(tools);
    // 같은 파일이 두 번 들어 있어도 한 번만 잰다.
    final todo = <String, ClipItem>{};
    for (final c in clips) {
      final k = StillFinder.keyOf(c.spec);
      if (!StillFinder.cache.containsKey(k)) todo.putIfAbsent(k, () => c);
    }
    final total = todo.length;
    var done = 0;
    void show() {
      if (mounted && !_stillStop) {
        setState(() => _busy = '멈춘 장면 찾는 중 $done/$total');
      }
    }

    // 찾던 영상이 목록에서 빠지면 멈춘다.
    final ids = {for (final c in clips) c.id};
    void watch() {
      final left = {for (final c in state.clips) c.id};
      if (!left.containsAll(ids)) _stillStop = true;
    }

    bool stop() => !mounted || _stillStop;
    _stillStop = false;
    state.addListener(watch);
    setState(() => _busy = '멈춘 장면 찾는 중 0/$total');
    var failed = false;
    try {
      if (total > 0) {
        final queue = todo.entries.toList();
        Future<void> worker() async {
          while (!stop() && queue.isNotEmpty) {
            final e = queue.removeLast();
            final samples = await finder.measure(e.value.spec, cancelled: stop);
            // 못 쟀으면(빈 목록) 남기지 않는다: 다음에 다시 잰다.
            if (samples.length >= 2) StillFinder.cache[e.key] = samples;
            done++;
            show();
          }
        }

        await EncodePriority.whileBusy(
          () => Future.wait([for (var i = 0; i < 3; i++) worker()]),
        );
      }
    } on Object {
      failed = true;
    } finally {
      state.removeListener(watch);
      if (mounted) setState(() => _busy = null);
    }
    if (!mounted) return;
    if (failed) {
      _say('멈춘 장면을 찾지 못했습니다', color: AppColors.danger);
      return;
    }
    if (_stillStop) {
      _say('멈춘 장면 찾기를 멈췄습니다', color: AppColors.text);
      return;
    }
    final picked = await showStillResults(context, state);
    if (picked != null && mounted) {
      await showClipEditor(context, state, picked);
    }
  }

  void _stop() {
    if (state.autoTrimRunning) state.cancelAutoTrimAll();
    if (_busy != null) setState(() => _stillStop = true);
  }

  Future<void> _autoTrim() async {
    if (_locked) return;
    setState(() => _busy = '처음·끝 살펴보는 중');
    ({int trimmed, int checked, bool stopped}) r;
    try {
      r = await state.autoTrimAll(
        onProgress: (done, total) {
          if (mounted) {
            setState(() => _busy = '처음·끝 살펴보는 중 $done/$total');
          }
        },
      );
    } on Object {
      _say('처음·끝을 살펴보지 못했습니다', color: AppColors.danger);
      return;
    } finally {
      if (mounted) setState(() => _busy = null);
    }
    final undo = SnackBarAction(
      label: '되돌리기',
      textColor: Colors.white,
      onPressed: () {
        if (state.canUndoAutoTrimAll) state.undoAutoTrimAll();
      },
    );
    if (r.stopped) {
      _say(
        r.trimmed > 0
            ? '처음·끝 자동 다듬기를 멈췄습니다 (그때까지 영상 ${r.trimmed}개 다듬음)'
            : '처음·끝 자동 다듬기를 멈췄습니다',
        color: AppColors.text,
        seconds: r.trimmed > 0 ? 10 : 5,
        action: r.trimmed > 0 ? undo : null,
      );
      return;
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final d = Dim.of(context);
    TextStyle st() => TextStyle(fontSize: d.px(17));
    messenger.hideCurrentSnackBar();
    if (r.trimmed > 0) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('영상 ${r.trimmed}개의 앞뒤를 다듬었습니다', style: st()),
          backgroundColor: AppColors.success,
          duration: const Duration(seconds: 10),
          action: SnackBarAction(
            label: '되돌리기',
            textColor: Colors.white,
            onPressed: () {
              if (state.canUndoAutoTrimAll) state.undoAutoTrimAll();
            },
          ),
        ),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(
          content: Text('앞뒤에 뺄 곳이 없습니다', style: st()),
          backgroundColor: AppColors.success,
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    if (state.clips.isEmpty) return const SizedBox.shrink();
    final busy = _busy ?? (state.autoTrimRunning ? '처음·끝 살펴보는 중' : null);
    return Wrap(
      spacing: d.px(10),
      runSpacing: d.px(10),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          '모든 영상에서: ',
          style: TextStyle(fontSize: d.px(16), color: AppColors.textSub),
        ),
        OutlineButton(
          label: '멈춘 장면 찾기',
          icon: Icons.pause_presentation,
          iconColor: _purple,
          compact: true,
          onPressed: _locked ? null : _findStills,
          help: HelpTexts.stillsAll,
        ),
        // 찾는 기준 길이. 편집 창과 같은 고르기.
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '찾는 기준:',
              style: TextStyle(fontSize: d.px(16), color: AppColors.textSub),
            ),
            for (final m in ClipEditorController.stillMinChoices) ...[
              SizedBox(width: d.px(6)),
              Pill(
                key: ValueKey('bulk-still-min-${m.round()}'),
                label: '${formatStep(m)} 이상',
                selected: state.stillMinSec == m,
                onTap: _locked ? null : () => state.setStillMinSec(m),
              ),
            ],
          ],
        ),
        // 멈춘 장면 묶음과 처음·끝 다듬기 사이 구분선.
        Container(
          width: 1.5,
          height: d.px(32),
          margin: EdgeInsets.symmetric(horizontal: d.px(6)),
          color: AppColors.border,
        ),
        OutlineButton(
          label: '처음·끝 자동 다듬기',
          icon: Icons.auto_fix_high,
          onPressed: _locked ? null : _autoTrim,
          help: HelpTexts.autoTrimAll,
        ),
        if (busy != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: d.px(20),
                height: d.px(20),
                child: const CircularProgressIndicator(strokeWidth: 2.5),
              ),
              SizedBox(width: d.px(10)),
              Text(
                busy,
                style: TextStyle(fontSize: d.px(16), color: AppColors.textSub),
              ),
              SizedBox(width: d.px(10)),
              OutlineButton(
                key: const ValueKey('bulk-stop'),
                label: '중지',
                icon: Icons.stop,
                color: AppColors.danger,
                onPressed: _stillStop ? null : _stop,
              ),
            ],
          ),
      ],
    );
  }
}

/// 멈춘 장면을 영상별로 보여 주는 창. [열기] 를 누른 영상을 돌려준다.
Future<ClipItem?> showStillResults(BuildContext context, AppState state) {
  final scale = Dim.of(context).scale;
  return showDialog<ClipItem>(
    context: context,
    builder: (ctx) => UiScale(
      factor: scale,
      child: StillResultsDialog(state: state),
    ),
  );
}

class StillResultsDialog extends StatelessWidget {
  final AppState state;

  const StillResultsDialog({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final rows = <Widget>[];
    var found = 0;
    var failed = 0;
    for (var i = 0; i < state.clips.length; i++) {
      final c = state.clips[i];
      if (!c.spec.ok) continue;
      final samples = StillFinder.cache[StillFinder.keyOf(c.spec)];
      final spans = samples == null
          ? const <StillSpan>[]
          : bulkStillSpans(
              samples,
              c.spec.durationSec,
              minSec: state.stillMinSec,
              kept: c.ranges,
            );
      if (spans.isNotEmpty) found++;
      if (samples == null) failed++;
      final sum = spans.fold<double>(0, (s, e) => s + keptPart(e, c.ranges));
      final label = samples == null
          ? '확인하지 못했습니다'
          : spans.isEmpty
          ? '없음'
          : '멈춘 장면 ${spans.length}곳 (합계 ${formatClock(sum)})';
      rows.add(
        Padding(
          padding: EdgeInsets.only(bottom: d.px(8)),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: d.px(14),
              vertical: d.px(8),
            ),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(d.px(10)),
              border: Border.all(color: AppColors.border, width: 1.5),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: d.px(34),
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                      fontSize: d.px(18),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.spec.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: d.px(17)),
                      ),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: d.px(16),
                          fontWeight: spans.isEmpty
                              ? FontWeight.w400
                              : FontWeight.w700,
                          color: spans.isEmpty
                              ? AppColors.textSub
                              : const Color(0xFF8E24AA),
                        ),
                      ),
                    ],
                  ),
                ),
                if (spans.isNotEmpty) ...[
                  SizedBox(width: d.px(10)),
                  OutlineButton(
                    label: '열기',
                    onPressed: () => Navigator.pop(context, c),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    return AlertDialog(
      scrollable: true,
      title: Text(
        found == 0 && failed == 0 ? '멈춘 장면이 없습니다' : '멈춘 장면 찾기 결과',
        style: TextStyle(fontSize: d.px(22), fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: d.px(620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('닫기', style: TextStyle(fontSize: d.px(17))),
        ),
      ],
    );
  }
}
