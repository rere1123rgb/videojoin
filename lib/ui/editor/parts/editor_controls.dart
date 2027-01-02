import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../engine/models.dart';
import '../../format.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../editor_controller.dart';
import 'editor_buttons.dart';
import 'seek_step_dialog.dart';

/// 이동 줄: ◀큰 ◀중간 ◀작은 [재생] 작은▶ 중간▶ 큰▶ + [넘김 단위 바꾸기].
/// 세 단위는 사용자가 바꾼다(기본 0.1초·1초·5분, Ctrl·그냥·Shift 방향키와 같다).
class EditorTransportRow extends StatelessWidget {
  final ClipEditorController c;

  const EditorTransportRow(this.c, {super.key});

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final steps = c.state.seekSteps;
    Widget step(int i, bool back) {
      final v = steps[i];
      final label = back ? '◀ ${formatStep(v)}' : '${formatStep(v)} ▶';
      return Tooltip(
        message: '${kStepKeys[i].replaceAll('← →', back ? '←' : '→')} 키',
        // 꾹 누르고 있으면 그 방향으로 빠르게 훑는다(누를수록 빨라짐).
        child: GestureDetector(
          onLongPressStart: (_) => c.startHold(back ? -1 : 1),
          onLongPressEnd: (_) => c.endHold(),
          onLongPressCancel: c.endHold,
          child: SmallButton(
            label: label,
            onTap: () => c.seek(c.pos + (back ? -v : v), immediate: true),
          ),
        ),
      );
    }

    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: d.px(6),
      runSpacing: d.px(6),
      children: [
        step(2, true),
        step(1, true),
        step(0, true),
        SizedBox(width: d.px(4)),
        Tooltip(
          message: '스페이스 바',
          child: SizedBox(
            width: d.px(170),
            child: PlayButton(playing: c.playing, onTap: c.togglePlay),
          ),
        ),
        SizedBox(width: d.px(4)),
        step(0, false),
        step(1, false),
        step(2, false),
        Tooltip(
          message: '◀ ▶ 버튼과 방향키가 이동하는 길이를 바꿉니다',
          // 설정이라 넘기는 버튼과 다르게 테두리·톱니바퀴로 구분한다.
          child: OutlineButton(
            label: '이동 간격 설정',
            icon: Icons.settings,
            color: AppColors.textSub,
            onPressed: () async {
              await showSeekStepDialog(context, c.state);
              c.refresh();
            },
          ),
        ),
        // 빨리 보기. 한 묶음이라 좁으면 통째로 다음 줄로 내려간다.
        Padding(
          padding: EdgeInsets.only(left: d.px(14)),
          child: Tooltip(
            message:
                '미리 볼 때만 빨라집니다. 만들어지는 영상은 그대로입니다.\n'
                '단축키: C 빠르게 · X 느리게 · Z 1배',
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: d.px(6),
              runSpacing: d.px(6),
              children: [
                Text(
                  '미리보기 재생 속도',
                  style: TextStyle(
                    fontSize: d.px(17),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                for (final s in ClipEditorController.speeds)
                  Pill(
                    label: previewSpeedLabel(s),
                    selected: c.speed == s,
                    onTap: () => c.setSpeed(s),
                  ),
                Text(
                  '화면을 꾹 누르면 빨리 감기',
                  style: TextStyle(
                    fontSize: d.px(14),
                    color: AppColors.textSub,
                  ),
                ),
                // 재생하면서 구간을 고를 때(I·O, 장면 띠 끌기) 멈출지 사용자가 정한다.
                InkWell(
                  onTap: () => c.setStopOnMark(!c.state.stopOnMark),
                  borderRadius: BorderRadius.circular(d.px(6)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IgnorePointer(
                        child: Checkbox(
                          value: c.state.stopOnMark,
                          onChanged: (_) {},
                        ),
                      ),
                      Text(
                        '구간을 선택할 때 재생 멈추기',
                        style: TextStyle(
                          fontSize: d.px(15),
                          color: AppColors.textSub,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 1 → '1배', 1.5 → '1.5배'.
String previewSpeedLabel(double s) =>
    '${s == s.roundToDouble() ? s.toStringAsFixed(0) : s.toString()}배';

/// 자르기 줄. 두 묶음으로 읽히게 나눈다.
///  - 왼쪽: 지금 자리를 기준으로 앞/뒤를 통째로 버리는 큰 동작
///  - 오른쪽: 가운데 구간을 골라 빼는 동작(시작/끝 찍기 → 빼기 → 되돌리기)
/// 글씨가 커지면 묶음 안에서도, 묶음끼리도 줄바꿈된다.
class EditorCutRow extends StatelessWidget {
  final ClipEditorController c;

  const EditorCutRow(this.c, {super.key});

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final sel = c.sel;
    var selHasKept = false;
    var selHasRemoved = false;
    if (sel != null) {
      for (final p in c.pieces.pieces) {
        final overlap =
            (p.end < sel.hi ? p.end : sel.hi) -
            (p.start > sel.lo ? p.start : sel.lo);
        if (overlap > 0.05) {
          if (p.keep) {
            selHasKept = true;
          } else {
            selHasRemoved = true;
          }
        }
      }
    }
    final onlyRemoved = sel != null && selHasRemoved && !selHasKept;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: d.px(16),
          runSpacing: d.px(8),
          children: [
            Wrap(
              spacing: d.px(10),
              runSpacing: d.px(8),
              children: [
                ActionButton(
                  icon: Icons.first_page,
                  label: '여기부터 쓰기',
                  onTap: c.startHere,
                ),
                ActionButton(
                  icon: Icons.last_page,
                  label: '여기까지만 쓰기',
                  onTap: c.endHere,
                ),
                // 맨 앞·맨 끝의 까만 화면·멈춘 화면을 찾아 뺀다.
                ActionButton(
                  icon: Icons.auto_fix_high,
                  label: c.autoTrimming
                      ? '살펴보는 중… ${(c.autoTrimProgress * 100).round()}%'
                      : '처음·끝 자동 다듬기',
                  enabled: !c.autoTrimming && !c.stillSearching,
                  onTap: c.autoTrimEnds,
                  help: HelpTexts.autoTrimOne,
                ),
                _SelectionLine(c),
              ],
            ),
            // 구간을 지금 자리로 정확히 고르는 묶음. 옅은 바탕으로 한 덩어리로 보인다.
            Container(
              padding: EdgeInsets.all(d.px(8)),
              decoration: BoxDecoration(
                color: const Color(0xFFF4F6F9),
                borderRadius: BorderRadius.circular(d.px(14)),
              ),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: d.px(8),
                runSpacing: d.px(8),
                children: [
                  Tooltip(
                    message: '현재 위치를 선택할 구간의 시작으로 (I 키)',
                    child: SmallButton(label: '여기를 구간 시작으로', onTap: c.markIn),
                  ),
                  Tooltip(
                    message: '현재 위치를 선택할 구간의 끝으로 (O 키)',
                    child: SmallButton(label: '여기를 구간 끝으로', onTap: c.markOut),
                  ),
                  if (onlyRemoved)
                    ActionButton(
                      icon: Icons.add_circle_outline,
                      label: '선택한 구간 다시 넣기',
                      color: AppColors.success,
                      onTap: () => c.applySelection(true),
                    )
                  else
                    ActionButton(
                      icon: Icons.content_cut,
                      label: sel == null
                          ? '선택한 구간 빼기'
                          : '선택한 구간 빼기 (${formatClock(sel.hi - sel.lo)})',
                      color: AppColors.danger,
                      enabled: sel != null,
                      onTap: () => c.applySelection(false),
                    ),
                  ActionButton(
                    icon: Icons.crop,
                    label: '선택한 구간만 쓰기',
                    color: AppColors.primary,
                    enabled: sel != null && !onlyRemoved,
                    onTap: c.keepOnlySelection,
                  ),
                  Tooltip(
                    message: '방금 한 것을 취소 (Ctrl+Z)',
                    child: ActionButton(
                      icon: Icons.undo,
                      label: '되돌리기',
                      color: AppColors.text,
                      enabled: c.canUndo,
                      onTap: c.undo,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 고르는 중인 구간의 상태를 한 줄로 늘 보여 준다(잠깐 뜨는 안내만으로는 놓친다).
class _SelectionLine extends StatelessWidget {
  final ClipEditorController c;

  const _SelectionLine(this.c);

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final sel = c.sel;
    final a = c.selA;
    final marking = sel == null && a != null && c.selB == null;
    // 고른 것이 없으면 줄을 두지 않는다(설명 문구 없이 상태만).
    if (sel == null && !marking) return const SizedBox.shrink();
    final text = sel != null
        ? '선택한 구간: ${formatClock(sel.lo, precise: true)} ~ '
              '${formatClock(sel.hi, precise: true)}'
        : '구간 시작: ${formatClock(a!, precise: true)}';
    return Padding(
      padding: EdgeInsets.only(left: d.px(6)),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: d.px(10),
        runSpacing: d.px(4),
        children: [
          Text(
            text,
            style: TextStyle(fontSize: d.px(15), fontWeight: FontWeight.w600),
          ),
          SmallButton(label: '선택 취소', onTap: c.clearSelection),
        ],
      ),
    );
  }
}

/// 소리·밝기·속도·회전 줄. 구간을 골랐으면 그 구간에, 아니면 영상 전체에 건다.
class EditorAdjustRow extends StatefulWidget {
  final ClipEditorController c;

  const EditorAdjustRow(this.c, {super.key});

  /// 속도 단계. 그 밖은 직접 입력.
  static const speedChoices = [0.5, 1.0, 2.0, 4.0, 8.0, 16.0];

  @override
  State<EditorAdjustRow> createState() => _EditorAdjustRowState();
}

class _EditorAdjustRowState extends State<EditorAdjustRow> {
  final _custom = TextEditingController();
  String? _customErr;

  ClipEditorController get c => widget.c;

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  void _submitSpeed(String s) {
    final v = double.tryParse(s.trim());
    if (v == null || v < kMinSpeed || v > kMaxSpeed) {
      setState(() => _customErr = '0.25 ~ 100 사이');
      return;
    }
    setState(() => _customErr = null);
    c.setFxSpeed(v);
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    Widget label(String t) => Padding(
      padding: EdgeInsets.only(right: d.px(8)),
      child: Text(
        t,
        style: TextStyle(fontSize: d.px(17), fontWeight: FontWeight.w700),
      ),
    );

    Widget group(List<Widget> children) => Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: d.px(6),
      runSpacing: d.px(6),
      children: children,
    );

    final sel = c.sel;
    final blocked = c.fxBlocked;
    VoidCallback? on(VoidCallback f) => blocked ? null : f;
    final sub = TextStyle(fontSize: d.px(15), color: AppColors.textSub);
    final vol = c.shownVolume;
    final bri = c.shownBrightness;
    final spd = c.shownSpeed;
    final customSpeed =
        spd != null && !EditorAdjustRow.speedChoices.contains(spd);

    // 어디에 거는지. 구간을 고르면 노란 글자(띠의 고른 구간과 같은 색).
    final target = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: d.px(10),
      runSpacing: d.px(6),
      children: [
        if (sel == null)
          Text(
            '영상 전체에 적용',
            style: TextStyle(fontSize: d.px(16), color: AppColors.textSub),
          )
        else ...[
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: d.px(10),
              vertical: d.px(4),
            ),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.25),
              border: Border.all(color: Colors.amber.shade700, width: 1.5),
              borderRadius: BorderRadius.circular(d.px(6)),
            ),
            child: Text(
              '선택한 구간 ${formatClock(sel.lo)} ~ ${formatClock(sel.hi)} 에 적용',
              style: TextStyle(fontSize: d.px(16), fontWeight: FontWeight.w700),
            ),
          ),
          SmallButton(label: '선택 취소', onTap: c.clearSelection),
          if (blocked)
            Text(
              '빠진 구간이라 효과를 걸 수 없습니다',
              style: TextStyle(fontSize: d.px(15), color: AppColors.danger),
            ),
          if (c.selHasFx)
            OutlineButton(
              label: '이 구간 효과 지우기',
              icon: Icons.layers_clear_outlined,
              color: AppColors.textSub,
              onPressed: c.clearSelectionFx,
            ),
        ],
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        target,
        SizedBox(height: d.px(8)),
        Wrap(
          spacing: d.px(26),
          runSpacing: d.px(8),
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            group([
              label('소리'),
              for (final v in VolumeLevel.values)
                Pill(
                  label: v.label,
                  icon: v == VolumeLevel.mute ? Icons.volume_off : null,
                  selected: vol == v,
                  onTap: on(() => c.setVolume(v)),
                ),
            ]),
            group([
              label('밝기'),
              for (final b in BrightnessLevel.values)
                Pill(
                  label: b.label,
                  selected: bri == b,
                  onTap: on(() => c.setBrightness(b)),
                ),
            ]),
            group([
              label('영상 속도'),
              for (final v in EditorAdjustRow.speedChoices)
                Pill(
                  label: speedLabel(v),
                  selected: spd == v,
                  onTap: on(() {
                    _custom.clear();
                    setState(() => _customErr = null);
                    c.setFxSpeed(v);
                  }),
                ),
              // '직접 [  ] 배' 는 한 묶음으로 같이 줄바꿈된다.
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('직접', style: sub),
                  SizedBox(width: d.px(6)),
                  SizedBox(
                    width: d.px(110),
                    child: TextField(
                      controller: _custom,
                      enabled: !blocked,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                      ],
                      style: TextStyle(fontSize: d.px(16)),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '예: 30',
                        hintStyle: TextStyle(
                          fontSize: d.px(16),
                          color: AppColors.textFaint,
                        ),
                        errorText: _customErr,
                      ),
                      onSubmitted: _submitSpeed,
                    ),
                  ),
                  SizedBox(width: d.px(6)),
                  Text('배', style: sub),
                  SizedBox(width: d.px(6)),
                  SmallButton(
                    label: '바꾸기',
                    onTap: blocked ? null : () => _submitSpeed(_custom.text),
                  ),
                  if (customSpeed) ...[
                    SizedBox(width: d.px(8)),
                    Text(
                      '지금: ${speedLabel(spd)}',
                      style: TextStyle(
                        fontSize: d.px(15),
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ],
              ),
            ]),
            group([
              label('회전'),
              Pill(
                label: '왼쪽',
                icon: Icons.rotate_90_degrees_ccw,
                selected: false,
                onTap: on(() => c.rotateBy(270)),
              ),
              Pill(
                label: '오른쪽',
                icon: Icons.rotate_90_degrees_cw,
                selected: false,
                onTap: on(() => c.rotateBy(90)),
              ),
            ]),
          ],
        ),
      ],
    );
  }
}

/// 멈춘 장면 찾기: 자전거가 서 있거나 카메라를 켜 둔 채 자리를 비운 곳을 찾아
/// 보여주고, 체크한 곳을 한 번에 뺀다(찾으면 모두 체크된 상태).
class EditorStillPanel extends StatefulWidget {
  final ClipEditorController c;

  const EditorStillPanel(this.c, {super.key});

  @override
  State<EditorStillPanel> createState() => _EditorStillPanelState();
}

class _EditorStillPanelState extends State<EditorStillPanel> {
  final _custom = TextEditingController();
  String? _customErr;

  ClipEditorController get c => widget.c;

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  void _typed(String s) {
    final v = double.tryParse(s.trim());
    setState(() {
      if (s.trim().isEmpty) {
        _customErr = null;
        c.setStillMinSec(60);
      } else if (v == null || v < 0.1 || v > 600) {
        _customErr = '0.1 ~ 600 사이(분)';
      } else {
        _customErr = null;
        c.setStillMinSec(v * 60);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final sub = TextStyle(fontSize: d.px(15), color: AppColors.textSub);
    const purple = Color(0xFF8E24AA);

    if (c.stillSamples == null && !c.stillSearching) {
      return Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: d.px(10),
        runSpacing: d.px(6),
        children: [
          ActionButton(
            icon: Icons.pause_presentation,
            label: '멈춘 장면 찾기',
            color: purple,
            onTap: c.findStills,
            help: HelpTexts.stillsOne,
          ),
        ],
      );
    }

    final box = BoxDecoration(
      color: const Color(0xFFF6EEF8),
      borderRadius: BorderRadius.circular(d.px(12)),
      border: Border.all(color: const Color(0xFFD9B8E0)),
    );

    if (c.stillSearching) {
      return Container(
        padding: EdgeInsets.all(d.px(12)),
        decoration: box,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '멈춘 장면을 찾는 중… ${(c.stillProgress * 100).round()}%',
              style: TextStyle(fontSize: d.px(16), fontWeight: FontWeight.w600),
            ),
            SizedBox(height: d.px(8)),
            LinearProgressIndicator(
              value: c.stillProgress,
              minHeight: d.px(8),
              color: purple,
            ),
          ],
        ),
      );
    }

    final spans = c.stillSpans;
    final checked = c.stillCheckedLeft;
    final total = checked.fold<double>(0, (a, s) => a + s.length);
    final customOn = !ClipEditorController.stillMinChoices.contains(
      c.stillMinSec,
    );

    return Container(
      padding: EdgeInsets.all(d.px(12)),
      decoration: box,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: d.px(8),
            runSpacing: d.px(6),
            children: [
              Text(
                spans.isEmpty
                    ? '이 길이 이상 멈춘 장면이 없습니다'
                    : '멈춘 장면 ${spans.length}곳',
                style: TextStyle(
                  fontSize: d.px(17),
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(width: d.px(6)),
              Text('찾는 기준:', style: sub),
              for (final m in ClipEditorController.stillMinChoices)
                Pill(
                  label: '${formatStep(m)} 이상',
                  selected: !customOn && c.stillMinSec == m,
                  onTap: () {
                    _custom.clear();
                    setState(() => _customErr = null);
                    c.setStillMinSec(m);
                  },
                ),
              // '직접 입력 [  ] 분 이상' 은 한 묶음으로 같이 줄바꿈된다.
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('직접 입력', style: sub),
                  SizedBox(width: d.px(6)),
                  SizedBox(
                    width: d.px(130),
                    child: TextField(
                      controller: _custom,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                      ],
                      style: TextStyle(fontSize: d.px(16)),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '예: 3',
                        hintStyle: TextStyle(
                          fontSize: d.px(16),
                          color: AppColors.textFaint,
                        ),
                        errorText: _customErr,
                      ),
                      onChanged: _typed,
                    ),
                  ),
                  SizedBox(width: d.px(6)),
                  Text('분 이상', style: sub),
                ],
              ),
              SizedBox(width: d.px(8)),
              // 영상을 손본 뒤 다시 보고 싶을 때. 눈에 띄게 보라색 테두리 버튼.
              OutlineButton(
                label: '다시 찾기',
                icon: Icons.refresh,
                color: purple,
                onPressed: () => c.findStills(again: true),
              ),
              // 목록을 닫고 처음 모습으로(고른 구간·체크도 풂).
              OutlineButton(
                label: '닫기',
                icon: Icons.close,
                color: AppColors.textSub,
                onPressed: c.closeStills,
              ),
            ],
          ),
          for (final s in spans) ...[
            SizedBox(height: d.px(4)),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: d.px(8),
              runSpacing: d.px(4),
              children: [
                if (c.stillRemoved(s))
                  SizedBox(
                    width: d.px(40),
                    child: Icon(Icons.check, color: AppColors.textFaint),
                  )
                else
                  Checkbox(
                    value: c.stillChecked(s),
                    activeColor: purple,
                    onChanged: (_) => c.toggleStill(s),
                  ),
                Text(
                  '${formatClock(s.start)} ~ ${formatClock(s.end)}  '
                  '(${formatStep(s.length)})${s.dark ? '  검은 화면' : ''}',
                  style: TextStyle(
                    fontSize: d.px(16),
                    fontWeight: FontWeight.w600,
                    color: c.stillRemoved(s) ? AppColors.textFaint : null,
                    decoration: c.stillRemoved(s)
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
                if (c.stillRemoved(s))
                  Text('뺐음', style: sub)
                else ...[
                  SmallButton(label: '재생', onTap: () => c.previewStill(s)),
                  if ((c.stillSpeed(s) ?? 1.0) != 1.0)
                    Text(
                      speedLabel(c.stillSpeed(s)!),
                      style: TextStyle(
                        fontSize: d.px(15),
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF00796B),
                      ),
                    ),
                ],
              ],
            ),
          ],
          if (checked.isNotEmpty) ...[
            SizedBox(height: d.px(8)),
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: d.px(10),
                runSpacing: d.px(8),
                children: [
                  ActionButton(
                    icon: Icons.content_cut,
                    label: '체크한 ${checked.length}곳 빼기 (${formatStep(total)})',
                    color: AppColors.danger,
                    onTap: () => c.removeStills(checked),
                  ),
                  // 빼지 않고 빠르게 지나가게(타임랩스). 소리는 그대로 둔다.
                  ActionButton(
                    icon: Icons.fast_forward,
                    label:
                        '체크한 ${checked.length}곳 ${speedLabel(kStillSpeedUp)}',
                    color: const Color(0xFF00796B),
                    onTap: () => c.speedUpStills(checked),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
