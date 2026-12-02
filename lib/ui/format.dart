/// 1:23 또는 1:23.4 (정밀). 한 시간이 넘으면 1:02:03.
String formatClock(double sec, {bool precise = false}) {
  if (sec < 0) sec = 0;
  final tenth = (sec * 10).floor();
  final total = tenth ~/ 10;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final base = h > 0
      ? '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}'
      : '$m:${s.toString().padLeft(2, '0')}';
  return precise ? '$base.${tenth % 10}' : base;
}

/// 넘김 단위 글자: 0.1초, 30초, 2.5초, 1분, 1분 30초, 10분, 1시간.
String formatStep(double sec) {
  String num(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  if (sec < 60) return '${num(sec)}초';
  final total = sec.round();
  if (total < 3600) {
    final m = total ~/ 60, s = total % 60;
    return s == 0 ? '$m분' : '$m분 $s초';
  }
  final h = total ~/ 3600, m = (total % 3600) ~/ 60;
  return m == 0 ? '$h시간' : '$h시간 $m분';
}
