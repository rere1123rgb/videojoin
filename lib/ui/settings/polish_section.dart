part of 'settings_panel.dart';

/// 더 다듬기: 소리 크기·바람 소리·흔들림. 접고 펼 수 있고(기본 펼침),
/// 접어도 켠 것이 있으면 제목 옆에 요약이 보인다.
class PolishSection extends StatelessWidget {
  final AppState state;

  const PolishSection({super.key, required this.state});

  /// 켜 둔 항목 이름. 접었을 때 제목 옆에 붙인다('소리 크기 · 흔들림 켬').
  static String summaryOf(Polish p) {
    final names = [
      if (p.loudness) '소리 크기',
      if (p.wind) '바람 소리',
      if (p.stabilize) '흔들림',
    ];
    return names.isEmpty ? '' : '${names.join(' · ')} 켬';
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final open = state.polishOpen;
    final pol = state.polish;
    final summary = summaryOf(pol);
    final on = pol.any;
    // 다른 설정(흰 카드)과 구분되게: 옅은 회색 바탕 + 왼쪽 굵은 줄. 강조하지는 않는다.
    // 한쪽만 있는 테두리에는 둥근 모서리를 줄 수 없어서 바깥에서 둥글게 자른다.
    return Material(
      color: AppColors.surface2,
      borderRadius: BorderRadius.circular(d.radius),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: on ? AppColors.primary : AppColors.borderStrong,
              width: d.px(5),
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              key: const ValueKey('polish-header'),
              onTap: () => state.setPolishOpen(!open),
              borderRadius: BorderRadius.circular(d.radius),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: d.px(14),
                  vertical: d.px(10),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: d.px(12),
                        runSpacing: d.px(2),
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Icon(
                            Icons.auto_fix_normal,
                            size: d.px(22),
                            color: AppColors.textSub,
                          ),
                          Text(
                            '영상·소리 보정',
                            style: TextStyle(
                              fontSize: d.px(19),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (!open && summary.isNotEmpty)
                            Text(
                              summary,
                              style: TextStyle(
                                fontSize: d.px(16),
                                fontWeight: FontWeight.w700,
                                color: AppColors.primary,
                              ),
                            ),
                          Text(
                            '필요할 때만 켜세요',
                            style: TextStyle(
                              fontSize: d.px(15),
                              color: AppColors.textSub,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      open ? Icons.expand_less : Icons.expand_more,
                      size: d.px(30),
                      color: AppColors.textSub,
                    ),
                  ],
                ),
              ),
            ),
            if (open) ...[
              _CheckRow(
                on: pol.loudness,
                title: '소리 크기 맞추기',
                note: '영상마다 다른 소리 크기를 비슷하게 맞춥니다',
                onTap: () =>
                    state.setPolish(pol.copyWith(loudness: !pol.loudness)),
              ),
              _CheckRow(
                on: pol.wind,
                title: '바람 소리 줄이기',
                note: '바람이 마이크에 부딪히는 웅웅 소리를 줄입니다',
                onTap: () => state.setPolish(pol.copyWith(wind: !pol.wind)),
              ),
              _CheckRow(
                on: pol.stabilize,
                title: '흔들림 줄이기',
                note: '손에 들고 찍어 흔들린 화면을 덜 흔들리게 잡아 줍니다',
                caution: '만드는 시간이 몇 배로 늘고, 화면 가장자리가 조금 잘립니다',
                onTap: () =>
                    state.setPolish(pol.copyWith(stabilize: !pol.stabilize)),
              ),
              SizedBox(height: d.px(4)),
            ],
          ],
        ),
      ),
    );
  }
}
