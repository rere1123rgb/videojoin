part of 'settings_panel.dart';

/// 자동 이름에 날짜를 붙일지 고르는 줄. 둘 중 하나만 고른다(둘 다 끄면 날짜 없음).
class _NameDateOptions extends StatelessWidget {
  final AppState state;

  const _NameDateOptions({required this.state});

  /// 지금 영상들의 날짜가 여러 날에 걸치는지.
  bool _multiDay(NameDate kind) {
    final times = kind == NameDate.shot
        ? shotTimes(state.clips)
        : [
            for (final c in state.clips)
              if (c.spec.ok) c.spec.fileModified,
          ];
    final days = {for (final t in times) DateTime(t.year, t.month, t.day)};
    return days.length > 1;
  }

  /// 찍은 날짜인데 촬영 시각이 없는 영상이 있어 수정한 날짜로 대신하는가.
  bool get _shotFallback =>
      state.clips.any((c) => c.spec.ok && c.spec.metaCreationTime == null);

  Widget _row(BuildContext context, NameDate kind, String name) {
    final d = Dim.of(context);
    final on = state.autoNameDate == kind;
    final now = state.nameDateText(kind);
    final fallback = kind == NameDate.shot && _shotFallback
        ? '\n촬영 시각이 없는 영상이 있어서 수정한 날짜를 붙입니다'
        : '';
    final note = now == null
        ? '영상을 넣으면 보입니다'
        : '${_multiDay(kind) ? '여러 날' : '넣으면'}: $now$fallback';
    return InkWell(
      key: ValueKey('name-date-${kind.name}'),
      onTap: () => state.setAutoNameDate(on ? NameDate.none : kind),
      borderRadius: BorderRadius.circular(d.px(8)),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: d.px(2), horizontal: d.px(2)),
        child: Row(
          children: [
            IgnorePointer(
              child: Checkbox(value: on, onChanged: (_) {}),
            ),
            SizedBox(width: d.px(4)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$name 붙이기',
                    style: TextStyle(
                      fontSize: d.px(17),
                      fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  Text(
                    note,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: d.px(14),
                      color: AppColors.textFaint,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _row(context, NameDate.shot, '찍은 날짜'),
        _row(context, NameDate.modified, '수정한 날짜'),
        SizedBox(height: d.px(4)),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlineButton(
            label: '형식 설정',
            icon: Icons.tune,
            onPressed: () => showNameRulesDialog(context, state),
          ),
        ),
      ],
    );
  }
}
