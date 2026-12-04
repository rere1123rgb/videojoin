import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../engine/models.dart';
import '../../format.dart';
import '../../theme.dart';
import '../editor_controller.dart';
import 'editor_controls.dart' show previewSpeedLabel;

/// 미리보기 칸: 장면(밝기·회전 반영) + 빠지는 구간 덮개 + 시각 + 안내 문구.
class EditorPreview extends StatelessWidget {
  final ClipEditorController c;

  const EditorPreview(this.c, {super.key});

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final removed = c.canTrim && !c.pieces.pieces[c.pieces.indexAt(c.pos)].keep;
    // 구간 효과가 있으면 지금 자리의 회전·밝기로 보여준다.
    final here = c.fxAt(c.pos);
    final turns = (here.rotation ~/ 90) % 4;
    final player = c.player;

    Widget still() {
      final f = c.frame;
      return f != null && File(f).existsSync()
          ? Image.file(File(f), fit: BoxFit.contain, gaplessPlayback: true)
          : const SizedBox.shrink();
    }

    Widget img;
    if (player != null && c.showPlayerFrame) {
      img = ValueListenableBuilder<ui.Image?>(
        valueListenable: player.frame,
        builder: (context, image, _) => image == null
            ? still()
            : RawImage(image: image, fit: BoxFit.contain),
      );
    } else {
      img = still();
    }
    img = RotatedBox(quarterTurns: turns, child: img);
    img = ColorFiltered(
      colorFilter: brightnessFilter(here.brightness),
      child: img,
    );

    return GestureDetector(
      onTap: c.canTrim ? c.togglePlay : null,
      // 화면을 꾹 누르고 있으면 빠르게 앞으로 훑는다(유튜브처럼, 점점 빨라짐).
      onLongPressStart: c.canTrim ? (_) => c.startHold(1) : null,
      onLongPressEnd: c.canTrim ? (_) => c.endHold() : null,
      onLongPressCancel: c.canTrim ? c.endHold : null,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF11151A),
          borderRadius: BorderRadius.circular(d.px(10)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(child: img),
            if (removed && !c.playing)
              Container(
                color: Colors.black.withValues(alpha: 0.62),
                alignment: Alignment.center,
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: d.px(20),
                    vertical: d.px(10),
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.danger,
                    borderRadius: BorderRadius.circular(d.px(8)),
                  ),
                  child: Text(
                    '이 부분은 빠집니다',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: d.px(22),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            // 화면이 소리를 못 따라가면 플레이어가 작은 화면으로 다시 띄우므로
            // 흐려진 이유를 알려 준다.
            if (c.player != null)
              Positioned(
                right: d.px(12),
                bottom: d.px(12),
                child: ValueListenableBuilder<bool>(
                  valueListenable: c.player!.lagging,
                  builder: (context, lag, _) => !lag || !c.playing
                      ? const SizedBox.shrink()
                      : Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: d.px(10),
                            vertical: d.px(5),
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(d.px(6)),
                          ),
                          child: Text(
                            '영상이 무거워 화면을 작게 보여 줍니다 (결과물은 그대로)',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: d.px(14),
                            ),
                          ),
                        ),
                ),
              ),
            if (c.frameLoading && !c.playing)
              Positioned(
                right: d.px(12),
                top: d.px(12),
                child: SizedBox(
                  width: d.px(22),
                  height: d.px(22),
                  child: const CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Colors.white70,
                  ),
                ),
              ),
            Positioned(
              left: d.px(12),
              bottom: d.px(12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: d.px(12),
                      vertical: d.px(6),
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(d.px(6)),
                    ),
                    child: Text(
                      '${formatClock(c.pos, precise: true)}  /  ${formatClock(c.dur)}',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: d.px(20),
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  // 빨리 보는 중임을 늘 크게 알린다(모르고 있으면 영상이 이상해 보인다).
                  // 꾹 눌러 훑는 중이면 그 배속을 가장 크게 알린다.
                  if (c.holding) ...[
                    SizedBox(width: d.px(8)),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: d.px(12),
                        vertical: d.px(6),
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFC62828),
                        borderRadius: BorderRadius.circular(d.px(6)),
                      ),
                      // 단계(2배 · 5배 · 10배)를 다 보여 주고 지금 것을 밝힌다.
                      // 바뀌는 순간이 갑작스럽지 않게, 다음 단계가 무엇인지 보인다.
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            c.holdDirection > 0 ? '▶▶ ' : '◀◀ 뒤로 ',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: d.px(20),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          for (final s in const [2.0, 5.0, 10.0])
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 250),
                              margin: EdgeInsets.only(right: d.px(4)),
                              padding: EdgeInsets.symmetric(
                                horizontal: d.px(7),
                                vertical: d.px(1),
                              ),
                              decoration: BoxDecoration(
                                color: c.holdSpeed == s
                                    ? Colors.white
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(d.px(4)),
                              ),
                              child: Text(
                                previewSpeedLabel(s),
                                style: TextStyle(
                                  color: c.holdSpeed == s
                                      ? const Color(0xFFC62828)
                                      : Colors.white.withValues(alpha: 0.55),
                                  fontSize: d.px(c.holdSpeed == s ? 20 : 16),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ] else if (c.speed != 1.0) ...[
                    SizedBox(width: d.px(8)),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: d.px(12),
                        vertical: d.px(6),
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE65100),
                        borderRadius: BorderRadius.circular(d.px(6)),
                      ),
                      child: Text(
                        '미리보기 ${previewSpeedLabel(c.speed)}속'
                        '${c.speedAudioLoading && here.speed == 1.0 ? '  ·  소리 준비 중' : ''}',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: d.px(20),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                  // 속도 효과를 건 구간: 만들어질 영상의 속도(청록, 띠의 효과 색).
                  if (!c.holding && here.speed != 1.0) ...[
                    SizedBox(width: d.px(8)),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: d.px(12),
                        vertical: d.px(6),
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF00796B),
                        borderRadius: BorderRadius.circular(d.px(6)),
                      ),
                      child: Text(
                        speedLabel(here.speed) +
                            (c.speedAudioLoading ? '  ·  소리 준비 중' : ''),
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: d.px(20),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (c.hint != null)
              Positioned(
                top: d.px(12),
                left: d.px(12),
                right: d.px(60),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: d.px(14),
                      vertical: d.px(8),
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryDark.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(d.px(8)),
                    ),
                    child: Text(
                      c.hint!,
                      style: TextStyle(color: Colors.white, fontSize: d.px(17)),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 밝기 미리보기. 실제 결과는 감마로 바꾸지만 화면에서는 근사치로 보여준다.
ColorFilter brightnessFilter(BrightnessLevel b) {
  final k = 1 + (b.gamma - 1) * 0.55;
  final o = (b.gamma - 1) * 18;
  return ColorFilter.matrix(<double>[
    k, 0, 0, 0, o, //
    0, k, 0, 0, o, //
    0, 0, k, 0, o, //
    0, 0, 0, 1, 0, //
  ]);
}
