import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../engine/frame_grabber.dart';
import '../../engine/models.dart';
import '../../engine/suspend.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'editor_controller.dart';
import 'editor_debug.dart';
import 'parts/editor_chrome.dart';
import 'parts/editor_controls.dart';
import 'parts/editor_preview.dart';
import 'parts/editor_timeline.dart';

/// 영상 한 개를 손보는 창을 띄운다.
///
/// 대화상자는 [UiScale] 바깥에 그려지므로 여는 쪽의 배율을 넘겨 감싼다.
/// 창 안의 [이전 영상]/[다음 영상] 으로 목록을 차례로 손볼 수 있다.
///
/// 열어 둔 동안은 만드는 쪽이 CPU 를 양보해 미리보기가 밀리지 않게 한다.
Future<void> showClipEditor(
  BuildContext context,
  AppState state,
  ClipItem clip,
) => EncodePriority.whileBusy(() => _showClipEditor(context, state, clip));

Future<void> _showClipEditor(
  BuildContext context,
  AppState state,
  ClipItem clip,
) async {
  final tools = state.tools;
  if (tools == null || !clip.spec.ok) return;
  final scale = Dim.of(context).scale;
  final grabber = FrameGrabber(tools);

  var current = clip;
  while (true) {
    final editable = state.clips.where((c) => c.spec.ok).toList();
    final idx = editable.indexWhere((c) => c.id == current.id);
    if (idx < 0) return;
    if (!context.mounted) return;
    final result = await showDialog<EditorExit>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => UiScale(
        factor: scale,
        child: ClipEditorDialog(
          key: ValueKey(current.id),
          state: state,
          clip: current,
          grabber: grabber,
          position: idx + 1,
          count: editable.length,
        ),
      ),
    );
    if (result == EditorExit.next && idx + 1 < editable.length) {
      current = editable[idx + 1];
    } else if (result == EditorExit.previous && idx > 0) {
      current = editable[idx - 1];
    } else {
      return;
    }
  }
}

/// 편집 창을 닫은 이유.
enum EditorExit { close, previous, next }

class ClipEditorDialog extends StatefulWidget {
  final AppState state;
  final ClipItem clip;
  final FrameGrabber grabber;

  /// 목록에서 몇 번째인지(1부터)와 전체 수. 이전/다음 버튼에 쓴다.
  final int position;
  final int count;

  const ClipEditorDialog({
    super.key,
    required this.state,
    required this.clip,
    required this.grabber,
    this.position = 1,
    this.count = 1,
  });

  @override
  State<ClipEditorDialog> createState() => _ClipEditorDialogState();
}

class _ClipEditorDialogState extends State<ClipEditorDialog> {
  late final ClipEditorController _c;
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _controlsKey = GlobalKey();

  /// 장면 띠 + 재생 줄(재생·이동·속도). 창이 낮아도 이것까지는 굴리지 않고
  /// 보이게 미리보기를 줄인다.
  final GlobalKey _essentialKey = GlobalKey();
  double? _essH;
  double? _headH;
  final GlobalKey _footerKey = GlobalKey();
  double? _restH;
  double? _footerH;

  @override
  void initState() {
    super.initState();
    _c = ClipEditorController(
      state: widget.state,
      clip: widget.clip,
      grabber: widget.grabber,
    );
    applyEditorDebugScenario(_c);
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _navigate(EditorExit dir) {
    if (_c.apply()) Navigator.pop(context, dir);
  }

  void _applyAndClose() {
    if (_c.apply()) Navigator.pop(context, EditorExit.close);
  }

  /// [취소]: 바꾼 것이 있으면 버릴지 한 번 묻는다.
  Future<void> _cancel() async {
    _c.stop();
    if (_c.hasUnsaved) {
      final scale = Dim.of(context).scale;
      final drop = await showDialog<bool>(
        context: context,
        builder: (ctx) => UiScale(
          factor: scale,
          child: Builder(
            builder: (ctx) {
              final d = Dim.of(ctx);
              return AlertDialog(
                title: Text(
                  '바꾼 것을 버릴까요?',
                  style: TextStyle(
                    fontSize: d.px(22),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(
                      '계속 편집',
                      style: TextStyle(fontSize: d.px(17)),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(
                      '버리기',
                      style: TextStyle(
                        fontSize: d.px(17),
                        color: AppColors.danger,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
      if (drop != true || !mounted) return;
    }
    if (mounted) Navigator.pop(context, EditorExit.close);
  }

  /// [처음 상태로]: 전부 지우므로 한 번 물어본다. [되돌리기] 로 살릴 수 있다.
  Future<void> _askReset() async {
    if (!_c.isEdited) return;
    final scale = Dim.of(context).scale;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => UiScale(
        factor: scale,
        child: Builder(
          builder: (ctx) {
            final d = Dim.of(ctx);
            return AlertDialog(
              title: Text(
                '처음 상태로 되돌릴까요?',
                style: TextStyle(
                  fontSize: d.px(22),
                  fontWeight: FontWeight.w700,
                ),
              ),
              content: SizedBox(
                width: d.px(480),
                child: Text(
                  '이 영상에서 바꾼 것(자르기·소리·밝기·속도·회전)을 모두 지웁니다. 잘못 눌렀으면 [되돌리기]로 살릴 수 있습니다.',
                  style: TextStyle(fontSize: d.px(17)),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text('취소', style: TextStyle(fontSize: d.px(17))),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(
                    '처음 상태로',
                    style: TextStyle(
                      fontSize: d.px(17),
                      color: AppColors.danger,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (ok == true) _c.resetAll();
    if (mounted) _focus.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    // 배율·길이 칸에 숫자를 적는 동안에는 단축키(스페이스·I·O·C·X·Z 등)를 쓰지 않는다.
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused != null &&
        focused.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }
    final kb = HardwareKeyboard.instance;
    final arrow =
        e.logicalKey == LogicalKeyboardKey.arrowLeft ||
        e.logicalKey == LogicalKeyboardKey.arrowRight;
    final plain = !kb.isShiftPressed && !kb.isControlPressed;
    // 방향키를 꾹 누르고 있으면(키 반복이 오면) 한 칸씩 넘기는 대신 빠르게
    // 훑는다. 손을 떼면(KeyUp) 원래대로. Ctrl·Shift 를 같이 누르면 예전처럼
    // 단위만큼 계속 넘긴다.
    if (arrow && e is KeyUpEvent) {
      if (!_c.holding) return KeyEventResult.ignored;
      _c.endHold();
      return KeyEventResult.handled;
    }
    if (arrow && e is KeyRepeatEvent && plain) {
      if (!_c.holding) {
        final key = e.logicalKey;
        _c.startHold(
          key == LogicalKeyboardKey.arrowRight ? 1 : -1,
          stillPressed: () =>
              HardwareKeyboard.instance.logicalKeysPressed.contains(key),
        );
      }
      return KeyEventResult.handled;
    }
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // 넘김 단위는 사용자가 바꾼다(기본 Ctrl 0.1초 · 그냥 1초 · Shift 5분).
    final steps = _c.state.seekSteps;
    final step = kb.isShiftPressed
        ? steps[2]
        : (kb.isControlPressed ? steps[0] : steps[1]);
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft) {
      _c.seek(_c.pos - step);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _c.seek(_c.pos + step);
    } else if (k == LogicalKeyboardKey.home) {
      _c.seek(0, immediate: true);
    } else if (k == LogicalKeyboardKey.end) {
      _c.seek(_c.dur, immediate: true);
    } else if (k == LogicalKeyboardKey.space && e is KeyDownEvent) {
      _c.togglePlay();
    } else if (k == LogicalKeyboardKey.keyI && e is KeyDownEvent) {
      _c.markIn();
    } else if (k == LogicalKeyboardKey.keyO && e is KeyDownEvent) {
      _c.markOut();
    } else if (k == LogicalKeyboardKey.delete && e is KeyDownEvent) {
      _c.applySelection(false);
    } else if (k == LogicalKeyboardKey.escape && e is KeyDownEvent) {
      if (_c.sel == null) return KeyEventResult.ignored;
      _c.clearSelection();
    } else if (k == LogicalKeyboardKey.keyZ && kb.isControlPressed) {
      _c.undo();
    } else if (!kb.isControlPressed &&
        e is KeyDownEvent &&
        (k == LogicalKeyboardKey.keyC ||
            k == LogicalKeyboardKey.keyX ||
            k == LogicalKeyboardKey.keyZ)) {
      // 곰플레이어와 같은 재생 속도 키: C 빠르게, X 느리게, Z 1배.
      if (k == LogicalKeyboardKey.keyC) {
        _c.faster();
      } else if (k == LogicalKeyboardKey.keyX) {
        _c.slower();
      } else {
        _c.normalSpeed();
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// 미리보기 손잡이를 끄는 중의 높이(배율 적용된 값).
  double? _dragPreviewH;

  void _setZoom(double v) {
    widget.state.setEditorZoom(v);
    setState(() {
      // 배율이 바뀌면 재어 둔 높이들은 다시 잰다.
      _restH = _footerH = _essH = _headH = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    // 편집 창만의 화면 배율(사용자가 정함). 좁은 화면에서 버튼이 두 줄이 되면 줄인다.
    final base = Dim.of(context).scale;
    return UiScale(
      factor: base * widget.state.editorZoom,
      child: Builder(builder: _buildScaled),
    );
  }

  Widget _buildScaled(BuildContext context) {
    final d = Dim.of(context);
    final screen = MediaQuery.of(context).size;
    final w = (screen.width * 0.94).clamp(600.0, d.px(1320));
    final h = (screen.height * 0.94).clamp(500.0, d.px(980));

    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) => Dialog(
        insetPadding: EdgeInsets.all(d.px(12)),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(d.radius),
        ),
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: SizedBox(
            width: w,
            height: h,
            child: Padding(
              // 오른쪽은 스크롤 막대 자리만 남기고 창 끝에 붙인다. 내용의 오른쪽
              // 여백은 아래에서 왼쪽(22)과 같게 맞춘다.
              padding: EdgeInsets.fromLTRB(
                d.px(22),
                d.px(14),
                d.px(4),
                d.px(14),
              ),
              // 글씨가 크면 버튼들이 화면을 다 차지해 미리보기가 사라질 수 있다.
              // 남는 공간에서 높이를 정하되 최소 높이를 보장하고, 넘치면 스크롤한다.
              child: LayoutBuilder(
                builder: (context, box) {
                  // 미리보기를 뺀 나머지의 실제 높이를 그려 본 뒤 재서 남는 높이를
                  // 미리보기에 준다. 버튼이 줄바꿈되면 높이가 달라져 어림값은 안 맞는다.
                  final restGuess = _restH ?? d.px(520);
                  final footerH = _footerH ?? d.px(70);
                  final scrollH = box.maxHeight - footerH;
                  // 미리보기는 보통 240 이상이지만, 창이 낮아 재생 줄이 아래로
                  // 숨을 때는 그 줄이 보일 만큼 줄인다(그래도 140 은 남긴다).
                  // 작은 화면·큰 배율의 기본 창에서 [재생]·속도 버튼이 굴려야
                  // 보였다.
                  final headH = _headH ?? d.px(56);
                  final essH = _essH ?? d.px(200);
                  final minPreview = (scrollH - headH - essH - d.px(12))
                      .clamp(d.px(140) < 240 ? d.px(140) : 240.0, 240.0)
                      .toDouble();
                  final autoH = (scrollH - restGuess - 2).clamp(
                    minPreview,
                    double.infinity,
                  );
                  // 사용자가 손잡이로 정한 높이가 있으면 그것(배율을 곱해서).
                  final userH =
                      _dragPreviewH ??
                      (widget.state.editorPreviewH == null
                          ? null
                          : widget.state.editorPreviewH! * d.scale);
                  final maxH = (scrollH - headH - d.px(20)) < d.px(100)
                      ? d.px(100)
                      : scrollH - headH - d.px(20);
                  final previewH = userH == null
                      ? autoH
                      : userH.clamp(d.px(100), maxH).toDouble();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    final h1 = _headerKey.currentContext?.size?.height ?? 0;
                    final h2 = _controlsKey.currentContext?.size?.height ?? 0;
                    final h3 = _footerKey.currentContext?.size?.height ?? 0;
                    final h4 = _essentialKey.currentContext?.size?.height ?? 0;
                    if (h1 > 0 &&
                        (_headH == null || (h1 - _headH!).abs() > 1)) {
                      setState(() => _headH = h1);
                    }
                    if (h4 > 0 && (_essH == null || (h4 - _essH!).abs() > 1)) {
                      setState(() => _essH = h4);
                    }
                    final measured = h1 + h2 + d.px(10);
                    final restChanged =
                        h2 > 0 &&
                        (_restH == null || (measured - _restH!).abs() > 1);
                    final footChanged =
                        h3 > 0 &&
                        (_footerH == null || (h3 - _footerH!).abs() > 1);
                    if (restChanged || footChanged) {
                      setState(() {
                        if (restChanged) _restH = measured;
                        if (footChanged) _footerH = h3;
                      });
                    }
                  });
                  // [적용] 줄은 위쪽이 넘치더라도 늘 보이게 스크롤 밖에 둔다.
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 창이 낮으면 장면 띠·버튼이 아래로 가려진다. 굴릴 수
                      // 있다는 걸 알 수 있게 스크롤 막대를 늘 보인다.
                      Expanded(
                        child: Scrollbar(
                          controller: _scroll,
                          thumbVisibility: true,
                          child: SingleChildScrollView(
                            controller: _scroll,
                            padding: EdgeInsets.only(right: d.px(18)),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                KeyedSubtree(
                                  key: _headerKey,
                                  child: EditorHeader(
                                    c: _c,
                                    position: widget.position,
                                    count: widget.count,
                                    onReset: _askReset,
                                    zoom: widget.state.editorZoom,
                                    onZoom: _setZoom,
                                  ),
                                ),
                                SizedBox(height: d.px(10)),
                                SizedBox(
                                  key: const ValueKey('clip-editor-preview'),
                                  height: previewH,
                                  child: EditorPreview(_c),
                                ),
                                // 끌어서 미리보기 크기 바꾸기(비율은 영상에 맞춰 저절로).
                                PreviewResizeHandle(
                                  onDrag: (dy) => setState(() {
                                    _dragPreviewH =
                                        (_dragPreviewH ?? previewH) + dy;
                                  }),
                                  onDragEnd: () {
                                    final v = _dragPreviewH;
                                    if (v != null) {
                                      widget.state.setEditorPreviewH(
                                        v.clamp(d.px(100), maxH) / d.scale,
                                      );
                                    }
                                    setState(() => _dragPreviewH = null);
                                  },
                                ),
                                Column(
                                  key: _controlsKey,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (_c.canTrim) ...[
                                      KeyedSubtree(
                                        key: _essentialKey,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            SizedBox(height: d.px(8)),
                                            EditorTimeline(_c),
                                            SizedBox(height: d.px(8)),
                                            EditorTransportRow(_c),
                                          ],
                                        ),
                                      ),
                                      SizedBox(height: d.px(10)),
                                      EditorCutRow(_c),
                                      // 아래(멈춘 장면 찾기 + 소리·밝기·회전)는 한 묶음.
                                      SizedBox(height: d.px(12)),
                                      const Divider(height: 1),
                                      SizedBox(height: d.px(12)),
                                      EditorStillPanel(_c),
                                    ] else ...[
                                      SizedBox(height: d.px(8)),
                                      NoticeBar.info(
                                        '이 영상은 길이를 읽지 못해 자를 수 없습니다.',
                                        detail: '소리·밝기·회전은 바꿀 수 있습니다.',
                                      ),
                                    ],
                                    SizedBox(height: d.px(12)),
                                    EditorAdjustRow(_c),
                                    SizedBox(height: d.px(6)),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      KeyedSubtree(
                        key: _footerKey,
                        child: Padding(
                          padding: EdgeInsets.only(right: d.px(18)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SizedBox(height: d.px(4)),
                              const Divider(height: 1),
                              SizedBox(height: d.px(10)),
                              EditorFooter(
                                c: _c,
                                onPrevious: widget.position > 1
                                    ? () => _navigate(EditorExit.previous)
                                    : null,
                                onNext: widget.position < widget.count
                                    ? () => _navigate(EditorExit.next)
                                    : null,
                                onCancel: _cancel,
                                onApply: _applyAndClose,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
