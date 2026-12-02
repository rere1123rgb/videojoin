import 'ffmpeg_tools.dart';
import 'planner.dart';

/// 이 컴퓨터에서 실제로 쓸 수 있는 하드웨어 인코더.
///
/// `ffmpeg -encoders` 목록에 이름이 있다고 해서 쓸 수 있는 게 아니다.
/// NVIDIA 드라이버가 없어도 h264_nvenc 는 목록에 뜬다. 그래서 1프레임짜리
/// 더미 인코딩을 실제로 돌려보고 성공한 것만 쓸 수 있다고 판단한다.
/// 0.5초면 끝나고, 이걸 안 하면 사용자가 "만들기"를 누른 뒤에야 실패한다.
class EncoderSupport {
  final bool h264Nvenc;
  final bool hevcNvenc;
  final bool h264Qsv;
  final bool hevcQsv;
  final bool h264Amf;
  final bool hevcAmf;

  const EncoderSupport({
    this.h264Nvenc = false,
    this.hevcNvenc = false,
    this.h264Qsv = false,
    this.hevcQsv = false,
    this.h264Amf = false,
    this.hevcAmf = false,
  });

  bool get anyGpu => h264Nvenc || h264Qsv || h264Amf;

  /// 사람에게 보여줄 가속 장치 이름.
  String get gpuLabel {
    if (h264Nvenc) return 'NVIDIA';
    if (h264Qsv) return 'Intel';
    if (h264Amf) return 'AMD';
    return '';
  }

  /// 주어진 코덱에 대해 쓸 인코더 이름.
  /// GPU 를 못 쓰거나 꺼져 있으면 CPU 인코더로 떨어진다.
  String encoderFor(CodecChoice codec, {required bool preferGpu}) {
    if (preferGpu) {
      if (codec == CodecChoice.h264) {
        if (h264Nvenc) return 'h264_nvenc';
        if (h264Qsv) return 'h264_qsv';
        if (h264Amf) return 'h264_amf';
      } else {
        if (hevcNvenc) return 'hevc_nvenc';
        if (hevcQsv) return 'hevc_qsv';
        if (hevcAmf) return 'hevc_amf';
      }
    }
    return codec == CodecChoice.h264 ? 'libx264' : 'libx265';
  }

  bool isGpuEncoder(String name) => !name.startsWith('lib');

  static EncoderSupport? _cached;

  static Future<EncoderSupport> detect(
    FFTools tools, {
    bool force = false,
  }) async {
    if (_cached != null && !force) return _cached!;

    // 먼저 빌드에 포함돼 있는지 확인. 없는 인코더는 테스트할 필요도 없다.
    final list = await runCaptured(tools.ffmpegPath, [
      '-hide_banner',
      '-encoders',
    ], timeout: const Duration(seconds: 20));
    final available = list.stdout;

    Future<bool> check(String name) async {
      if (!available.contains(name)) return false;
      return _testEncode(tools, name);
    }

    // NVENC 이 되면 QSV/AMF 는 굳이 테스트하지 않는다. 우선순위가 이미 정해져 있고
    // 실패하는 테스트는 몇 초씩 걸리기도 한다.
    final nv = await check('h264_nvenc');
    final qsv = nv ? false : await check('h264_qsv');
    final amf = (nv || qsv) ? false : await check('h264_amf');

    final nvH = nv ? await check('hevc_nvenc') : false;
    final qsvH = qsv ? await check('hevc_qsv') : false;
    final amfH = amf ? await check('hevc_amf') : false;

    _cached = EncoderSupport(
      h264Nvenc: nv,
      hevcNvenc: nvH,
      h264Qsv: qsv,
      hevcQsv: qsvH,
      h264Amf: amf,
      hevcAmf: amfH,
    );
    return _cached!;
  }

  static Future<bool> _testEncode(FFTools tools, String encoder) async {
    final res = await runCaptured(tools.ffmpegPath, [
      '-hide_banner',
      '-nostdin',
      '-f',
      'lavfi',
      '-i',
      'color=c=black:s=320x240:r=30:d=0.1',
      '-c:v',
      encoder,
      '-frames:v',
      '1',
      '-f',
      'null',
      '-',
    ], timeout: const Duration(seconds: 25));
    return res.ok;
  }
}
