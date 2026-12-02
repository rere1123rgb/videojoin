import 'package:flutter_test/flutter_test.dart';
import 'package:videojoin/ui/format.dart';

void main() {
  test('넘김 단위 글자', () {
    expect(formatStep(0.1), '0.1초');
    expect(formatStep(1), '1초');
    expect(formatStep(2.5), '2.5초');
    expect(formatStep(30), '30초');
    expect(formatStep(60), '1분');
    expect(formatStep(90), '1분 30초');
    expect(formatStep(600), '10분');
    expect(formatStep(3600), '1시간');
  });
}
