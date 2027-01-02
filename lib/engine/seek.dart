import 'package:path/path.dart' as p;

/// 영상의 [start] 초부터 읽는 ffmpeg 인자.
///
/// 보통은 `-i` 앞의 `-ss` 만으로 정확하다(앞 키프레임부터 풀어 버린다).
/// 그런데 mts·ts·mpg 같은 방송·캠코더 형식은 파일에 키프레임 위치가 없어서
/// ffmpeg 이 아무 데나 내려앉고, **다음** 키프레임이 나올 때까지 그림이 없다
/// (실측: 키프레임 1초 간격에서 그림이 0.1~0.7초 늦게 시작, 소리는 제때).
/// 그런 형식은 [lead] 초 앞에서부터 읽고 필터로 정확한 시각부터 남긴다.
class SeekPlan {
  /// `-i` 앞에 놓을 `-ss` 값.
  final double seek;

  /// 읽은 뒤 버릴 앞부분(초). 0 이면 보통 방식.
  final double lead;

  const SeekPlan._(this.seek, this.lead);

  static const _noIndex = {
    '.mts', '.m2ts', '.m2t', '.ts', '.tp', '.trp', '.mpg', '.mpeg', '.vob',
  };

  /// 키프레임 사이가 이보다 먼 영상은 드물다(방송 0.5~2초, 화면 녹화 8~10초).
  static const double renderLead = 12;

  /// 미리보기는 빨라야 하므로 조금만 앞선다(캠코더는 0.5~1초).
  static const double previewLead = 3;

  factory SeekPlan(String path, double start, {double lead = renderLead}) {
    if (start <= 0 || !_noIndex.contains(p.extension(path).toLowerCase())) {
      return SeekPlan._(start, 0);
    }
    final l = start < lead ? start : lead;
    return SeekPlan._(start - l, l);
  }

  List<String> get inputArgs => ['-ss', seek.toStringAsFixed(3)];

  /// `-i` 앞에 놓아, 어떤 트랙이 들었는지 파일 앞부분을 더 멀리까지 보게 한다.
  ///
  /// 파일 앞에 목록이 없는 형식([_noIndex])은 처음 5MB 만 보고 정하는데, 화질이
  /// 아주 높으면 첫 장면만으로 5MB 를 넘어 소리 정보를 얻지 못한다.
  static List<String> probeArgs(String path) =>
      _noIndex.contains(p.extension(path).toLowerCase())
      ? const [
          '-probesize',
          kProbeSize,
          // 길이를 잴 때 파일 끝도 16MB 까지 본다(값은 64로 나눠 쓰인다). 기본
          // 250KB 로는 화질이 높으면 마지막 장면을 놓쳐 길이가 짧게 나온다.
          '-duration_probesize',
          '1073741824',
        ]
      : const [];

  /// 앞부분을 이만큼까지 본다(바이트). 대개 5초 분량에서 먼저 멈춘다.
  static const kProbeSize = '200000000';

  /// 입력 쪽 `-t` 로 줄 길이.
  double inputLength(double length) => length + lead;

  /// 영상 필터 맨 앞에 붙일 것(쉼표로 끝남). 필요 없으면 빈 글.
  ///
  /// [length] 를 주면 끝도 여기서 자른다. 입력 쪽 `-t` 는 첫 장면부터 재므로
  /// 첫 장면이 늦게 나오는 형식에서는 그만큼 더 읽는다.
  String video([double? length]) => lead <= 0
      ? ''
      : 'trim=start=${lead.toStringAsFixed(3)}'
            '${length == null ? '' : ':end=${(lead + length).toStringAsFixed(3)}'},'
            'setpts=PTS-${lead.toStringAsFixed(3)}/TB,';

  /// 소리 필터 맨 앞에 붙일 것(쉼표로 끝남).
  String get audio => lead <= 0
      ? ''
      : 'atrim=start=${lead.toStringAsFixed(3)},'
            'asetpts=PTS-${lead.toStringAsFixed(3)}/TB,';
}
