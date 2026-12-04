import 'dart:convert';

/// 이름에 붙일 날짜의 종류.
enum NameDate {
  none,

  /// 찍은 날짜: 모든 영상에 촬영 시각(영상 속 정보)이 있으면 그것, 하나라도
  /// 없으면 모두 수정한 날짜([찍은 날짜순] 정렬과 같은 규칙, [shotTimes]).
  shot,

  /// 수정한 날짜(파일 날짜). PC로 복사해도 대개 그대로 남는다.
  modified,
}

/// 파일 이름에 날짜·폴더 이름·문구를 붙이는 규칙. 설정 창에서 바꾸고 기억한다.
class NameRules {
  /// 날짜 형식. YYYY·YY·MM·M·DD·D 를 숫자로 바꾼다(대소문자 상관없음).
  final String dateFormat;

  /// 자동 이름에서 날짜를 맨 앞에 둘지(기본은 맨 뒤).
  final bool dateAtFront;

  /// 맨 뒤에 둘 때 '뒤에 붙일 말' 을 날짜보다 앞에 둘지(기본은 날짜 + 뒤에 붙일 말).
  final bool suffixBeforeDate;

  /// 이어 붙일 때 사이에 글자를 넣을지와 그 글자.
  final bool useSeparator;
  final String separator;

  /// 직접 이름을 지을 때 누르면 들어가는 문구들(0개도 된다).
  final List<String> phrases;

  const NameRules({
    this.dateFormat = 'YYYYMMDD',
    this.dateAtFront = false,
    this.suffixBeforeDate = false,
    this.useSeparator = true,
    this.separator = '_',
    this.phrases = const ['_수정', '_통합'],
  });

  static const defaults = NameRules();

  /// 고를 수 있는 날짜 형식(그 밖은 직접 입력).
  static const presets = [
    'YYYYMMDD',
    'YYYY-MM-DD',
    'YYYY.MM.DD',
    'YYMMDD',
    'YYYY년 M월 D일',
  ];

  /// 실제로 쓰는 사이 글자(끄면 빈 글자).
  String get sep => useSeparator ? separator : '';

  NameRules copyWith({
    String? dateFormat,
    bool? dateAtFront,
    bool? suffixBeforeDate,
    bool? useSeparator,
    String? separator,
    List<String>? phrases,
  }) => NameRules(
    dateFormat: dateFormat ?? this.dateFormat,
    dateAtFront: dateAtFront ?? this.dateAtFront,
    suffixBeforeDate: suffixBeforeDate ?? this.suffixBeforeDate,
    useSeparator: useSeparator ?? this.useSeparator,
    separator: separator ?? this.separator,
    phrases: phrases ?? this.phrases,
  );

  String toJsonString() => jsonEncode({
    'dateFormat': dateFormat,
    'dateAtFront': dateAtFront,
    'suffixBeforeDate': suffixBeforeDate,
    'useSeparator': useSeparator,
    'separator': separator,
    'phrases': phrases,
  });

  /// 깨졌거나 없는 값은 기본값.
  static NameRules fromJsonString(String? s) {
    if (s == null || s.isEmpty) return defaults;
    try {
      final m = jsonDecode(s);
      if (m is! Map) return defaults;
      final fmt = m['dateFormat'];
      final sep = m['separator'];
      final ph = m['phrases'];
      return NameRules(
        dateFormat: fmt is String && dateFormatError(fmt) == null
            ? fmt
            : defaults.dateFormat,
        dateAtFront: m['dateAtFront'] == true,
        suffixBeforeDate: m['suffixBeforeDate'] == true,
        useSeparator: m['useSeparator'] != false,
        separator: sep is String && separatorError(sep) == null
            ? sep
            : defaults.separator,
        phrases: ph is List
            ? [
                for (final x in ph)
                  if (x is String &&
                      x.trim().isNotEmpty &&
                      nameTextError(x) == null)
                    x,
              ]
            : defaults.phrases,
      );
    } on Object {
      return defaults;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is NameRules && other.toJsonString() == toJsonString();

  @override
  int get hashCode => toJsonString().hashCode;
}

/// 파일 이름에 쓸 수 없는 글자.
const String kBadNameChars = r'\/:*?"<>|';

/// 이름에 넣을 글자로 괜찮은지. 문제가 있으면 이유.
String? nameTextError(String s) {
  for (final ch in kBadNameChars.split('')) {
    if (s.contains(ch)) return '파일 이름에 쓸 수 없는 글자($ch)가 있습니다';
  }
  return null;
}

/// 사이 글자로 괜찮은지(1~3글자, 이름에 쓸 수 있는 글자).
String? separatorError(String s) {
  if (s.isEmpty || s.length > 3) return '1~3글자로 적어 주세요';
  if (s.trim().isEmpty && s != ' ') return '1~3글자로 적어 주세요';
  return nameTextError(s);
}

final RegExp _token = RegExp(r'YYYY|YY|MM|M|DD|D', caseSensitive: false);

/// 날짜 형식으로 괜찮은지. 년·월·일 중 하나는 있어야 한다.
String? dateFormatError(String f) {
  if (f.trim().isEmpty) return '형식을 적어 주세요';
  if (!_token.hasMatch(f)) return 'YYYY(년)·MM(월)·DD(일) 중 하나는 넣어 주세요';
  return nameTextError(f);
}

/// [d] 를 [format] 으로. YYYY=2026, YY=26, MM=04, M=4, DD=09, D=9.
String formatDate(DateTime d, String format) {
  String two(int v) => v.toString().padLeft(2, '0');
  return format.replaceAllMapped(_token, (m) {
    switch (m[0]!.toUpperCase()) {
      case 'YYYY':
        return '${d.year}';
      case 'YY':
        return two(d.year % 100);
      case 'MM':
        return two(d.month);
      case 'M':
        return '${d.month}';
      case 'DD':
        return two(d.day);
      default:
        return '${d.day}';
    }
  });
}

/// 여러 영상의 날짜를 이름에 넣을 글자로. 모두 같은 날이면 그 날 하나,
/// 여러 날에 걸치면 첫날-끝날(형식에 '-' 가 있으면 '~' 로 잇는다). 없으면 null.
String? dateLabel(Iterable<DateTime> dates, String format) {
  final days = {
    for (final d in dates) DateTime(d.year, d.month, d.day),
  }.toList()..sort();
  if (days.isEmpty) return null;
  final a = formatDate(days.first, format);
  if (days.length == 1 || days.first == days.last) return a;
  final b = formatDate(days.last, format);
  if (a == b) return a;
  final link = format.contains('-') ? '~' : '-';
  return '$a$link$b';
}

/// 조각들을 이어 붙인다. 빈 조각은 빼고, 사이 글자는 이미 맞닿아 있으면 또 넣지 않는다.
String joinNameParts(List<String?> parts, NameRules r) {
  final sep = r.sep;
  final out = StringBuffer();
  for (final raw in parts) {
    final part = raw ?? '';
    if (part.isEmpty) continue;
    final s = out.toString();
    if (s.isNotEmpty &&
        sep.isNotEmpty &&
        !s.endsWith(sep) &&
        !part.startsWith(sep)) {
      out.write(sep);
    }
    out.write(part);
  }
  return out.toString();
}

/// 자동 이름: 폴더 이름 + 뒤에 붙일 말 + 날짜(규칙에 따라 순서·자리).
String composeAutoName({
  required String base,
  required String suffix,
  String? date,
  required NameRules rules,
}) {
  if (date == null || date.isEmpty) return joinNameParts([base, suffix], rules);
  if (rules.dateAtFront) return joinNameParts([date, base, suffix], rules);
  return rules.suffixBeforeDate
      ? joinNameParts([base, suffix, date], rules)
      : joinNameParts([base, date, suffix], rules);
}

/// 직접 짓는 이름에 [token] 을 커서 자리([start]~[end] 를 바꿈)에 넣는다.
/// 앞뒤 글자와 맞닿으면 사이 글자를 넣는다. 바로 앞에 이미 같은 것이 있으면
/// (같은 자리에서 또 누름) 넣지 않는다. 새 글자와 커서 자리를 돌려준다.
({String text, int cursor}) insertNameToken(
  String text,
  int start,
  int end,
  String token,
  NameRules r,
) {
  if (start < 0 || start > text.length) start = text.length;
  if (end < start || end > text.length) end = start;
  if (token.isEmpty) return (text: text, cursor: end);
  final sep = r.sep;
  final before = text.substring(0, start);
  final after = text.substring(end);
  // 같은 자리에서 또 누른 경우: 커서 바로 앞이 이미 그것이면 그대로.
  if (start == end && before.endsWith(token)) {
    return (text: text, cursor: start);
  }
  var ins = token;
  if (sep.isNotEmpty) {
    if (before.isNotEmpty && !before.endsWith(sep) && !ins.startsWith(sep)) {
      ins = '$sep$ins';
    }
    if (after.isNotEmpty && !after.startsWith(sep) && !ins.endsWith(sep)) {
      ins = '$ins$sep';
    }
  }
  // 사이 글자를 붙인 뒤에 보면 이미 같은 것이 있을 수도 있다.
  if (start == end && before.endsWith(ins.trimRight())) {
    return (text: text, cursor: start);
  }
  final out = '$before$ins$after';
  // 뒤쪽 사이 글자 앞에 커서를 둔다(이어서 누르면 그 자리에 들어간다).
  final trailing = ins.endsWith(sep) && sep.isNotEmpty && after.isNotEmpty
      ? sep.length
      : 0;
  return (text: out, cursor: before.length + ins.length - trailing);
}
