import 'package:flutter/material.dart';

import '../theme.dart';

/// 섹션 카드. 화면이 세로로 길게 흐르는 구조라 구획이 뚜렷해야 한다.
class SectionCard extends StatelessWidget {
  final String? stepNumber;
  final String title;
  final Widget? trailing;
  final Widget child;
  final EdgeInsets? padding;

  const SectionCard({
    super.key,
    this.stepNumber,
    required this.title,
    this.trailing,
    required this.child,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(d.radius),
        border: Border.all(color: AppColors.border),
      ),
      padding: padding ?? EdgeInsets.all(d.sectionPad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (stepNumber != null) ...[
                Container(
                  width: d.px(36),
                  height: d.px(36),
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: AppColors.primary,
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    stepNumber!,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: d.px(19),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                SizedBox(width: d.px(12)),
              ],
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          SizedBox(height: d.px(18)),
          child,
        ],
      ),
    );
  }
}

/// 큼직한 주 버튼.
class BigButton extends StatelessWidget {
  final String label;
  final String? sublabel;
  final IconData? icon;
  final VoidCallback? onPressed;
  final Color color;
  final bool expanded;

  const BigButton({
    super.key,
    required this.label,
    this.sublabel,
    this.icon,
    required this.onPressed,
    this.color = AppColors.primary,
    this.expanded = true,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final enabled = onPressed != null;

    final btn = Material(
      color: enabled ? color : const Color(0xFFC9CFD6),
      borderRadius: BorderRadius.circular(d.radius),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(d.radius),
        child: Container(
          height: sublabel == null ? d.buttonHeight : d.bigButtonHeight,
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(horizontal: d.px(28)),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, color: Colors.white, size: d.px(28)),
                SizedBox(width: d.px(12)),
              ],
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: sublabel == null ? d.px(21) : d.px(24),
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                  if (sublabel != null) ...[
                    SizedBox(height: d.px(4)),
                    Text(
                      sublabel!,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.92),
                        fontSize: d.px(15),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );

    return expanded ? SizedBox(width: double.infinity, child: btn) : btn;
  }
}

/// 보조 버튼 (테두리형).
class OutlineButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final Color? color;

  /// 있으면 글자 뒤에 [?] 를 붙이고, 마우스를 올리면 이 설명을 띄운다.
  final String? help;

  /// 아이콘만 이 색으로(글자는 기본색). 눈에 덜 띄게 구분만 할 때.
  final Color? iconColor;

  /// 한 줄에 여럿 놓는 보조 버튼용 작은 크기.
  final bool compact;

  const OutlineButton({
    super.key,
    required this.label,
    this.icon,
    required this.onPressed,
    this.color,
    this.help,
    this.iconColor,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final c = color ?? AppColors.text;
    final enabled = onPressed != null;

    final button = Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(d.radius),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(d.radius),
        child: Container(
          height: compact ? d.px(42) : d.tapMin,
          padding: EdgeInsets.symmetric(horizontal: d.px(compact ? 14 : 18)),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(d.radius),
            border: Border.all(
              color: enabled ? AppColors.borderStrong : AppColors.border,
              width: 1.5,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: d.px(compact ? 19 : 21),
                  color: enabled ? (iconColor ?? c) : AppColors.textFaint,
                ),
                SizedBox(width: d.px(compact ? 6 : 8)),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: d.px(compact ? 16 : 17),
                  fontWeight: compact ? FontWeight.w500 : FontWeight.w600,
                  color: enabled ? c : AppColors.textFaint,
                ),
              ),
              if (help != null) ...[
                SizedBox(width: d.px(compact ? 6 : 8)),
                const HelpMark(),
              ],
            ],
          ),
        ),
      ),
    );
    final h = help;
    return h == null
        ? button
        : HelpTooltip(
            message: h,
            title: label,
            targetHeight: compact ? 42 : 52,
            child: button,
          );
  }
}

/// 선택지 한 줄.
///
/// 라디오 버튼 대신 줄 전체를 누를 수 있는 큰 영역으로 만든다.
/// 작은 동그라미를 정확히 클릭하게 하면 실패율이 높다.
///
/// [note] 에는 항상 "원본이 실제로 어떤가"에 대한 답이 들어간다.
class ChoiceRow extends StatelessWidget {
  final bool selected;
  final String label;
  final String? value;
  final String? note;
  final String? badge;
  final Color? badgeColor;
  final VoidCallback onTap;

  const ChoiceRow({
    super.key,
    required this.selected,
    required this.label,
    this.value,
    this.note,
    this.badge,
    this.badgeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return Material(
      color: selected ? AppColors.primaryLight : Colors.transparent,
      borderRadius: BorderRadius.circular(d.px(10)),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(d.px(10)),
        child: Container(
          constraints: BoxConstraints(minHeight: d.tapMin),
          padding: EdgeInsets.symmetric(
            horizontal: d.px(14),
            vertical: d.px(10),
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(d.px(10)),
            border: Border.all(
              color: selected ? AppColors.primary : Colors.transparent,
              width: 2,
            ),
          ),
          // 창 최소 크기가 화면에 따라 작아질 수 있으므로 폭에 따라 배치를 바꾼다.
          // 좁을 때 한 줄로 밀어 넣으면 글자가 잘리거나 넘친다.
          child: LayoutBuilder(
            builder: (context, c) {
              final wide = c.maxWidth >= d.px(520);
              return Row(
                crossAxisAlignment: wide
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: selected ? AppColors.primary : AppColors.textFaint,
                    size: d.px(24),
                  ),
                  SizedBox(width: d.px(12)),
                  Expanded(
                    child: wide
                        ? Row(children: _wideParts(d))
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: _labelValueBadge(d, tight: true)),
                              if (note != null) ...[
                                SizedBox(height: d.px(3)),
                                Text(
                                  note!,
                                  style: TextStyle(
                                    fontSize: d.px(14),
                                    color: AppColors.textSub,
                                  ),
                                ),
                              ],
                            ],
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  List<Widget> _wideParts(Dim d) => [
    ..._labelValueBadge(d, tight: false),
    if (note != null)
      Expanded(
        child: Text(
          note!,
          style: TextStyle(fontSize: d.px(15), color: AppColors.textSub),
        ),
      )
    else
      const Spacer(),
  ];

  List<Widget> _labelValueBadge(Dim d, {required bool tight}) => [
    // '그대로 이어붙이기' 처럼 긴 항목이 두 줄로 접히지 않을 만큼 넓게.
    // 좁은 창에서는 고정폭을 포기하고 남는 만큼만 쓴다.
    if (tight)
      Flexible(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: d.px(17),
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: AppColors.text,
          ),
        ),
      )
    else
      SizedBox(
        width: d.px(200),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: d.px(18),
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: AppColors.text,
          ),
        ),
      ),
    if (value != null && value!.isNotEmpty) ...[
      SizedBox(width: d.px(10)),
      tight
          ? Text(
              value!,
              style: TextStyle(
                fontSize: d.px(16),
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            )
          : SizedBox(
              width: d.px(120),
              child: Text(
                value!,
                style: TextStyle(
                  fontSize: d.px(17),
                  fontWeight: FontWeight.w600,
                  color: AppColors.text,
                ),
              ),
            ),
    ],
    if (badge != null) ...[
      SizedBox(width: d.px(8)),
      Container(
        padding: EdgeInsets.symmetric(horizontal: d.px(9), vertical: d.px(3)),
        decoration: BoxDecoration(
          color: badgeColor ?? AppColors.successLight,
          borderRadius: BorderRadius.circular(d.px(6)),
        ),
        child: Text(
          badge!,
          style: TextStyle(
            fontSize: d.px(14),
            fontWeight: FontWeight.w700,
            color: badgeColor == null ? AppColors.success : Colors.white,
          ),
        ),
      ),
      SizedBox(width: d.px(10)),
    ],
  ];
}

/// 알림 띠.
class NoticeBar extends StatelessWidget {
  final IconData icon;
  final String message;
  final String? detail;
  final Color color;
  final Color background;

  const NoticeBar({
    super.key,
    required this.icon,
    required this.message,
    this.detail,
    required this.color,
    required this.background,
  });

  factory NoticeBar.info(String message, {String? detail}) => NoticeBar(
    icon: Icons.info_outline,
    message: message,
    detail: detail,
    color: AppColors.primary,
    background: AppColors.primaryLight,
  );

  factory NoticeBar.caution(String message, {String? detail}) => NoticeBar(
    icon: Icons.warning_amber_rounded,
    message: message,
    detail: detail,
    color: AppColors.warning,
    background: AppColors.warningLight,
  );

  factory NoticeBar.error(String message, {String? detail}) => NoticeBar(
    icon: Icons.error_outline,
    message: message,
    detail: detail,
    color: AppColors.danger,
    background: AppColors.dangerLight,
  );

  factory NoticeBar.success(String message, {String? detail}) => NoticeBar(
    icon: Icons.check_circle_outline,
    message: message,
    detail: detail,
    color: AppColors.success,
    background: AppColors.successLight,
  );

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: d.px(16), vertical: d.px(13)),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(d.px(10)),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: d.px(24)),
          SizedBox(width: d.px(12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: TextStyle(
                    fontSize: d.px(17),
                    fontWeight: FontWeight.w600,
                    color: AppColors.text,
                  ),
                ),
                if (detail != null) ...[
                  SizedBox(height: d.px(3)),
                  Text(
                    detail!,
                    style: TextStyle(
                      fontSize: d.px(15),
                      color: AppColors.textSub,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 요약 표의 한 줄. 라벨 - 값 - 비고
class SummaryRow extends StatelessWidget {
  final String label;
  final String value;
  final String? note;
  final Color? valueColor;
  final bool emphasize;

  const SummaryRow({
    super.key,
    required this.label,
    required this.value,
    this.note,
    this.valueColor,
    this.emphasize = false,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: d.px(6)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          SizedBox(
            width: d.px(110),
            child: Text(
              label,
              style: TextStyle(fontSize: d.px(16), color: AppColors.textSub),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: emphasize ? d.px(24) : d.px(18),
              fontWeight: FontWeight.w700,
              color: valueColor ?? AppColors.text,
            ),
          ),
          if (note != null) ...[
            SizedBox(width: d.px(12)),
            Expanded(
              child: Text(
                note!,
                style: TextStyle(fontSize: d.px(15), color: AppColors.textSub),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 한글 낱말이 줄 끝에서 글자 단위로 잘리지 않게, 낱말 안 글자 사이에
/// [다시 찾기] 를 눌렀는데 아직 원본이 없을 때.
void showStillMissing(BuildContext context, {bool gone = true}) {
  final d = Dim.of(context);
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          gone ? '아직 원본 영상을 찾을 수 없습니다.' : '아직 영상을 읽을 수 없습니다.',
          style: TextStyle(fontSize: d.px(17)),
        ),
        backgroundColor: AppColors.danger,
      ),
    );
}

/// 줄바꿈 금지 문자(U+2060)를 넣는다. 줄은 띄어쓰기에서만 바뀐다.
String keepWords(String s) =>
    s.replaceAllMapped(RegExp(r'(?<=\S)(?=\S)'), (_) => '\u2060');

/// 버튼에 마우스를 올리면 뜨는 설명 카드. 굵은 제목 + 짧은 줄 목록.
/// [message] 는 줄마다 '\n' 으로 나눈다(한 줄이 한 문장).
class HelpTooltip extends StatelessWidget {
  final String message;
  final String? title;
  final Widget child;

  /// 버튼 높이(논리 px, 배율 적용 전). 설명은 버튼 위아래 바깥에 떠서
  /// 버튼을 가리지 않는다.
  final double targetHeight;

  const HelpTooltip({
    super.key,
    required this.message,
    required this.child,
    this.title,
    this.targetHeight = 52,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    final lines = message
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final body = TextStyle(
      fontSize: d.px(16),
      color: AppColors.text,
      height: 1.45,
    );
    final card = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null) ...[
          Text(
            title!,
            style: TextStyle(
              fontSize: d.px(16),
              fontWeight: FontWeight.w700,
              color: AppColors.text,
            ),
          ),
          SizedBox(height: d.px(8)),
        ],
        for (var i = 0; i < lines.length; i++) ...[
          if (i > 0) SizedBox(height: d.px(6)),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.only(top: d.px(9), right: d.px(10)),
                child: Container(
                  width: d.px(5),
                  height: d.px(5),
                  decoration: const BoxDecoration(
                    color: AppColors.textFaint,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              Flexible(child: Text(keepWords(lines[i]), style: body)),
            ],
          ),
        ],
      ],
    );
    return Tooltip(
      richMessage: WidgetSpan(child: card),
      waitDuration: const Duration(milliseconds: 400),
      showDuration: const Duration(seconds: 20),
      preferBelow: true,
      // 버튼 가운데에서 이만큼 떨어져 뜬다: 버튼 높이의 반 + 틈.
      // 아래에 자리가 없으면 위로 뜨는데, 그때도 같은 거리라 가리지 않는다.
      verticalOffset: d.px(targetHeight / 2 + 8),
      constraints: BoxConstraints(maxWidth: d.px(560)),
      padding: EdgeInsets.fromLTRB(d.px(18), d.px(14), d.px(20), d.px(14)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(d.px(10)),
        border: Border.all(color: AppColors.border),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1A000000),
            blurRadius: 16,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: MouseRegion(cursor: SystemMouseCursors.help, child: child),
    );
  }
}

/// 버튼 안 글자 뒤에 붙는 작은 네모 [?]. 설명이 있다는 표시.
class HelpMark extends StatelessWidget {
  final Color color;

  const HelpMark({super.key, this.color = AppColors.textFaint});

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return Container(
      width: d.px(20),
      height: d.px(20),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: 0.7), width: 1.3),
        borderRadius: BorderRadius.circular(d.px(4)),
      ),
      child: Text(
        '?',
        style: TextStyle(
          fontSize: d.px(13),
          fontWeight: FontWeight.w800,
          color: color,
          height: 1,
        ),
      ),
    );
  }
}

/// 도움말 문구(메인 창·편집 창 공용). 한 줄에 한 문장, 짧게.
class HelpTexts {
  // 메인 창(모든 영상)과 편집 창(이 영상)은 같은 틀로 쓴다:
  // 무엇을 찾는지 → 기준 → 찾은 뒤 할 수 있는 것.
  static const stillsAll =
      '모든 영상에서 화면이 멈춰 있거나 검은 곳을 찾습니다\n'
      '찾는 기준(10초·30초·5분)보다 길게 이어진 곳만 찾습니다\n'
      '찾은 곳은 영상마다 열어서 빼거나 8배 빠르게 넘깁니다';
  static const stillsOne =
      '이 영상에서 화면이 멈춰 있거나 검은 곳을 찾습니다\n'
      '찾는 기준보다 길게 이어진 곳만 찾습니다\n'
      '찾은 곳을 체크해서 한 번에 빼거나 8배 빠르게 넘깁니다';
  static const autoTrimAll =
      '모든 영상의 맨 처음과 맨 끝에 있는 검은 화면·멈춘 화면을 뺍니다\n'
      '가운데는 건드리지 않습니다\n'
      '끝나고 아래에 뜨는 알림의 [되돌리기]로 원래대로 돌릴 수 있습니다';
  static const autoTrimOne =
      '이 영상의 맨 처음과 맨 끝에 있는 검은 화면·멈춘 화면을 뺍니다\n'
      '가운데는 건드리지 않습니다\n'
      "뺀 곳은 타임라인에 '빠짐'으로 보이고 [되돌리기]로 원래대로 돌릴 수 있습니다";
}
