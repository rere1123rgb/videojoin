import '../engine/models.dart';
import '../engine/planner.dart';

enum QueuedStatus {
  waiting('대기 중'),
  running('만드는 중'),
  done('완료'),
  failed('실패'),
  skipped('중지됨'),

  /// 지난번 작업을 되살렸는데 원본 영상이 없거나 읽을 수 없다. 찾으면
  /// [QueuedJob.missingFrom] 으로 돌아간다.
  missing('원본 없음');

  final String label;
  const QueuedStatus(this.label);
}

/// 대기열에 올라간 작업 하나.
///
/// 넣는 시점의 목록과 설정을 복사해 보관하므로, 이후 화면에서 목록을 바꿔도 영향이 없다.
class QueuedJob {
  final String id;
  final List<ClipItem> clips;
  final OutputSettings settings;
  final JobPlan plan;

  QueuedStatus status;

  /// 원본이 없어 [QueuedStatus.missing] 이 되기 전의 상태.
  final QueuedStatus? missingFrom;
  String? resultPath;
  String? errorMessage;

  /// 완성은 했지만 알려 줄 것(온전하지 않은 원본 등).
  String? notice;

  /// 실패했을 때 [문제 보고] 를 띄울지(원인을 모르는 오류일 때만).
  bool reportable = false;
  int? actualBytes;

  /// 진행률(0~1). 실행 중일 때만 의미가 있다.
  double progress;
  String currentFile;

  String stageLabel;
  int fileIndex;
  int fileCount;
  Duration? remaining;

  QueuedJob({
    required this.id,
    required this.clips,
    required this.settings,
    required this.plan,
    this.status = QueuedStatus.waiting,
    this.missingFrom,
    this.progress = 0,
    this.currentFile = '',
    this.stageLabel = '',
    this.fileIndex = 0,
    this.fileCount = 0,
    this.remaining,
  });

  String get title => '${settings.outputName}.mp4';

  int get clipCount => clips.where((c) => c.spec.ok).length;

  double get totalDuration => plan.outputDuration(settings);

  int get estimatedBytes => plan.estimateOutputBytes(settings);

  /// 화면에 보이는 상태.
  String get statusLabel => status == QueuedStatus.missing && !sourceGone
      ? '읽을 수 없음'
      : status.label;

  /// 원본 파일이 그 자리에 없는 영상이 있는가. 있는데 읽지 못하는 것(손상·사용 중)은
  /// 아니다.
  bool get sourceGone => clips.any((c) => c.spec.missing);

  bool get isFinished =>
      status == QueuedStatus.done ||
      status == QueuedStatus.failed ||
      status == QueuedStatus.skipped;

  String get summaryLine {
    if (status == QueuedStatus.missing) {
      final lost = clips
          .where((c) => sourceGone ? c.spec.missing : !c.spec.ok)
          .toList();
      return '영상 ${clips.length}개 중 ${lost.length}개를 '
          '${sourceGone ? '찾을' : '읽을'} 수 없습니다: '
          '${lost.first.spec.path}'
          '${lost.length > 1 ? ' 외 ${lost.length - 1}개' : ''}';
    }
    final parts = <String>['$clipCount개', formatDurationKorean(totalDuration)];
    if (settings.lossless) {
      parts.add('그대로 이어붙이기');
    } else {
      parts.add('${settings.width}×${settings.height}');
      parts.add(settings.frameRate.label);
      parts.add(formatBitrate(settings.videoBitrate));
    }
    return parts.join(' · ');
  }
}
