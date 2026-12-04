part of 'settings_panel.dart';

/// 직접 이름을 지을 때 쓰는 끼워 넣기 버튼들. 누르면 입력칸의 커서 자리에 들어간다.
class _NameInsertRow extends StatelessWidget {
  final AppState state;
  final TextEditingController controller;
  final FocusNode focus;

  const _NameInsertRow({
    required this.state,
    required this.controller,
    required this.focus,
  });

  void _insert(String? token) {
    if (token == null || token.isEmpty) return;
    final v = controller.value;
    // 칸에 한 번도 커서를 둔 적이 없으면 selection 이 유효하지 않다 → 맨 끝.
    final sel = v.selection;
    final start = sel.isValid ? sel.start : v.text.length;
    final end = sel.isValid ? sel.end : v.text.length;
    final r = insertNameToken(v.text, start, end, token, state.nameRules);
    controller.value = TextEditingValue(
      text: r.text,
      selection: TextSelection.collapsed(offset: r.cursor),
    );
    state.setOutputName(r.text);
    focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final hasClips = state.clips.any((c) => c.spec.ok);
    final phrases = state.nameRules.phrases;
    // 버튼을 눌러도 입력칸의 초점과 선택이 그대로 있게 한다.
    return ExcludeFocus(
      child: Wrap(
        spacing: d.px(8),
        runSpacing: d.px(8),
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '넣기:',
            style: TextStyle(fontSize: d.px(16), color: AppColors.textSub),
          ),
          Pill(
            key: const ValueKey('ins-shot'),
            label: '찍은 날짜',
            icon: Icons.add,
            selected: false,
            onTap: hasClips
                ? () => _insert(state.nameDateText(NameDate.shot))
                : null,
          ),
          Pill(
            key: const ValueKey('ins-modified'),
            label: '수정한 날짜',
            icon: Icons.add,
            selected: false,
            onTap: hasClips
                ? () => _insert(state.nameDateText(NameDate.modified))
                : null,
          ),
          Pill(
            key: const ValueKey('ins-folder'),
            label: '폴더 이름',
            icon: Icons.add,
            selected: false,
            onTap: state.nameFolderText() == null
                ? null
                : () => _insert(state.nameFolderText()),
          ),
          for (var i = 0; i < phrases.length; i++)
            Pill(
              key: ValueKey('ins-phrase-$i'),
              label: phrases[i],
              icon: Icons.add,
              selected: false,
              onTap: () => _insert(phrases[i]),
            ),
          OutlineButton(
            label: '형식 설정',
            icon: Icons.tune,
            onPressed: () => showNameRulesDialog(context, state),
          ),
        ],
      ),
    );
  }
}
