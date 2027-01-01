import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../state/app_state.dart';
import '../../format.dart';
import '../../theme.dart';
import 'editor_buttons.dart';

/// 넘김 단위 세 개(◀▶ 버튼 세 쌍 + Ctrl·그냥·Shift 방향키)를 바꾸는 창.
Future<void> showSeekStepDialog(BuildContext context, AppState state) {
  final scale = Dim.of(context).scale;
  return showDialog<void>(
    context: context,
    builder: (ctx) => UiScale(
      factor: scale,
      child: _SeekStepDialog(state: state),
    ),
  );
}

/// 고를 수 있는 단위(초).
const List<double> kStepPresets = [0.1, 1, 10, 60, 600];

/// 칸 이름. 단축키와 같은 순서다.
const List<String> kStepKeys = ['Ctrl + ← →', '← →', 'Shift + ← →'];

class _SeekStepDialog extends StatefulWidget {
  final AppState state;
  const _SeekStepDialog({required this.state});

  @override
  State<_SeekStepDialog> createState() => _SeekStepDialogState();
}

class _SeekStepDialogState extends State<_SeekStepDialog> {
  late List<double> _v;
  late final List<TextEditingController> _text;
  final List<String?> _err = [null, null, null];

  @override
  void initState() {
    super.initState();
    _v = List.of(widget.state.seekSteps);
    _text = [
      for (final x in _v)
        TextEditingController(text: kStepPresets.contains(x) ? '' : _num(x)),
    ];
  }

  @override
  void dispose() {
    for (final t in _text) {
      t.dispose();
    }
    super.dispose();
  }

  static String _num(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  void _pick(int i, double v) {
    setState(() {
      _v[i] = v;
      _text[i].text = '';
      _err[i] = null;
    });
  }

  void _typed(int i, String s) {
    final v = double.tryParse(s.trim());
    setState(() {
      if (s.trim().isEmpty) {
        _err[i] = null;
      } else if (v == null || v < 0.1 || v > 3600) {
        _err[i] = '0.1 ~ 3600 사이의 숫자로 적어 주세요';
      } else {
        _err[i] = null;
        _v[i] = (v * 10).round() / 10;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final ok = _err.every((e) => e == null);
    return AlertDialog(
      scrollable: true,
      title: Text(
        '이동 간격 바꾸기',
        style: TextStyle(fontSize: d.px(22), fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: d.px(640),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '◀ ▶ 버튼 세 쌍과 방향키가 한 번에 이동하는 길이입니다.',
              style: TextStyle(fontSize: d.px(16), color: AppColors.textSub),
            ),
            for (var i = 0; i < 3; i++) ...[
              SizedBox(height: d.px(18)),
              Text(
                '${i + 1}번 버튼   ·   ${kStepKeys[i]}   '
                '(지금 ${formatStep(_v[i])})',
                style: TextStyle(
                  fontSize: d.px(17),
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: d.px(8)),
              Wrap(
                spacing: d.px(6),
                runSpacing: d.px(6),
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final p in kStepPresets)
                    Pill(
                      label: formatStep(p),
                      selected: _text[i].text.isEmpty && _v[i] == p,
                      onTap: () => _pick(i, p),
                    ),
                  SizedBox(width: d.px(8)),
                  Text('직접', style: TextStyle(fontSize: d.px(16))),
                  SizedBox(
                    width: d.px(150),
                    child: TextField(
                      controller: _text[i],
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                      ],
                      style: TextStyle(fontSize: d.px(17)),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '초 단위 (예: 30)',
                        suffixText: '초',
                        errorText: _err[i],
                        errorMaxLines: 2,
                      ),
                      onChanged: (s) => _typed(i, s),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            for (var i = 0; i < 3; i++) {
              _pick(i, AppState.defaultSeekSteps[i]);
            }
          },
          child: Text('처음 값으로', style: TextStyle(fontSize: d.px(17))),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('취소', style: TextStyle(fontSize: d.px(17))),
        ),
        FilledButton(
          onPressed: ok
              ? () async {
                  await widget.state.setSeekSteps(_v);
                  if (context.mounted) Navigator.pop(context);
                }
              : null,
          child: Text(
            '저장',
            style: TextStyle(fontSize: d.px(17), fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}
