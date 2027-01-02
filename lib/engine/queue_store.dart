import 'dart:convert';
import 'dart:io';

import 'job_queue.dart';
import 'list_store.dart';
import 'models.dart';
import 'planner.dart';
import 'rational.dart';

/// 파일에 적어 둔 작업 하나. 영상 경로와 회전, 그리고 결과 설정만 담는다.
/// 영상 정보(스펙)는 저장하지 않는다 — 되살릴 때 다시 읽어야 그 사이
/// 파일이 옮겨졌거나 바뀐 것을 알아챌 수 있다.
class StoredJob {
  final List<({String path, int rotation, ClipEdit edit})> clips;
  final OutputSettings settings;

  /// 대기 중·중지함·실패 가운데 하나. 만들던 작업은 대기 중으로 읽는다.
  final QueuedStatus status;
  final String? errorMessage;
  final bool reportable;

  StoredJob({
    required this.clips,
    required this.settings,
    this.status = QueuedStatus.waiting,
    this.errorMessage,
    this.reportable = false,
  });
}

/// 아직 끝내지 못한 대기열을 파일로 남겨 둔다.
///
/// 밤새 여러 묶음을 걸어 두는 식으로 쓰는데, 정전이 나거나 프로그램이
/// 꺼지면 무엇을 걸어 뒀는지까지 사라졌다. 다시 켰을 때 "이어서 할까요?"
/// 라고 물어볼 수 있게, 대기열이 바뀔 때마다 통째로 다시 적는다.
///
/// 만들던 조각은 출력 폴더의 `.videojoin_temp` 에 완료 표시와 함께 남아
/// 있으므로, 되살린 작업은 처음부터가 아니라 끊긴 조각부터 이어진다.
///
/// **BOM 없는 UTF-8 바이트로 직접 읽고 쓴다.** 한글 경로가 그대로 들어간다.
class QueueStore {
  static const int _version = 1;

  final String path;

  /// 파일은 있는데 읽지 못했다([ListStore.setAside]).
  bool _unread = false;

  QueueStore(this.path);

  /// 실제 앱이 쓰는 위치. 설정 파일(shared_preferences)과 같은 폴더다.
  static String? defaultPath() {
    final appData = Platform.environment['APPDATA'];
    if (appData == null || appData.isEmpty) return null;
    return '$appData\\com.example\\videojoin\\pending_queue.json';
  }

  /// 다 만든 작업만 빼고 적는다. 중지했거나 실패한 작업도 다시 시도할 수
  /// 있으므로 남긴다. [keep] 은 아직 되살리는 중인 작업들.
  void save(List<QueuedJob> queue, {List<StoredJob> keep = const []}) {
    final pending = queue
        .where((j) => j.status != QueuedStatus.done)
        .toList();
    try {
      final file = File(path);
      if (_unread) {
        ListStore.setAside(file);
        _unread = false;
      }
      if (pending.isEmpty && keep.isEmpty) {
        if (file.existsSync()) file.deleteSync();
        return;
      }
      final data = {
        'version': _version,
        'savedAt': DateTime.now().toIso8601String(),
        'jobs': [
          for (final j in pending)
            _jobToJson(
              [
                for (final c in j.clips.where(
                  (c) => c.spec.ok || j.status == QueuedStatus.missing,
                ))
                  (path: c.spec.path, rotation: c.userRotation, edit: c.edit),
              ],
              j.settings,
              j.missingFrom ?? j.status,
              j.errorMessage,
              j.reportable,
            ),
          for (final j in keep)
            _jobToJson(
              j.clips,
              j.settings,
              j.status,
              j.errorMessage,
              j.reportable,
            ),
        ],
      };
      file.parent.createSync(recursive: true);
      // 임시 파일에 다 쓴 뒤 바꿔치기한다. 쓰는 도중 전원이 나가도
      // 반쯤 쓰인 파일이 남지 않는다.
      final tmp = File('$path.tmp');
      tmp.writeAsBytesSync(utf8.encode(jsonEncode(data)), flush: true);
      tmp.renameSync(path);
    } on Object {
      // 저장에 실패해도 지금 하던 작업은 계속돼야 한다.
    }
  }

  List<StoredJob> load() {
    try {
      final file = File(path);
      if (!file.existsSync()) return const [];
      final text = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
      final json = jsonDecode(text) as Map<String, dynamic>;
      final result = <StoredJob>[];
      for (final e in (json['jobs'] as List?) ?? const []) {
        final m = (e as Map).cast<String, dynamic>();
        final clips = <({String path, int rotation, ClipEdit edit})>[];
        for (final c in (m['clips'] as List?) ?? const []) {
          final cm = (c as Map).cast<String, dynamic>();
          final p = cm['path'] as String?;
          if (p == null || p.isEmpty) continue;
          clips.add((
            path: p,
            rotation: (cm['rotation'] as num?)?.toInt() ?? 0,
            edit: ClipEdit.fromJson(cm['edit']),
          ));
        }
        final s = _settingsFromJson(
          (m['settings'] as Map?)?.cast<String, dynamic>(),
        );
        if (clips.isEmpty || s == null) continue;
        result.add(
          StoredJob(
            clips: clips,
            settings: s,
            status: switch (m['status']) {
              'failed' => QueuedStatus.failed,
              'skipped' => QueuedStatus.skipped,
              _ => QueuedStatus.waiting,
            },
            errorMessage: m['error'] as String?,
            reportable: m['reportable'] == true,
          ),
        );
      }
      return result;
    } on Object {
      // 깨진 파일은 없는 것으로 친다.
      _unread = true;
      return const [];
    }
  }

  void clear() {
    try {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    } on Object {
      // 못 지워도 다음 저장 때 덮어쓴다.
    }
  }

  static Map<String, dynamic> _jobToJson(
    List<({String path, int rotation, ClipEdit edit})> clips,
    OutputSettings settings,
    QueuedStatus status,
    String? error,
    bool reportable,
  ) => {
    'clips': [
      for (final c in clips)
        {
          'path': c.path,
          'rotation': c.rotation,
          if (!c.edit.isDefault) 'edit': c.edit.toJson(),
        },
    ],
    'settings': _settingsToJson(settings),
    if (status == QueuedStatus.failed || status == QueuedStatus.skipped) ...{
      'status': status.name,
      'error': ?error,
      if (reportable) 'reportable': true,
    },
  };

  static Map<String, dynamic> _settingsToJson(OutputSettings s) => {
    'lossless': s.lossless,
    'width': s.width,
    'height': s.height,
    // 29.97 은 30000/1001 이다. 소수로 적으면 되읽을 때 값이 달라진다.
    'fpsNum': s.frameRate.num,
    'fpsDen': s.frameRate.den,
    'videoBitrate': s.videoBitrate,
    'audioBitrate': s.audioBitrate,
    'codec': s.codec.name,
    'fitMode': s.fitMode.name,
    'useGpu': s.useGpu,
    'smooth': s.smoothTransitions,
    'transStyle': s.transitionStyle.name,
    'transLen': s.transitionLength.name,
    'fadeEnds': s.fadeEnds,
    if (s.polish.any) 'polish': s.polish.toJson(),
    'outputDir': s.outputDir,
    'outputName': s.outputName,
  };

  /// 예전 저장본은 `transColor`(black/white)만 있다 → 거치기 방식으로 옮긴다.
  static TransitionStyle _styleFromJson(Map<String, dynamic> m) {
    for (final st in TransitionStyle.values) {
      if (st.name == m['transStyle']) return st;
    }
    return m['transColor'] == 'white'
        ? TransitionStyle.dipWhite
        : TransitionStyle.dipBlack;
  }

  static OutputSettings? _settingsFromJson(Map<String, dynamic>? m) {
    if (m == null) return null;
    final dir = m['outputDir'] as String?;
    final name = m['outputName'] as String?;
    final w = (m['width'] as num?)?.toInt();
    final h = (m['height'] as num?)?.toInt();
    final n = (m['fpsNum'] as num?)?.toInt();
    final d = (m['fpsDen'] as num?)?.toInt();
    final vb = (m['videoBitrate'] as num?)?.toInt();
    if (dir == null || name == null || w == null || h == null) return null;
    if (n == null || d == null || d == 0 || vb == null) return null;

    return OutputSettings(
      lossless: m['lossless'] == true,
      width: w,
      height: h,
      frameRate: Rational(n, d),
      videoBitrate: vb,
      audioBitrate: (m['audioBitrate'] as num?)?.toInt() ?? 192000,
      codec: CodecChoice.values.firstWhere(
        (c) => c.name == m['codec'],
        orElse: () => CodecChoice.h264,
      ),
      fitMode: FitMode.values.firstWhere(
        (f) => f.name == m['fitMode'],
        orElse: () => FitMode.pad,
      ),
      useGpu: m['useGpu'] != false,
      smoothTransitions: m['smooth'] == true,
      transitionStyle: _styleFromJson(m),
      transitionLength: TransitionLength.values.firstWhere(
        (c) => c.name == m['transLen'],
        orElse: () => TransitionLength.normal,
      ),
      fadeEnds: m['fadeEnds'] == true,
      polish: Polish.fromJson(m['polish']),
      outputDir: dir,
      outputName: name,
    );
  }
}
