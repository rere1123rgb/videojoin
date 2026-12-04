part of 'settings_panel.dart';

/// 파일 이름에 날짜·문구를 붙이는 규칙을 바꾸는 창.
Future<void> showNameRulesDialog(BuildContext context, AppState state) {
  final scale = Dim.of(context).scale;
  return showDialog<void>(
    context: context,
    builder: (ctx) => UiScale(
      factor: scale,
      child: _NameRulesDialog(state: state),
    ),
  );
}

class _NameRulesDialog extends StatefulWidget {
  final AppState state;
  const _NameRulesDialog({required this.state});

  @override
  State<_NameRulesDialog> createState() => _NameRulesDialogState();
}

class _NameRulesDialogState extends State<_NameRulesDialog> {
  late String _format;
  late bool _custom;
  late bool _atFront;
  late bool _suffixFirst;
  late bool _useSep;
  late List<String> _phrases;
  final _scroll = ScrollController();

  final TextEditingController _formatC = TextEditingController();
  final TextEditingController _sepC = TextEditingController();
  final TextEditingController _phraseC = TextEditingController();
  final DateTime _now = DateTime.now();

  /// 저장하지 않고 보관해 둘 사이 글자(꺼져 있을 때 잘못 적혀 있어도 저장은 된다).
  late String _oldSep;

  @override
  void initState() {
    super.initState();
    _load(widget.state.nameRules);
  }

  void _load(NameRules r) {
    _format = r.dateFormat;
    _custom = !NameRules.presets.contains(r.dateFormat);
    _atFront = r.dateAtFront;
    _suffixFirst = r.suffixBeforeDate;
    _useSep = r.useSeparator;
    _oldSep = r.separator;
    _phrases = List.of(r.phrases);
    _formatC.text = _custom ? r.dateFormat : '';
    _sepC.text = r.separator;
  }

  @override
  void dispose() {
    _formatC.dispose();
    _sepC.dispose();
    _phraseC.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String? get _formatErr => _custom ? dateFormatError(_formatC.text) : null;

  String? get _sepErr => _useSep ? separatorError(_sepC.text) : null;

  String? get _phraseErr {
    final t = _phraseC.text.trim();
    if (_phraseC.text.isEmpty) return null;
    if (t.isEmpty) return '글자를 적어 주세요';
    if (_phrases.contains(t)) return '이미 있는 문구입니다';
    return nameTextError(t);
  }

  bool get _valid => _formatErr == null && _sepErr == null;

  NameRules get _rules => NameRules(
    dateFormat: _custom ? _formatC.text : _format,
    dateAtFront: _atFront,
    suffixBeforeDate: _suffixFirst,
    useSeparator: _useSep,
    separator: _sepErr == null ? _sepC.text : _oldSep,
    phrases: _phrases,
  );

  void _addPhrase() {
    final t = _phraseC.text.trim();
    if (t.isEmpty || _phraseErr != null) return;
    setState(() {
      _phrases.add(t);
      _phraseC.clear();
    });
  }

  InputDecoration _deco(Dim d, {String? hint, String? error}) =>
      InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: TextStyle(fontSize: d.px(15), color: AppColors.textFaint),
        errorText: error,
        errorMaxLines: 2,
        errorStyle: TextStyle(fontSize: d.px(14)),
      );

  Widget _title(Dim d, String t) => Padding(
    padding: EdgeInsets.only(top: d.px(20), bottom: d.px(6)),
    child: Text(
      t,
      style: TextStyle(fontSize: d.px(18), fontWeight: FontWeight.w700),
    ),
  );

  Widget _faint(Dim d, String t) => Text(
    t,
    style: TextStyle(fontSize: d.px(14), color: AppColors.textFaint),
  );

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final s = widget.state;
    final base = s.nameFolderText() ?? '폴더이름';
    final suffix = s.nameSuffix.trim().isEmpty ? '_합침' : s.nameSuffix.trim();
    final exampleDate = formatDate(_now, _custom ? _formatC.text : _format);
    final r = _rules;
    String sample(bool suffixFirst) => composeAutoName(
      base: base,
      suffix: suffix,
      date: exampleDate,
      rules: r.copyWith(dateAtFront: false, suffixBeforeDate: suffixFirst),
    );

    // AlertDialog(scrollable) 는 내용을 IntrinsicWidth 로 감싸는데, ChoiceRow 의
    // LayoutBuilder 가 그것을 못 견딘다. 그래서 스크롤은 직접 둔다.
    return AlertDialog(
      title: Text(
        '이름 형식 설정',
        style: TextStyle(fontSize: d.px(22), fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: d.px(640),
        child: Scrollbar(
          controller: _scroll,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: EdgeInsets.only(right: d.px(18)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _title(d, '날짜 형식'),
                for (final f in NameRules.presets)
                  ChoiceRow(
                    key: ValueKey('fmt-$f'),
                    selected: !_custom && _format == f,
                    label: formatDate(_now, f),
                    note: f,
                    onTap: () => setState(() {
                      _custom = false;
                      _format = f;
                    }),
                  ),
                ChoiceRow(
                  key: const ValueKey('fmt-custom'),
                  selected: _custom,
                  label: '직접 입력',
                  onTap: () => setState(() => _custom = true),
                ),
                Padding(
                  padding: EdgeInsets.only(left: d.px(14), top: d.px(6)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        key: const ValueKey('fmt-field'),
                        controller: _formatC,
                        style: TextStyle(fontSize: d.px(17)),
                        decoration: _deco(
                          d,
                          hint:
                              '예: YYYY-MM-DD → ${formatDate(_now, 'YYYY-MM-DD')}',
                          error: _formatErr != null && _formatC.text.isNotEmpty
                              ? _formatErr
                              : null,
                        ),
                        onTap: () => setState(() => _custom = true),
                        onChanged: (_) => setState(() => _custom = true),
                      ),
                      SizedBox(height: d.px(4)),
                      _faint(d, 'YYYY 년 · MM 월 · DD 일 (M·D 는 앞에 0 없이)'),
                      if (_custom && _formatErr == null)
                        Padding(
                          padding: EdgeInsets.only(top: d.px(4)),
                          child: Text(
                            '예(오늘): $exampleDate',
                            style: TextStyle(
                              fontSize: d.px(16),
                              fontWeight: FontWeight.w600,
                              color: AppColors.primaryDark,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                _title(d, '날짜 자리 (자동 이름)'),
                ChoiceRow(
                  key: const ValueKey('pos-back'),
                  selected: !_atFront,
                  label: '폴더 이름 뒤',
                  onTap: () => setState(() => _atFront = false),
                ),
                ChoiceRow(
                  key: const ValueKey('pos-front'),
                  selected: _atFront,
                  label: '맨 앞',
                  onTap: () => setState(() => _atFront = true),
                ),
                _title(d, '날짜와 뒤에 붙일 말 순서 (자동 이름)'),
                Opacity(
                  opacity: _atFront ? 0.45 : 1,
                  child: IgnorePointer(
                    ignoring: _atFront,
                    child: Column(
                      children: [
                        ChoiceRow(
                          key: const ValueKey('ord-date-first'),
                          selected: !_suffixFirst,
                          label: '날짜 + 뒤에 붙일 말',
                          note: sample(false),
                          onTap: () => setState(() => _suffixFirst = false),
                        ),
                        ChoiceRow(
                          key: const ValueKey('ord-suffix-first'),
                          selected: _suffixFirst,
                          label: '뒤에 붙일 말 + 날짜',
                          note: sample(true),
                          onTap: () => setState(() => _suffixFirst = true),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_atFront) _faint(d, '날짜를 맨 앞에 두면 정할 필요가 없습니다'),
                _title(d, '사이 글자'),
                Row(
                  children: [
                    InkWell(
                      key: const ValueKey('sep-check'),
                      onTap: () => setState(() => _useSep = !_useSep),
                      borderRadius: BorderRadius.circular(d.px(8)),
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: d.px(4)),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IgnorePointer(
                              child: Checkbox(
                                value: _useSep,
                                onChanged: (_) {},
                              ),
                            ),
                            Text(
                              '사이에 글자 넣기',
                              style: TextStyle(fontSize: d.px(17)),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(width: d.px(12)),
                    SizedBox(
                      width: d.px(72),
                      child: TextField(
                        key: const ValueKey('sep-field'),
                        controller: _sepC,
                        enabled: _useSep,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: d.px(22),
                          fontWeight: FontWeight.w700,
                        ),
                        decoration: _deco(d).copyWith(
                          border: const OutlineInputBorder(),
                          contentPadding: EdgeInsets.symmetric(
                            vertical: d.px(8),
                          ),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    SizedBox(width: d.px(12)),
                    Flexible(
                      child: Text(
                        '예: sample${_useSep ? _sepC.text : ''}$exampleDate',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: d.px(15),
                          color: AppColors.textSub,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_sepErr != null)
                  Padding(
                    padding: EdgeInsets.only(top: d.px(4)),
                    child: Text(
                      _sepErr!,
                      style: TextStyle(
                        fontSize: d.px(14),
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                _title(d, '넣을 문구 (직접 짓기)'),
                _faint(d, '이름을 직접 지을 때 [+ 버튼]으로 넣는 문구'),
                SizedBox(height: d.px(6)),
                Wrap(
                  spacing: d.px(8),
                  runSpacing: d.px(8),
                  children: [
                    for (var i = 0; i < _phrases.length; i++)
                      Container(
                        key: ValueKey('phrase-$i'),
                        padding: EdgeInsets.only(left: d.px(14)),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEDF1F5),
                          borderRadius: BorderRadius.circular(d.px(22)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _phrases[i],
                              style: TextStyle(fontSize: d.px(17)),
                            ),
                            IconButton(
                              key: ValueKey('phrase-del-$i'),
                              tooltip: '지우기',
                              icon: Icon(Icons.close, size: d.px(20)),
                              onPressed: () =>
                                  setState(() => _phrases.removeAt(i)),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                SizedBox(height: d.px(8)),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('phrase-field'),
                        controller: _phraseC,
                        style: TextStyle(fontSize: d.px(17)),
                        decoration: _deco(
                          d,
                          hint: '예: _최종, _편집본',
                          error: _phraseErr,
                        ),
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _addPhrase(),
                      ),
                    ),
                    SizedBox(width: d.px(10)),
                    OutlineButton(
                      label: '추가',
                      icon: Icons.add,
                      onPressed:
                          _phraseC.text.trim().isEmpty || _phraseErr != null
                          ? null
                          : _addPhrase,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() {
            _load(NameRules.defaults);
            _phraseC.clear();
          }),
          child: Text('기본값으로', style: TextStyle(fontSize: d.px(17))),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('취소', style: TextStyle(fontSize: d.px(17))),
        ),
        FilledButton(
          onPressed: _valid
              ? () async {
                  await widget.state.setNameRules(_rules);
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
