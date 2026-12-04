import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../format.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../editor_controller.dart';

/// 맨 윗줄: 제목 · 파일 이름 · [처음 상태로].
/// [처음 상태로] 는 자주 누르는 편집 버튼에서 멀리, 오른쪽 위에 둔다.
class EditorHeader extends StatelessWidget {
  final ClipEditorController c;
  final int position;
  final int count;
  final VoidCallback onReset;

  /// 편집 창 화면 배율(1.0 = 100%)과 바꾸기.
  final double zoom;
  final ValueChanged<double> onZoom;

  const EditorHeader({
    super.key,
    required this.c,
    required this.position,
    required this.count,
    required this.onReset,
    this.zoom = 1.0,
    required this.onZoom,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final title = Row(
      children: [
        Icon(Icons.content_cut, color: AppColors.primary, size: d.px(26)),
        SizedBox(width: d.px(10)),
        Text(
          '영상 손보기',
          style: TextStyle(fontSize: d.px(22), fontWeight: FontWeight.w700),
        ),
        SizedBox(width: d.px(14)),
        Expanded(
          child: Text(
            count > 1
                ? '$position/$count  ${c.spec.fileName}'
                : c.spec.fileName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: d.px(17), color: AppColors.textSub),
          ),
        ),
      ],
    );
    final tools = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ZoomControl(zoom: zoom, onZoom: onZoom),
        SizedBox(width: d.px(10)),
        Tooltip(
          message: '자르기·소리·밝기·속도·회전을 모두 지웁니다 (되돌리기로 살릴 수 있음)',
          child: OutlineButton(
            label: '처음 상태로',
            icon: Icons.restart_alt,
            onPressed: c.isEdited ? onReset : null,
          ),
        ),
      ],
    );
    // 좁으면(배율을 키웠거나 창이 작으면) 배율·[처음 상태로]를 아랫줄로.
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= d.px(820)) {
          return Row(
            children: [
              Expanded(child: title),
              SizedBox(width: d.px(8)),
              tools,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            title,
            SizedBox(height: d.px(6)),
            Align(
              alignment: Alignment.centerRight,
              child: FittedBox(fit: BoxFit.scaleDown, child: tools),
            ),
          ],
        );
      },
    );
  }
}

/// 맨 아랫줄: 쓰는 길이 · [이전 영상] [다음 영상] [취소] [적용].
/// 이전/다음은 [onPrevious]/[onNext] 가 null 이면 숨긴다.
class EditorFooter extends StatelessWidget {
  final ClipEditorController c;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback onCancel;
  final VoidCallback onApply;

  const EditorFooter({
    super.key,
    required this.c,
    required this.onPrevious,
    required this.onNext,
    required this.onCancel,
    required this.onApply,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final kept = c.canTrim ? c.pieces.keptDuration : c.dur;
    final trimmed = c.canTrim && c.pieces.toKeep().isNotEmpty;
    // 속도를 바꿨으면 실제로 만들어지는 길이도 보인다.
    final out = c.outputLength;
    final sped = c.dur > 0 && (out - kept).abs() > 0.05;
    final lengthText = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '쓰는 길이  ',
            style: TextStyle(color: AppColors.textSub),
          ),
          TextSpan(
            text: formatClock(kept),
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: trimmed ? AppColors.primary : AppColors.text,
            ),
          ),
          if (sped) ...[
            TextSpan(
              text: '  →  만들면 ',
              style: TextStyle(color: AppColors.textSub),
            ),
            TextSpan(
              text: formatClock(out),
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.primary,
              ),
            ),
          ],
          if (trimmed)
            TextSpan(
              text: '   (원래 ${formatClock(c.dur)})',
              style: TextStyle(color: AppColors.textFaint),
            ),
        ],
      ),
      style: TextStyle(fontSize: d.px(19)),
    );
    final buttons = Wrap(
      alignment: WrapAlignment.end,
      spacing: d.px(10),
      runSpacing: d.px(8),
      children: [
        if (onPrevious != null)
          OutlineButton(
            label: '이전 영상',
            icon: Icons.chevron_left,
            onPressed: onPrevious,
          ),
        if (onNext != null)
          OutlineButton(
            label: '다음 영상',
            icon: Icons.chevron_right,
            onPressed: onNext,
          ),
        OutlineButton(label: '취소', onPressed: onCancel),
        SizedBox(
          width: d.px(180),
          child: BigButton(label: '적용', icon: Icons.check, onPressed: onApply),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < d.px(980)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              lengthText,
              SizedBox(height: d.px(8)),
              Align(alignment: Alignment.centerRight, child: buttons),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: lengthText),
            buttons,
          ],
        );
      },
    );
  }
}

/// 편집 창 화면 배율: [−] 100% [+]. 100% 를 누르면 숫자를 직접 적는다(50~200).
class ZoomControl extends StatefulWidget {
  final double zoom;
  final ValueChanged<double> onZoom;

  const ZoomControl({super.key, required this.zoom, required this.onZoom});

  @override
  State<ZoomControl> createState() => _ZoomControlState();
}

class _ZoomControlState extends State<ZoomControl> {
  bool _editing = false;
  final _text = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) _commit();
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  int get _pct => (widget.zoom * 100).round();

  void _step(int d) {
    final next = ((_pct + d) / 10).round() * 10;
    widget.onZoom(next.clamp(50, 200) / 100);
  }

  void _commit() {
    final v = int.tryParse(_text.text.trim());
    setState(() => _editing = false);
    if (v != null) widget.onZoom(v.clamp(50, 200) / 100);
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    Widget btn(IconData icon, VoidCallback? onTap, String tip) => Tooltip(
      message: tip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(d.px(6)),
        child: Padding(
          padding: EdgeInsets.all(d.px(4)),
          child: Icon(icon, size: d.px(20), color: AppColors.textSub),
        ),
      ),
    );
    return Tooltip(
      message: '이 창의 글자·버튼 크기',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '화면 배율',
            style: TextStyle(fontSize: d.px(14), color: AppColors.textSub),
          ),
          SizedBox(width: d.px(4)),
          btn(Icons.remove, _pct > 50 ? () => _step(-10) : null, '작게'),
          if (_editing)
            SizedBox(
              width: d.px(64),
              child: TextField(
                controller: _text,
                focusNode: _focus,
                autofocus: true,
                textAlign: TextAlign.center,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: TextStyle(fontSize: d.px(15)),
                decoration: const InputDecoration(
                  isDense: true,
                  suffixText: '%',
                ),
                onSubmitted: (_) => _commit(),
              ),
            )
          else
            InkWell(
              onTap: () => setState(() {
                _editing = true;
                _text.text = '$_pct';
              }),
              borderRadius: BorderRadius.circular(d.px(6)),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: d.px(6),
                  vertical: d.px(4),
                ),
                child: Text(
                  '$_pct%',
                  style: TextStyle(
                    fontSize: d.px(15),
                    fontWeight: FontWeight.w700,
                    decoration: TextDecoration.underline,
                    decorationStyle: TextDecorationStyle.dotted,
                  ),
                ),
              ),
            ),
          btn(Icons.add, _pct < 200 ? () => _step(10) : null, '크게'),
          // 원래대로(100%). 이미 100% 면 흐리게.
          btn(
            Icons.restart_alt,
            _pct != 100 ? () => widget.onZoom(1.0) : null,
            '원래대로(100%)',
          ),
        ],
      ),
    );
  }
}

/// 미리보기 아래 손잡이: 위아래로 끌어 미리보기 크기를 바꾼다.
/// 글 없이 알아보게: ≡ 무늬 손잡이, 마우스를 올리면 진해지고 커서가 ↕ 로 바뀐다
/// (창 가장자리·분할선과 같은 모양).
class PreviewResizeHandle extends StatefulWidget {
  final ValueChanged<double> onDrag;
  final VoidCallback onDragEnd;

  const PreviewResizeHandle({
    super.key,
    required this.onDrag,
    required this.onDragEnd,
  });

  @override
  State<PreviewResizeHandle> createState() => _PreviewResizeHandleState();
}

class _PreviewResizeHandleState extends State<PreviewResizeHandle> {
  bool _hover = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final hot = _hover || _dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeRow,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) => setState(() => _dragging = true),
        onVerticalDragUpdate: (e) => widget.onDrag(e.delta.dy),
        onVerticalDragEnd: (_) {
          setState(() => _dragging = false);
          widget.onDragEnd();
        },
        child: SizedBox(
          height: d.px(24),
          child: Stack(
            alignment: Alignment.center,
            children: [
              // 미리보기 아래 경계: 폭 전체에 가는 선(끌 수 있는 가장자리로 보이게).
              Positioned(
                left: 0,
                right: 0,
                child: Container(
                  height: d.px(hot ? 3 : 2),
                  color: hot ? AppColors.primary : const Color(0xFFB0BAC5),
                ),
              ),
              AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: d.px(hot ? 110 : 90),
                height: d.px(18),
                decoration: BoxDecoration(
                  color: hot ? AppColors.primary : const Color(0xFF8D99A6),
                  borderRadius: BorderRadius.circular(d.px(9)),
                ),
                child: Icon(
                  Icons.drag_handle,
                  size: d.px(18),
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
