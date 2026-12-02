import 'package:flutter/material.dart';

import '../../../engine/models.dart';
import '../../format.dart';
import '../../theme.dart';
import '../editor_controller.dart';
import 'editor_buttons.dart';
import 'editor_controls.dart' show EditorAdjustRow;

/// 고른 구간을 오른쪽 클릭하면 뜨는 메뉴. 빼기·다시 넣기와 소리·밝기·속도·회전을
/// 그 자리에서 건다. 누르면 바로 적용하고 닫힌다.
Future<void> showFxMenu(
  BuildContext context,
  ClipEditorController c,
  Offset globalPos,
) {
  final scale = UiScale.of(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '닫기',
    barrierColor: Colors.transparent,
    transitionDuration: Duration.zero,
    pageBuilder: (ctx, _, _) => UiScale(
      factor: scale,
      child: CustomSingleChildLayout(
        delegate: _MenuPlacer(globalPos),
        child: _FxMenu(c),
      ),
    ),
  );
}

/// 누른 자리 옆에 두되 화면 밖으로 나가지 않게.
class _MenuPlacer extends SingleChildLayoutDelegate {
  final Offset at;
  const _MenuPlacer(this.at);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) =>
      BoxConstraints.loose(Size(c.maxWidth - 16, c.maxHeight - 16));

  @override
  Offset getPositionForChild(Size size, Size child) {
    var x = at.dx + 4;
    var y = at.dy + 4;
    if (x + child.width > size.width - 8) x = size.width - 8 - child.width;
    if (y + child.height > size.height - 8) y = at.dy - 4 - child.height;
    if (y < 8) y = 8;
    if (x < 8) x = 8;
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_MenuPlacer old) => old.at != at;
}

class _FxMenu extends StatelessWidget {
  final ClipEditorController c;
  const _FxMenu(this.c);

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final sel = c.sel;
    if (sel == null) return const SizedBox.shrink();
    final blocked = c.fxBlocked;
    final hasKept = !blocked;
    final hasRemoved = c.pieces.pieces.any(
      (p) => !p.keep && p.end > sel.lo && p.start < sel.hi,
    );

    void run(VoidCallback f) {
      Navigator.of(context).pop();
      f();
    }

    VoidCallback? on(VoidCallback f) => blocked ? null : () => run(f);

    Widget row(String title, List<Widget> pills) => Padding(
      padding: EdgeInsets.only(top: d.px(10)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: d.px(52),
            child: Text(
              title,
              style: TextStyle(
                fontSize: d.px(16),
                fontWeight: FontWeight.w700,
                color: blocked ? AppColors.textFaint : AppColors.text,
              ),
            ),
          ),
          Flexible(
            child: Wrap(
              spacing: d.px(6),
              runSpacing: d.px(6),
              children: pills,
            ),
          ),
        ],
      ),
    );

    final vol = c.shownVolume;
    final bri = c.shownBrightness;
    final spd = c.shownSpeed;

    return Material(
      elevation: 8,
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(d.px(12)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: d.px(720)),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(d.px(16)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: d.px(8),
                runSpacing: d.px(6),
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '고른 구간 ${formatClock(sel.lo)} ~ ${formatClock(sel.hi)}',
                    style: TextStyle(
                      fontSize: d.px(17),
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (hasKept)
                    SmallButton(
                      label: '빼기',
                      onTap: () => run(() => c.applySelection(false)),
                    ),
                  if (hasRemoved)
                    SmallButton(
                      label: '다시 넣기',
                      onTap: () => run(() => c.applySelection(true)),
                    ),
                  if (c.selHasFx)
                    SmallButton(
                      label: '효과 지우기',
                      onTap: () => run(c.clearSelectionFx),
                    ),
                ],
              ),
              if (blocked)
                Padding(
                  padding: EdgeInsets.only(top: d.px(6)),
                  child: Text(
                    '빠진 구간이라 효과를 걸 수 없습니다',
                    style: TextStyle(
                      fontSize: d.px(15),
                      color: AppColors.danger,
                    ),
                  ),
                ),
              row('소리', [
                for (final v in VolumeLevel.values)
                  Pill(
                    label: v.label,
                    icon: v == VolumeLevel.mute ? Icons.volume_off : null,
                    selected: vol == v,
                    onTap: on(() => c.setVolume(v)),
                  ),
              ]),
              row('밝기', [
                for (final b in BrightnessLevel.values)
                  Pill(
                    label: b.label,
                    selected: bri == b,
                    onTap: on(() => c.setBrightness(b)),
                  ),
              ]),
              row('속도', [
                for (final v in EditorAdjustRow.speedChoices)
                  Pill(
                    label: speedLabel(v),
                    selected: spd == v,
                    onTap: on(() => c.setFxSpeed(v)),
                  ),
              ]),
              row('회전', [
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
        ),
      ),
    );
  }
}
