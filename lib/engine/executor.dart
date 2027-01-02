import 'dart:math' as math;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'drive_info.dart';
import 'encoder_support.dart';
import 'ffmpeg_tools.dart';
import 'fs_util.dart';
import 'job_log.dart';
import 'models.dart';
import 'planner.dart';
import 'seek.dart';
import 'suspend.dart';
import 'transitions.dart';

enum JobStage {
  preparing('준비 중'),
  normalizing('영상 변환 중'),
  remuxing('영상 준비 중'),
  joining('이어붙이는 중'),
  finalizing('마무리 중'),
  done('완료'),
  cancelled('취소됨'),
  failed('실패');

  final String label;
  const JobStage(this.label);
}

class JobProgress {
  final JobStage stage;

  /// 0.0 ~ 1.0
  final double progress;

  /// 현재 처리 중인 파일 순번 (1부터).
  final int fileIndex;
  final int fileCount;
  final String currentFile;

  /// ffmpeg 이 보고하는 실시간 대비 배속.
  final double? speed;

  final Duration? remaining;
  final String message;
  final String? errorMessage;
  final String? outputPath;

  /// 만들기는 했지만 알려 줄 것(온전하지 않은 원본 등).
  final String? notice;

  /// 실패했을 때 [문제 보고] 를 띄울 만한가. 사용자가 고칠 수 있는 것
  /// (공간 부족·파일 없음·이름 겹침 등)은 false, 원인을 모르는 오류만 true.
  final bool reportable;

  /// 지금까지 실제로 쓰인 바이트로부터 역산한 최종 용량 예상치.
  ///
  /// 인코딩 전 예측은 비트레이트 × 재생시간으로 내는데, VBR 은 목표
  /// 비트레이트를 다 쓰지 않는 경우가 많아서 실제보다 크게 나온다.
  /// 몇 초만 인코딩해 보면 훨씬 정확한 값이 나오므로 그걸로 갈아끼운다.
  final int? estimatedBytes;

  const JobProgress({
    required this.stage,
    required this.progress,
    this.fileIndex = 0,
    this.fileCount = 0,
    this.currentFile = '',
    this.speed,
    this.remaining,
    this.message = '',
    this.errorMessage,
    this.outputPath,
    this.notice,
    this.estimatedBytes,
    this.reportable = false,
  });

  bool get isTerminal =>
      stage == JobStage.done ||
      stage == JobStage.cancelled ||
      stage == JobStage.failed;
}

class JobCancelledException implements Exception {}

class JobFailure implements Exception {
  final String message;
  final String? detail;

  /// 원인을 아는 실패(사용자가 고칠 수 있음)인가. 모르면 [문제 보고] 를 띄운다.
  final bool known;
  JobFailure(this.message, {this.detail, this.known = true});
  @override
  String toString() => message;
}

/// 실제 인코딩을 수행한다.
///
/// ## 왜 concat 필터를 안 쓰는가
/// 교과서적인 방법은 `-filter_complex concat=n=N:v=1:a=1` 한 방이지만
/// 이 프로그램에서는 쓰지 않는다:
///
///  1. Windows 명령줄은 약 32KB 제한이 있다. 한글 경로 영상 수십 개를
///     한 명령에 넣으면 그냥 터진다.
///  2. 파일별 진행률을 뽑을 수 없다. 2시간짜리 작업에서 전체 진행률
///     하나만 보여주면 사용자는 멈춘 줄 안다.
///  3. 오디오 없는 파일이 하나라도 섞이면 필터 그래프 전체가 실패한다.
///  4. 중간에 끊기면 처음부터 다시 해야 한다.
///
/// 대신 **파일별로 목표 규격에 맞춰 정규화 → 스트림 복사로 이어붙이기**
/// 2단계로 간다. 중간 파일 이름을 000.ts 처럼 우리가 짓기 때문에
/// 한글·공백·따옴표 파일명 문제도 함께 사라진다.
class Executor {
  final FFTools tools;
  final EncoderSupport encoders;
  final JobLog log;

  /// 지금 돌고 있는 ffmpeg 들. 다시 만들기에서는 둘일 수 있다([parallelFor]).
  final Set<Process> _procs = {};

  /// 그 가운데 그래픽카드로 압축하는 것들(pid).
  final Set<int> _onGpu = {};

  /// 진행이 없어 끈 것들(pid).
  final Set<int> _stalled = {};
  static const _kStalled = '[videojoin] stalled';

  /// 그래픽카드로 만들 때 이만큼 진행이 없으면 멈춘 것으로 본다. 다시 만들면 되는데
  /// 밤새 기다리게 하지 않으려는 것이라 넉넉히 잡는다.
  static Duration gpuStallAfter = const Duration(minutes: 2);
  bool _cancelled = false;

  /// 조각 하나가 실패해서 함께 만들던 것도 멈추는 중인가.
  bool _aborting = false;

  bool _paused = false;
  DateTime? _pausedAt;
  Duration _pausedTotal = Duration.zero;

  /// 조각을 만드는 방식의 번호. 소리 형식·색·시각처럼 예전 조각과 붙이면 안 되는
  /// 것을 바꿀 때마다 올린다. 만들다 만 작업을 새 버전에서 이어하면 예전 방식의
  /// 조각은 버리고 다시 만든다([_dropOldSegments]).
  static const _segmentRev = '_r2';

  /// 조각 파일 이름 뒤에 붙여, 서로 붙일 수 없는 조각을 갈라놓는 표시.
  ///
  /// H.265 는 압축기나 그 설정이 다르면 머리 정보(SPS 등)가 달라진다. mp4 에는 첫
  /// 조각 것만 남으므로 섞어 붙이면 나머지가 깨져 보인다. 만들다 만 작업을
  /// 설정이 바뀐 새 버전에서 이어하거나, 그래픽카드가 실패해 CPU 로 넘어갈 때
  /// 섞인다. H.264 는 섞여도 멀쩡해서 가르지 않는다.
  static String segmentTag(
    OutputSettings s,
    EncoderSupport e, {
    required bool useGpu,
  }) {
    if (s.lossless || s.codec != CodecChoice.hevc) return _segmentRev;
    final enc = e.encoderFor(s.codec, preferGpu: useGpu);
    final args = videoEncodeArgs(enc, s);
    final i = args.indexOf('-preset');
    return '${_segmentRev}_$enc${i < 0 ? '' : '_${args[i + 1]}'}';
  }

  /// 예전 방식으로 만들다 만 조각은 쓸 수 없다. 자리만 차지하므로 지운다.
  static void _dropOldSegments(Directory dir) {
    final piece = RegExp(r'^\d+(.*)\.ts(\.done)?$');
    for (final f in dir.listSync().whereType<File>()) {
      final m = piece.firstMatch(p.basename(f.path));
      if (m == null || m.group(1)!.startsWith(_segmentRev)) continue;
      try {
        f.deleteSync();
      } on Object {
        // 못 지워도 이름이 달라 쓰이지 않는다.
      }
    }
  }

  /// 한꺼번에 만들 조각 수를 정해 준다(시험·측정용). 보통은 [parallelFor] 가 정한다.
  final int? parallel;

  Executor({
    required this.tools,
    required this.encoders,
    required this.log,
    this.parallel,
  });

  /// 지금 돌고 있는 ffmpeg 들.
  Iterable<int> get processIds => _procs.map((p) => p.pid);

  /// 만들기를 멈춘다. 돌던 ffmpeg 이 모두 끝나면 돌아온다.
  Future<void> cancel() async {
    _cancelled = true;
    // 얼어 있는 채로 두면 정리 과정이 진행되지 않는다. 녹인 뒤에 끝낸다.
    resume();
    await _stopAll();
  }

  Future<void> _stopAll() => Future.wait([
    for (final proc in _procs.toList()) _stop(proc),
  ]);

  /// 그래픽카드로 압축하던 것을 갑자기 죽이면 드라이버 오류가 나기도 한다.
  /// 먼저 스스로 끝내게 하고(q) 안 끝나면 죽인다.
  Future<void> _stop(Process proc) async {
    if (!_onGpu.contains(proc.pid)) {
      proc.kill(ProcessSignal.sigkill);
      return;
    }
    try {
      proc.stdin.write('q');
      await proc.stdin.flush();
    } on Object {
      // 막 끝난 것이면 쓸 수 없다.
    }
    await proc.exitCode.timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        proc.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }

  /// 조각을 한꺼번에 몇 개 만들지.
  ///
  /// 엔비디아로 압축할 때는 한 개로는 그래픽카드도 CPU 도 놀아서 둘이 빠르다
  /// (셋부터는 더 빨라지지 않는다). CPU 로 압축하면 한 개가 이미
  /// CPU 를 다 쓰므로 나눠도 빨라지지 않는다. 인텔·AMD 는 하나씩 한다.
  ///
  /// [freeMemory] 는 지금 남은 메모리(바이트). 모자라면 하나씩 한다. 하드디스크에
  /// 있는 큰 영상도 하나씩 한다([slowDrive]).
  static int parallelFor(
    OutputSettings s,
    EncoderSupport e,
    List<ClipItem> clips, {
    int? freeMemory,
    bool Function(String path) slowDrive = slowToSeek,
  }) {
    if (s.lossless) return 1;
    if (!e.encoderFor(s.codec, preferGpu: s.useGpu).endsWith('_nvenc')) {
      return 1;
    }
    // 하나가 쓰는 메모리: FHD 0.5~0.8GB, 4K 1.3GB, 4K HDR 이나 4K 겹치기
    // 전환 2.1GB.
    final px = clips.fold(
      s.width * s.height,
      (m, c) => math.max(m, c.spec.rawWidth * c.spec.rawHeight),
    );
    final each = (px > 2560 * 1440 ? 2200 : 900) * 1024 * 1024;
    if (freeMemory != null && freeMemory < each * 2) return 1;

    // 하드디스크에서 비트레이트가 높은 둘을 번갈아 읽으면 머리를 옮기느라 느려진다.
    var bits = 0.0, sec = 0.0;
    for (final c in clips) {
      if (c.spec.durationSec <= 0 || !slowDrive(c.spec.path)) continue;
      bits += c.spec.fileSize * 8.0;
      sec += c.spec.durationSec;
    }
    return sec > 0 && bits / sec >= 50e6 ? 1 : 2;
  }

  bool get isCancelled => _cancelled;

  bool get isPaused => _paused;

  /// 지금 돌고 있는 ffmpeg 을 그 자리에서 멈춘다.
  ///
  /// 중간 결과를 버리지 않으므로 [resume] 하면 이어서 계속된다.
  void pause() {
    if (_paused || _cancelled) return;
    _paused = true;
    _pausedAt = DateTime.now();
    for (final proc in _procs) {
      log.line('일시정지 (pid ${proc.pid})');
      ProcessFreezer.freeze(proc.pid);
    }
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    final at = _pausedAt;
    if (at != null) _pausedTotal += DateTime.now().difference(at);
    _pausedAt = null;
    for (final proc in _procs) {
      log.line('다시 시작 (pid ${proc.pid})');
      ProcessFreezer.thaw(proc.pid);
    }
  }

  /// 지금까지 멈춰 있던 시간의 합.
  ///
  /// 남은 시간은 흐른 시간으로 계산하므로, 멈춰 있던 동안을 빼지 않으면
  /// 점심 먹고 온 뒤 "남은 시간 3시간" 같은 숫자가 나온다.
  Duration get pausedElapsed {
    final at = _pausedAt;
    if (at == null) return _pausedTotal;
    return _pausedTotal + DateTime.now().difference(at);
  }

  /// 작업 실행. 진행 상황을 스트림으로 흘린다.
  Stream<JobProgress> run(List<ClipItem> clips, OutputSettings settings) {
    final controller = StreamController<JobProgress>();
    _runInternal(clips, settings, controller).whenComplete(() {
      controller.close();
    });
    return controller.stream;
  }

  Future<void> _runInternal(
    List<ClipItem> clips,
    OutputSettings settings,
    StreamController<JobProgress> out,
  ) async {
    final valid = clips.where((c) => c.spec.ok).toList();
    Directory? jobDir;

    try {
      if (valid.isEmpty) {
        throw JobFailure('이어붙일 영상이 없습니다.');
      }

      out.add(
        const JobProgress(
          stage: JobStage.preparing,
          progress: 0,
          message: '준비하고 있습니다',
        ),
      );

      // --- 출력 폴더 확인 ---
      final outDir = Directory(settings.outputDir);
      if (!outDir.existsSync()) {
        try {
          outDir.createSync(recursive: true);
        } on Object {
          throw JobFailure('저장할 폴더를 만들 수 없습니다.', detail: settings.outputDir);
        }
      }

      // 입력 파일 중 하나를 덮어쓰려는 경우를 막는다.
      final outPath = p.normalize(settings.outputPath);
      for (final c in valid) {
        if (p.equals(p.normalize(c.spec.path), outPath)) {
          throw JobFailure(
            '저장할 파일 이름이 원본 영상과 같습니다.',
            detail: '다른 이름을 지정해 주세요.',
          );
        }
      }

      // --- 작업 폴더 ---
      // 출력 폴더와 같은 드라이브에 둔다. 그래야 미리 계산한 여유 공간이
      // 실제와 맞는다.
      jobDir = Directory(
        p.join(settings.outputDir, '.videojoin_temp', _jobId(valid, settings)),
      );
      if (!jobDir.existsSync()) jobDir.createSync(recursive: true);

      log.section('작업 시작');
      log.line(
        '입력 ${valid.length}개, 총 ${formatDuration(outputDurationFor(valid, settings))}',
      );
      for (final c in valid.where((c) => !c.edit.isDefault)) {
        log.line(
          '  편집: ${c.spec.fileName} '
          '[${c.ranges.map((r) => '${r.start.toStringAsFixed(2)}~${r.end.toStringAsFixed(2)}').join(', ')}] '
          '소리 ${c.edit.volume.label}, 밝기 ${c.edit.brightness.label}, '
          '${speedLabel(c.edit.speed)}, 조각 ${c.pieces.length}개',
        );
      }
      if (settings.smoothTransitions) {
        log.line(
          '장면 전환 효과: 켬 '
          '(${settings.transitionStyle.label}, ${settings.transitionLength.label})',
        );
      }
      if (settings.fadeEnds) log.line('맨 처음과 맨 끝 서서히: 켬');
      log.line('모드: ${settings.lossless ? "무손실 이어붙이기" : "다시 만들기"}');
      if (!settings.lossless) {
        log.line(
          '규격: ${settings.width}x${settings.height} '
          '${settings.frameRate.toFFmpegArg()} '
          '${formatBitrate(settings.videoBitrate)} ${settings.codec.label}',
        );
      }
      log.line('출력: $outPath');
      log.line('작업 폴더: ${jobDir.path}');

      // --- 1단계: 파일별 정규화 ---
      // 자른 영상은 남긴 구간마다 조각 하나가 된다. 조각 단위로 완료 표시를
      // 남기므로 중간에 끊겨도 끊긴 조각부터 이어진다.
      final units = buildUnits(valid, settings);

      // 더 다듬기 · 소리 크기 맞추기: 영상마다 소리 크기를 먼저 잰다.
      final gainDb = settings.polish.loudness
          ? await _measureLoudness(valid, jobDir, out)
          : const <String, double>{};
      // 겹치기 전환이면 전환 조각이 끼므로 조각 길이를 합해 전체를 낸다.
      final totalDuration = units.fold<double>(0, (a, u) => a + u.duration);
      var doneDuration = 0.0;
      var doneBytes = 0;
      final started = DateTime.now();

      // GPU 인코딩이 런타임에 실패하면 CPU 로 내려간다.
      var useGpu = settings.useGpu;
      final free = availableMemory();
      var limit =
          parallel ?? parallelFor(settings, encoders, valid, freeMemory: free);
      log.line(
        '조각을 $limit개씩 만듭니다 '
        '(남은 메모리 ${free == null ? '모름' : formatBytes(free)})',
      );

      String segName(int u) =>
          '${u.toString().padLeft(3, '0')}'
          '${segmentTag(settings, encoders, useGpu: useGpu)}.ts';

      // 이어하기: 완료 표시가 있는 조각은 건너뛴다.
      // 표시 파일을 따로 두는 이유 — 중간에 죽은 .ts 는 파일이 존재해도
      // 내용이 잘려 있다. 존재 여부만 보면 깨진 조각을 그대로 이어붙이게 된다.
      final pending = <int>[];
      var skippedDuration = 0.0;

      // 온전하지 않은 원본(복사하다 끊긴 것 등)과 비어 버린 길이(초).
      final broken = <String, double>{};
      void noteBroken(String name, double sec) =>
          broken[name] = (broken[name] ?? 0) + sec;

      void findDone() {
        pending.clear();
        broken.clear();
        doneDuration = 0;
        doneBytes = 0;
        for (var u = 0; u < units.length; u++) {
          final seg = File(p.join(jobDir!.path, segName(u)));
          final mark = File('${seg.path}.done');
          if (mark.existsSync() && seg.existsSync()) {
            doneDuration += units[u].duration;
            doneBytes += seg.lengthSync();
            // 지난번에 만들 때 모자랐던 길이가 함께 적혀 있다.
            final lost = double.tryParse(
              mark.readAsStringSync().replaceFirst('ok', '').trim(),
            );
            if (lost != null) noteBroken(units[u].clip.spec.fileName, lost);
            log.line('[$u] 이미 완료됨, 건너뜀: ${units[u].clip.spec.fileName}');
          } else {
            pending.add(u);
          }
        }
        skippedDuration = doneDuration;
      }

      _dropOldSegments(jobDir);
      findDone();

      // 만드는 중인 조각마다 어디까지 했는지(0~1)와 지금까지 쓴 바이트.
      final active = <int, ({double inner, int bytes})>{};

      void emit({double? speed}) {
        if (active.isEmpty) return;
        var processed = doneDuration;
        var written = doneBytes;
        active.forEach((u, a) {
          processed += units[u].duration * a.inner;
          written += a.bytes;
        });
        final ratio = totalDuration <= 0 ? 0.0 : processed / totalDuration;

        // 지금까지 쓴 바이트를 처리한 재생시간으로 나눠 최종 용량을 역산한다.
        // 최소 2초는 인코딩해 봐야 의미 있는 숫자가 나온다.
        int? estimate;
        if (processed > 2 && written > 0 && totalDuration > 0) {
          estimate = (written / processed * totalDuration).round();
        }

        // 여럿을 함께 만들 때는 앞선 것을 보여 준다.
        final front = units[active.keys.reduce(math.min)];
        final name = front.clip.spec.fileName;
        out.add(
          JobProgress(
            stage: settings.lossless
                ? JobStage.remuxing
                : JobStage.normalizing,
            progress: (ratio * 0.88).clamp(0.0, 0.88),
            fileIndex: front.clipIndex + 1,
            fileCount: valid.length,
            currentFile: name,
            speed: speed,
            // 멈춰 있던 시간만큼 시작 시각을 미뤄서 계산에서 뺀다.
            // 지난번에 만들어 둔 조각은 이번 속도가 아니므로 뺀다.
            remaining: _estimateRemaining(
              started.add(pausedElapsed),
              processed - skippedDuration,
              totalDuration - skippedDuration,
            ),
            message: '${front.clipIndex + 1} / ${valid.length}  $name',
            estimatedBytes: estimate,
          ),
        );
      }

      /// 조각 하나를 만든다. 다른 조각과 함께 만들다([alone] 이 아님) 그래픽카드가
      /// 거절하면 false. 혼자서 다시 해 본다.
      Future<bool> makeUnit(int u, {required bool alone}) async {
        final dir = jobDir!;
        final unit = units[u];
        final clip = unit.clip;
        final unitDur = unit.duration;
        var segPath = p.join(dir.path, segName(u));

        void report(double inner, {double? speed, int bytes = 0}) {
          active[u] = (inner: inner, bytes: bytes);
          emit(speed: speed);
        }

        report(0);

        // 더 다듬기 · 흔들림 줄이기: 먼저 이 조각의 흔들림을 재 둔다(전환 조각은 두 입력 모두).
        // 진행률에서는 조각 하나의 앞 35% 로 친다.
        String? stabA, stabB;
        const detectShare = 0.35;
        final stab = settings.polish.stabilize && !settings.lossless;
        if (stab) {
          final j = unit.join;
          final inputs = <({ClipItem c, TimeRange? r, Fx fx, String name})>[
            (
              c: clip,
              r: j != null ? j.rangeA : (unit.trimmed ? unit.range : null),
              fx: unit.fx,
              name: '${u.toString().padLeft(3, '0')}a.trf',
            ),
            if (j != null)
              (
                c: j.clipB,
                r: j.rangeB,
                fx: j.fxB,
                name: '${u.toString().padLeft(3, '0')}b.trf',
              ),
          ];
          for (var k = 0; k < inputs.length; k++) {
            final inp = inputs[k];
            final ok = await _detectShake(
              inp.c,
              inp.r,
              inp.fx,
              settings,
              dir,
              inp.name,
              (v) => report(detectShare * (k + v) / inputs.length),
            );
            if (_cancelled) throw JobCancelledException();
            // 재기에 실패하면 그 조각만 흔들림 줄이기 없이 만든다(작업 전체를 멈추지 않는다).
            if (k == 0) stabA = ok ? inp.name : null;
            if (k == 1) stabB = ok ? inp.name : null;
          }
        }
        final encShare = stab ? 1 - detectShare : 1.0;
        final encBase = stab ? detectShare : 0.0;

        double? lost;
        // 그래픽카드로 만들다 실패했으면 그 사이 꺼졌을 수 있다.
        var attemptGpu = useGpu;
        while (true) {
          final encoder = encoders.encoderFor(
            settings.codec,
            preferGpu: attemptGpu,
          );
          final args = settings.lossless
              ? _remuxArgs(clip, segPath)
              : normalizeArgs(
                  unit,
                  settings,
                  segPath,
                  encoder: encoder,
                  stabA: stabA,
                  stabB: stabB,
                  gainDb: gainDb,
                );

          final result = await _runFFmpeg(
            args,
            workingDirectory: dir.path,
            onProgress: (us, speed, totalSize) {
              final sec = us / 1000000.0;
              final inner = unitDur <= 0 ? 0.0 : (sec / unitDur);
              report(
                encBase + encShare * inner.clamp(0.0, 1.0),
                speed: speed,
                bytes: totalSize,
              );
            },
            onGpu: !settings.lossless && encoders.isGpuEncoder(encoder),
          );

          if (_cancelled || _aborting) throw JobCancelledException();

          // 원본이 사라졌으면 그것부터 알린다. ffmpeg 은 한글 이름 파일이 없을 때
          // 'No such file' 이 아니라 'Illegal byte sequence' 라고 한다. 읽는 도중에
          // USB 가 빠지면 거기까지만 만들고 성공했다고 하므로, 성공이어도 본다.
          for (final c in [clip, ?unit.join?.clipB]) {
            if (File(c.spec.path).existsSync()) continue;
            log.line('[$u] 원본 없음: ${c.spec.path}');
            log.ffmpegOutput(result.stderr);
            throw JobFailure(_kSourceGone, detail: c.spec.fileName);
          }

          if (result.ok) {
            lost = missingTail(
              result.stderr,
              unitDur,
              settings.lossless ? null : settings.frameRate.toDouble(),
            );
            if (lost != null) {
              log.line('[$u] 온전하지 않은 파일: ${clip.spec.fileName} (${lost.round()}초 모자람)');
              noteBroken(clip.spec.fileName, lost);
            }
            break;
          }

          // GPU 인코딩 실패. 드라이버 문제나 동시 세션·그래픽 메모리 제한으로
          // 실패하는 경우가 있다. 함께 만들던 중이면 하나씩으로 줄여 다시 하고,
          // 혼자서도 안 되면 CPU 로 한 번 더 시도한다.
          if (attemptGpu && _looksLikeGpuFailure(result.stderr)) {
            log.ffmpegOutput(result.stderr);
            if (!alone) {
              log.line('[$u] GPU 인코딩 실패 → 하나씩 다시');
              limit = 1;
              return false;
            }
            log.line('[$u] GPU 인코딩 실패 → CPU 로 전환하여 재시도');
            attemptGpu = false;
            final before = segName(u);
            useGpu = false;
            if (segName(u) != before) {
              // 그래픽카드로 만든 조각과 붙일 수 없는 형식이다. 처음부터 CPU 로 만든다.
              log.line('그래픽카드로 만든 조각은 쓰지 않습니다');
              findDone();
              if (!pending.remove(u)) {
                // 지난번에 CPU 로 만들어 둔 것이 있다(findDone 이 이미 셌다).
                active.remove(u);
                return true;
              }
              segPath = p.join(dir.path, segName(u));
            }
            continue;
          }

          log.line('[$u] 실패: ${clip.spec.fileName}');
          log.command(tools.ffmpegPath, args, cwd: dir.path);
          log.ffmpegOutput(result.stderr);
          if (settings.lossless && !_diskProblem(result.stderr)) {
            throw JobFailure(
              "이 영상들은 그대로 이어붙일 수 없습니다. [수정]을 누르고 '다시 만들기'를 골라 주세요.",
              detail: clip.spec.fileName,
            );
          }
          throw JobFailure(
            _friendlyError(result.stderr, clip.spec.fileName),
            detail: clip.spec.fileName,
            known: _knownError(result.stderr),
          );
        }

        File('$segPath.done').writeAsStringSync(
          lost == null ? 'ok' : 'ok ${lost.toStringAsFixed(1)}',
          encoding: utf8,
          flush: true,
        );
        final seg = File(segPath);
        final bytes = seg.existsSync() ? seg.lengthSync() : 0;
        report(1, bytes: bytes);
        active.remove(u);
        doneDuration += unitDur;
        doneBytes += bytes;
        return true;
      }

      Object? failure;
      StackTrace? failedAt;
      final running = <int, Future<void>>{};

      Future<void> start(int u, {required bool alone}) async {
        try {
          if (!await makeUnit(u, alone: alone)) pending.insert(0, u);
        } catch (e, st) {
          // 먼저 난 오류가 진짜 원인이다. 함께 만들던 것은 멈추고 그것만 알린다.
          if (failure == null) {
            failure = e;
            failedAt = st;
            _aborting = true;
            resume();
            unawaited(_stopAll());
          }
        } finally {
          active.remove(u);
          unawaited(running.remove(u));
        }
      }

      while (true) {
        while (failure == null &&
            !_cancelled &&
            pending.isNotEmpty &&
            running.length < limit) {
          final u = pending.removeAt(0);
          // 하나씩으로 줄었으면(limit 1) 끝날 때까지 다른 조각이 끼어들지 않는다.
          running[u] = start(u, alone: limit == 1);
        }
        if (running.isEmpty) break;
        await Future.any(running.values.toList());
      }
      if (_cancelled) throw JobCancelledException();
      if (failure != null) Error.throwWithStackTrace(failure!, failedAt!);

      // --- 2단계: 이어붙이기 ---
      // concat 목록에는 상대 경로만 쓴다. 목록 파일이 있는 폴더 기준으로
      // 해석되기 때문에, 한글이 섞인 절대 경로가 목록 안에 들어가지 않는다.
      final listFile = File(p.join(jobDir.path, 'list.txt'));
      final sb = StringBuffer();
      for (var u = 0; u < units.length; u++) {
        sb.writeln("file '${segName(u)}'");
        // 조각 앞부분을 더 멀리까지 본다. 화질이 아주 높으면 첫 장면들만으로 기본
        // 5MB 를 넘어, 소리 정보를 얻지 못하고 오류도 없이 영상만 붙인다.
        sb.writeln('option probesize ${SeekPlan.kProbeSize}');
        // 조각 길이를 잴 때 끝부분도 넉넉히(3초쯤) 읽는다. 기본은 250KB 라 화질이
        // 높으면 마지막 장면과 소리를 놓쳐 길이를 짧게 보고, 이음매에서 다음
        // 영상과 겹친다.
        // ffmpeg 은 이 값을 64로 나눠 쓴다.
        final seg = File(p.join(jobDir.path, segName(u)));
        final perSec = seg.existsSync()
            ? seg.lengthSync() / math.max(units[u].duration, 0.1)
            : 0.0;
        final tail = (perSec * 3).clamp(1 << 20, 300 << 20).round();
        sb.writeln('option duration_probesize ${tail * 64}');
      }
      // BOM 없는 UTF-8. 내용은 전부 ASCII 라 애초에 깨질 여지가 없다.
      listFile.writeAsStringSync(sb.toString(), encoding: utf8, flush: true);

      out.add(
        JobProgress(
          stage: JobStage.joining,
          progress: 0.9,
          fileCount: valid.length,
          message: '영상을 하나로 이어붙이고 있습니다',
        ),
      );

      // 작업 폴더 안의 임시 파일에 쓰고, 다 된 뒤에만 진짜 이름으로 옮긴다.
      // 최종 파일에 바로 쓰면 취소·실패·디스크 부족 때 재생 안 되는 반쪽
      // 파일이 완성본 이름으로 남는다(이미 있던 같은 이름 파일도 먼저 지워진다).
      // 작업 폴더는 출력 폴더 아래라 같은 드라이브 — 옮기기는 순간에 끝난다.
      final ext = p.extension(outPath).isEmpty ? '.mp4' : p.extension(outPath);
      final tempOut = p.join(jobDir.path, 'joined$ext');
      final joinArgs = buildJoinArgs(
        settings,
        tempOut,
        shotAt: earliestShot(valid),
        hasAudio: !settings.lossless || valid.first.spec.hasAudio,
        rotation: settings.lossless ? valid.first.spec.containerRotation : 0,
      );
      final joinResult = await _runFFmpeg(
        joinArgs,
        workingDirectory: jobDir.path,
        onProgress: (us, speed, totalSize) {
          final sec = us / 1000000.0;
          final r = totalDuration <= 0 ? 0.0 : (sec / totalDuration);
          out.add(
            JobProgress(
              stage: JobStage.joining,
              progress: (0.9 + r.clamp(0.0, 1.0) * 0.08).clamp(0.0, 0.98),
              fileCount: valid.length,
              speed: speed,
              message: '영상을 하나로 이어붙이고 있습니다',
              estimatedBytes: doneBytes > 0 ? doneBytes : null,
            ),
          );
        },
      );

      if (_cancelled) throw JobCancelledException();

      if (!joinResult.ok) {
        log.line('이어붙이기 실패');
        log.command(tools.ffmpegPath, joinArgs, cwd: jobDir.path);
        log.ffmpegOutput(joinResult.stderr);
        throw JobFailure(
          _friendlyError(joinResult.stderr, ''),
          known: _knownError(joinResult.stderr),
        );
      }

      // faststart 재배치는 ffmpeg 이 파일을 통째로 다시 쓰는 단계라
      // 큰 파일에서는 여기서도 시간이 걸린다. 이미 join 명령 안에서
      // 끝났지만, 사용자에게 마지막 단계가 있었음을 보여준다.
      out.add(
        JobProgress(
          stage: JobStage.finalizing,
          progress: 0.99,
          message: '마무리하고 있습니다',
        ),
      );

      final tempFile = File(tempOut);
      if (!tempFile.existsSync() || tempFile.lengthSync() < 1024) {
        throw JobFailure('결과 파일이 만들어지지 않았습니다.', known: false);
      }
      if (settings.lossless &&
          ext == '.mp4' &&
          valid.first.spec.videoCodec == 'hevc' &&
          await _sameHeaders(jobDir, [
            for (var u = 0; u < units.length; u++) segName(u),
          ])) {
        log.line('hvc1 표시: ${await markHvc1(tempOut) ? '고침' : '그대로 둠'}');
      }
      final wrong = await _inspect(
        tempOut,
        seconds: totalDuration,
        lossless: settings.lossless,
        wantAudio: !settings.lossless || valid.first.spec.hasAudio,
      );
      if (_cancelled) throw JobCancelledException();
      _moveIntoPlace(tempFile, outPath);
      final outFile = File(outPath);

      log.line('완료: $outPath (${formatBytes(outFile.lengthSync())})');

      out.add(
        JobProgress(
          stage: JobStage.done,
          progress: 1,
          fileCount: valid.length,
          message: '완료되었습니다',
          outputPath: outPath,
          notice: brokenNotice(broken) ?? wrong,
        ),
      );

      _cleanup(jobDir);
      jobDir = null;
    } on JobCancelledException {
      log.line('사용자가 취소함');
      // 취소했을 때 작업 폴더는 남긴다. 다시 시작하면 이어서 진행된다.
      out.add(
        const JobProgress(
          stage: JobStage.cancelled,
          progress: 0,
          message: '취소되었습니다',
        ),
      );
    } on JobFailure catch (e) {
      log.line('실패: ${e.message} ${e.detail ?? ''}');
      out.add(
        JobProgress(
          stage: JobStage.failed,
          progress: 0,
          message: e.message,
          errorMessage: e.detail,
          reportable: !e.known,
        ),
      );
    } catch (e, st) {
      log.line('예기치 못한 오류: $e');
      log.line(st.toString());
      out.add(
        JobProgress(
          stage: JobStage.failed,
          progress: 0,
          message: '예기치 못한 오류가 발생했습니다.',
          errorMessage: e.toString(),
          reportable: true,
        ),
      );
    } finally {
      await log.close();
    }
  }

  // --- ffmpeg 인자 조립 ---------------------------------------------------

  /// 무손실 경로: 재인코딩 없이 컨테이너만 MPEG-TS 로 바꾼다.
  ///
  /// 왜 굳이 TS 로 한 번 거치는가 — mp4 를 그대로 concat 하면 편집 리스트나
  /// 오디오 프라이밍 때문에 이음매에서 소리가 튀는 경우가 있다.
  /// TS 는 타임스탬프가 연속적이라 이 문제가 없다. 스트림 복사라 몇 초면 끝난다.
  List<String> _remuxArgs(ClipItem clip, String outPath) {
    return [
      '-hide_banner',
      '-nostdin',
      '-y',
      '-progress',
      'pipe:1',
      // avi 에 담긴 H.264 는 장면 시각이 비어 있어, 채우지 않으면 실패한다.
      '-fflags',
      '+genpts',
      ...SeekPlan.probeArgs(clip.spec.path),
      '-i',
      clip.spec.path,
      // 대문자 V: 표지 그림은 세지 않는다(Prober 도 그렇게 고른다).
      '-map',
      '0:V:0',
      '-c:v',
      'copy',
      if (clip.spec.hasAudio) ...['-map', '0:a:0', ...remuxAudioArgs(clip.spec)],
      ...segmentFormat,
      outPath,
    ];
  }

  /// 조각 파일의 형식(MPEG-TS).
  ///
  /// 소리를 한 토막씩 담는다. 기본은 여러 토막을 묶어 시각을 하나만 적어서, 이어붙일
  /// 때 마지막 묶음의 길이를 놓치고 다음 영상의 소리와 겹친다. 소리를 낮은
  /// 표본율로 담는 영상에서 심하다. 조용한 부분은 토막이 아주 작아서
  /// `pes_payload_size` 를 0 으로 해도 묶이므로(170바이트까지), 묶느라 기다리는
  /// 시간(`muxdelay` 의 절반)도 한 토막보다 짧게 한다.
  static const segmentFormat = [
    '-pes_payload_size', '0', //
    '-muxdelay', '0.04', '-muxpreload', '0', //
    '-f', 'mpegts',
  ];

  /// 그대로 이어붙일 때 소리를 다루는 인자.
  ///
  /// 아래 형식만 그대로 복사하고 나머지는 AAC 로 바꿔 담는다(화면은 그대로다).
  /// PCM·FLAC·ALAC·Vorbis·AMR 은 중간 단계(MPEG-TS)에 담기지 않아 오류도 없이
  /// 소리가 사라지고, MP2 는 mp4 에 담으면 윈도우에서 소리가 나지 않는다. 캠코더의
  /// AC-3 도 새로 설치한 윈도우 11(24H2부터)이나 많은 폰에서 소리가 나지 않는다.
  /// Opus 는 이음매마다 조금씩 겹친다. 표본율이 낮으면(바디캠·블랙박스의 8~22kHz)
  /// 소리 토막 하나가 길어서 이음매마다 화면이 0.1~0.2초 멈칫한다.
  static List<String> remuxAudioArgs(VideoSpec s) {
    const copy = {'aac', 'mp3'};
    final rate = s.audioSampleRate ?? 0;
    if (copy.contains(s.audioCodec) && (rate == 0 || rate >= 32000)) {
      return const ['-c:a', 'copy'];
    }
    final ch = s.audioChannels ?? 2;
    return [
      '-c:a',
      'aac',
      // 기본 방식(nmr)은 3~4배 느려서 1시간에 1분 넘게 걸린다. 이 비트레이트에서는
      // 귀로 구별되지 않는다.
      '-aac_coder',
      'fast',
      '-b:a',
      switch (ch) {
        1 => '160k',
        2 => '320k',
        _ => '448k',
      },
      '-ar',
      '48000',
      // 모노·스테레오·5.1·7.1 말고는 재생기가 모르는 배치일 수 있다.
      if (!const {1, 2, 6, 8}.contains(ch)) ...['-ac', '2'],
    ];
  }

  /// 재인코딩 경로: 모든 영상을 하나의 규격으로 맞춘다.
  ///
  /// 자른 구간은 `-ss` 를 `-i` 앞에, 길이는 출력 쪽 `-t` 로 준다.
  /// 다시 만들 때 ffmpeg 은 앞의 키프레임부터 풀어서 정확한 시각까지
  /// 버리므로(accurate seek) 미리보기에서 고른 프레임에서 정확히 시작한다.
  /// 길이를 출력 쪽에 거는 이유는 무음 트랙(anullsrc)까지 같이 끊기 위해서다.
  /// 화면이 정한 길이보다 짧을 때 마지막 장면을 늘려 채운다(출력 -t 가 끊는다).
  static const kVideoTailPad = 'tpad=stop_mode=clone:stop_duration=1';

  /// 소리 시작을 0 에 맞춘다. 소리가 화면보다 늦게 시작하는 영상이 있다
  /// (약 0.18초). 그 앞을 무음으로 채우고, 중간에 빈 곳도 메운다.
  static const kAudioAlign = 'aresample=async=1:first_pts=0';

  List<String> normalizeArgs(
    SegmentUnit unit,
    OutputSettings s,
    String outPath, {
    required String encoder,
    String? stabA,
    String? stabB,
    Map<String, double> gainDb = const {},
  }) {
    if (unit.join != null) {
      return transitionArgs(
        unit,
        s,
        outPath,
        encoder: encoder,
        stabA: stabA,
        stabB: stabB,
        gainDb: gainDb,
      );
    }
    final clip = unit.clip;
    final sk = SeekPlan(
      clip.spec.path,
      unit.trimmed ? unit.range.start : 0,
    );
    final filter = buildFilterChain(
      clip,
      s,
      fx: unit.fx,
      stabFile: stabA,
      fadeIn: unit.fadeIn,
      fadeOut: unit.fadeOut,
      duration: unit.duration,
      fadeSec: unit.fadeSec,
      fadeColor: unit.fadeColor,
    );

    final args = <String>[
      '-hide_banner',
      '-nostdin',
      '-y',
      '-progress',
      'pipe:1',
      if (unit.trimmed) ...sk.inputArgs,
      ...SeekPlan.probeArgs(clip.spec.path),
      '-i',
      clip.spec.path,
    ];

    // 소리가 없는 영상에는 무음 트랙을 만들어 붙인다.
    // 이걸 안 하면 이어붙인 뒤 그 구간부터 오디오가 통째로 밀린다.
    if (!clip.spec.hasAudio) {
      args.addAll([
        '-f',
        'lavfi',
        '-i',
        'anullsrc=channel_layout=stereo:sample_rate=48000',
      ]);
    }

    args.addAll(['-map', '0:V:0']);
    args.addAll(clip.spec.hasAudio ? ['-map', '0:a:0'] : ['-map', '1:a:0']);
    if (!clip.spec.hasAudio) args.add('-shortest');
    // 조각마다 화면과 소리를 같은 길이로 끊는다. 안 그러면 이어붙일 때
    // 긴 쪽에 맞춰 다음 조각이 밀려서 이음매에 구멍이 난다(화면이 멈추거나
    // 소리가 빈다). 화면이 모자라면 마지막 장면을 늘리고(tpad),
    // 소리가 늦게 시작하거나 일찍 끝나면 무음으로 채운다(aresample·apad).
    args.addAll(['-t', unit.duration.toStringAsFixed(3)]);

    args.addAll(['-vf', '${sk.video()}$filter,$kVideoTailPad']);
    if (clip.spec.hasAudio) {
      final af = buildAudioFilter(
        unit.fx,
        fadeIn: unit.fadeIn,
        fadeOut: unit.fadeOut,
        duration: unit.duration,
        fadeSec: unit.fadeSec,
        wind: s.polish.wind,
        gainDb: gainDb[clip.id] ?? 0,
      );
      args.addAll([
        '-af',
        sk.audio + [kAudioAlign, if (af.isNotEmpty) af, 'apad'].join(','),
      ]);
    }
    args.addAll(videoEncodeArgs(encoder, s));

    // 오디오는 항상 같은 규격으로 통일한다. 샘플레이트나 채널 수가 다르면
    // 이어붙일 때 깨진다.
    args.addAll([
      '-c:a',
      'aac',
      '-b:a',
      '${(s.audioBitrate / 1000).round()}k',
      '-ar',
      '48000',
      '-ac',
      '2',
    ]);

    // 출력 프레임레이트를 분수 그대로 지정한다.
    // 29.97 을 30 으로 반올림하면 긴 영상에서 오디오가 서서히 밀린다.
    args.addAll(['-r', s.frameRate.toFFmpegArg()]);
    args.addAll(['-video_track_timescale', '90000']);

    args.addAll([...segmentFormat, outPath]);
    return args;
  }

  /// 조각 목록을 만든다. 영상마다 남긴 구간 수만큼 조각이 생긴다.
  ///
  /// 부드럽게 넘기기를 켜면 조각과 조각이 맞닿는 곳마다 앞 조각 끝은
  /// 어두워지고 뒤 조각 시작은 밝아진다. 결과물의 맨 처음과 맨 끝은
  /// 건드리지 않는다. 너무 짧은 조각은 대부분이 검은 화면이 되므로 뺀다.
  static List<SegmentUnit> buildUnits(List<ClipItem> clips, OutputSettings s) {
    final flat = flattenPieces(clips);
    final raw = <SegmentUnit>[
      for (final r in flat)
        SegmentUnit(
          clip: r.clip,
          clipIndex: r.clipIndex,
          range: r.piece.range,
          trimmed: r.trimmed,
          fx: r.piece.fx,
        ),
    ];
    if ((!s.smoothTransitions && !s.fadeEnds) || s.lossless) return raw;
    // 겹치기 전환은 몸통/전환 조각으로 나눠 따로 만든다.
    if (overlapActive(s)) return buildOverlapUnits(clips, s);

    // 페이드는 이음매(남긴 구간의 경계)에만. 효과 경계로 나뉜 조각 사이에는 넣지 않는다.
    // 너무 짧은지는 남긴 구간 전체 길이로 본다.
    final groupLen = <int, double>{};
    for (var k = 0; k < flat.length; k++) {
      groupLen[flat[k].group] =
          (groupLen[flat[k].group] ?? 0) + raw[k].duration;
    }
    final fadeSec = s.transitionLength.seconds;
    final out = <SegmentUnit>[];
    for (var k = 0; k < raw.length; k++) {
      final u = raw[k];
      final pc = flat[k].piece;
      final canFade =
          groupLen[flat[k].group]! >= fadeSec * 3 && u.duration >= fadeSec;
      final first = k == 0;
      final last = k == raw.length - 1;
      out.add(
        SegmentUnit(
          clip: u.clip,
          clipIndex: u.clipIndex,
          range: u.range,
          trimmed: u.trimmed,
          fx: u.fx,
          fadeIn:
              canFade &&
              pc.seamBefore &&
              (first ? s.fadeEnds : s.smoothTransitions),
          fadeOut:
              canFade &&
              pc.seamAfter &&
              (last ? s.fadeEnds : s.smoothTransitions),
          fadeSec: fadeSec,
          fadeColor: s.transitionStyle.endsDip,
        ),
      );
    }
    return out;
  }

  /// 오디오 필터: 소리 크기 + 이음매 페이드.
  static String buildAudioFilter(
    Fx fx, {
    bool fadeIn = false,
    bool fadeOut = false,
    double duration = 0,
    double fadeSec = kFadeSec,
    bool wind = false,
    double gainDb = 0,
  }) {
    final parts = <String>[];
    // 바람 소리: 마이크에 부딪히는 낮은 웅웅거림을 깎고(고역 통과),
    // 남은 넓은 잡음을 조금 걷어낸다. 사람 목소리는 거의 그대로 남는 세기.
    if (wind) parts.addAll(kWindFilter);
    // 속도: 음 높이는 그대로 빠르게·느리게. 한 번에 2배까지만 바꿔 여러 번 걸면
    // 큰 배수에서도 소리가 덜 뭉개진다.
    if (fx.speed != 1.0) parts.addAll(atempoChain(fx.speed));
    final v = fx.volume;
    // 소리 크기 맞추기로 잰 보정값(dB)을 사용자가 고른 크기에 곱한다. 끄기는 그대로 끔.
    final g = v == VolumeLevel.mute ? 0.0 : v.gain * _dbToGain(gainDb);
    if (v != VolumeLevel.normal || gainDb != 0) {
      parts.add(
        'volume=${gainDb == 0 ? v.gain.toStringAsFixed(2) : g.toStringAsFixed(3)}',
      );
      // 키우면 큰 소리가 찢어진다. 리미터로 천장을 둔다.
      // latency=1 로 리미터 지연을 보정해야 화면과 소리가 어긋나지 않는다.
      if (g > 1) parts.add('alimiter=limit=0.95:level=0:latency=1');
    }
    if (fadeIn) parts.add('afade=t=in:st=0:d=$fadeSec');
    if (fadeOut && duration > fadeSec) {
      parts.add(
        'afade=t=out:st=${(duration - fadeSec).toStringAsFixed(3)}'
        ':d=$fadeSec',
      );
    }
    return parts.join(',');
  }

  /// 바람 소리 줄이기 필터.
  ///
  /// afftdn 은 소리를 0.025초 늦게 내보낸다(모든 표본율에서 같음). 그만큼 뒤를
  /// 채우고 앞을 잘라야 화면과 맞고, 이음매마다 짧은 빈 소리가 생기지 않는다.
  static const kWindFilter = [
    'highpass=f=120:poles=2',
    'apad=pad_dur=0.025',
    'afftdn=nr=12:nf=-40:tn=1',
    'atrim=start=0.025',
    'asetpts=PTS-0.025/TB',
  ];

  static double _dbToGain(double db) =>
      db == 0 ? 1.0 : math.pow(10, db / 20).toDouble();

  /// 소리 크기 맞추기 목표(LUFS). 방송·유튜브보다 조금 낮게.
  static const double kTargetLufs = -16;

  /// 한 영상에 줄 수 있는 보정 폭(dB). 아주 조용한 영상을 무리하게 키우면 잡음만 커진다.
  static const double kMaxGainDb = 12;

  /// 잰 크기(LUFS)로 보정값(dB). 거의 무음이면 건드리지 않는다.
  static double loudnessGainDb(double lufs) {
    if (lufs.isNaN || lufs < -50) return 0;
    return (kTargetLufs - lufs).clamp(-kMaxGainDb, kMaxGainDb).toDouble();
  }

  /// atempo 를 2배(또는 0.5배) 이하 단계로 나눈 목록.
  static List<String> atempoChain(double speed) {
    final out = <String>[];
    var left = speed;
    while (left > 2.0 + 1e-9) {
      out.add('atempo=2.0');
      left /= 2.0;
    }
    while (left < 0.5 - 1e-9) {
      out.add('atempo=0.5');
      left /= 0.5;
    }
    if ((left - 1).abs() > 1e-9) out.add('atempo=${left.toStringAsFixed(6)}');
    return out;
  }

  static List<String> videoEncodeArgs(String encoder, OutputSettings s) {
    final b = s.videoBitrate;
    final maxrate = (b * 1.45).round();
    final bufsize = (b * 2.5).round();

    switch (encoder) {
      case 'h264_nvenc':
      case 'hevc_nvenc':
        return [
          '-c:v',
          encoder,
          // p5 보다 1.5배 빠르고 화질 차이는 눈에 띄지 않는다.
          '-preset',
          'p4',
          '-rc',
          'vbr',
          '-b:v',
          '$b',
          '-maxrate',
          '$maxrate',
          '-bufsize',
          '$bufsize',
          '-pix_fmt',
          'yuv420p',
        ];
      case 'h264_qsv':
      case 'hevc_qsv':
        return [
          '-c:v',
          encoder,
          '-preset',
          'medium',
          '-b:v',
          '$b',
          '-maxrate',
          '$maxrate',
          '-pix_fmt',
          'nv12',
        ];
      case 'h264_amf':
      case 'hevc_amf':
        return [
          '-c:v',
          encoder,
          '-quality',
          'balanced',
          '-rc',
          'vbr_latency',
          '-b:v',
          '$b',
          '-maxrate',
          '$maxrate',
          '-pix_fmt',
          'yuv420p',
        ];
      case 'libx265':
        return [
          '-c:v',
          'libx265',
          '-preset',
          'medium',
          '-b:v',
          '$b',
          '-maxrate',
          '$maxrate',
          '-bufsize',
          '$bufsize',
          '-pix_fmt',
          'yuv420p',
        ];
      default:
        return [
          '-c:v',
          'libx264',
          '-preset',
          'medium',
          '-b:v',
          '$b',
          '-maxrate',
          '$maxrate',
          '-bufsize',
          '$bufsize',
          '-pix_fmt',
          'yuv420p',
        ];
    }
  }

  /// 결과물에 적을 촬영 시각: 재료 영상들 중 가장 이른 찍은 시각([shotTimes]).
  /// 이 영상을 다시 재료로 써도 '찍은 날짜'가 만든 날이 아니라 원래 찍은 날로 나온다.
  static DateTime? earliestShot(List<ClipItem> clips) {
    final t = shotTimes(clips);
    if (t.isEmpty) return null;
    return t.reduce((a, b) => a.isBefore(b) ? a : b);
  }

  /// 결과물 촬영 시각 값(UTC, ISO 8601). mp4 의 creation_time 형식.
  static String creationTimeValue(DateTime t) {
    final u = t.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${u.year}-${two(u.month)}-${two(u.day)}T'
        '${two(u.hour)}:${two(u.minute)}:${two(u.second)}.000000Z';
  }

  /// 그대로 이어붙일 H.265 조각들의 머리 정보(VPS·SPS·PPS)가 모두 같은가.
  ///
  /// 다르면 파일 앞에 적힌 첫 영상의 정보만으로는 나머지를 풀 수 없다.
  Future<bool> _sameHeaders(Directory dir, List<String> names) async {
    final seen = <String>{};
    Future<void> look(String name) async {
      final r = await runCaptured(tools.ffprobePath, [
        '-v',
        'error',
        '-select_streams',
        'v:0',
        '-show_entries',
        'stream=extradata_hash',
        '-show_data_hash',
        'md5',
        '-of',
        'default=nw=1:nk=1',
        p.join(dir.path, name),
      ], timeout: const Duration(seconds: 60));
      final lines = LineSplitter.split(r.stdout).where((l) => l.isNotEmpty);
      // 읽지 못하면 다른 것으로 친다.
      seen.add(lines.firstOrNull ?? name);
    }

    for (var i = 0; i < names.length && seen.length < 2; i += 6) {
      await Future.wait(names.skip(i).take(6).map(look));
    }
    return seen.length == 1;
  }

  /// H.265 로 그대로 이은 mp4 의 형식 표시를 hev1 에서 hvc1 로 고쳐 적는다(4바이트).
  ///
  /// 애플 기기는 hvc1 만 재생한다. ffmpeg 에 맡기면(`-tag:v hvc1`) 영상 중간중간에
  /// 든 머리 정보를 지우는데, 찍는 도중 그 정보를 바꾸는 폰이 있어 화면이 깨진다.
  /// 표시만 고치면 그런 폰이 처음 저장한 파일과 같은 모양이 된다.
  /// 고쳤으면 true. 예상한 자리에 없으면 건드리지 않는다.
  static Future<bool> markHvc1(String path) async {
    final f = await File(path).open(mode: FileMode.append);
    try {
      final end = await f.length();

      /// [from]~[to] 에 늘어선 상자들의 (이름, 내용 시작, 끝).
      Future<List<(String, int, int)>> boxes(int from, int to) async {
        final out = <(String, int, int)>[];
        var at = from;
        while (at + 8 <= to) {
          await f.setPosition(at);
          final h = ByteData.sublistView(await f.read(16));
          if (h.lengthInBytes < 8) break;
          var size = h.getUint32(0);
          var head = 8;
          if (size == 1 && h.lengthInBytes == 16) {
            size = h.getUint64(8);
            head = 16;
          }
          if (size == 0) size = to - at;
          if (size < head || at + size > to) break;
          final name = String.fromCharCodes(h.buffer.asUint8List(4, 4));
          out.add((name, at + head, at + size));
          at += size;
        }
        return out;
      }

      var level = await boxes(0, end);
      for (final name in const ['moov', 'trak', 'mdia', 'minf', 'stbl', 'stsd']) {
        final next = <(String, int, int)>[];
        for (final b in level.where((b) => b.$1 == name)) {
          // stsd 는 앞 8바이트(버전·개수) 뒤에 형식들이 온다.
          next.addAll(await boxes(b.$2 + (name == 'stsd' ? 8 : 0), b.$3));
        }
        level = next;
      }
      final video = level.where((b) => b.$1 == 'hev1').toList();
      if (video.length != 1) return false;
      await f.setPosition(video.single.$2 - 4);
      await f.writeFrom(ascii.encode('hvc1'));
      return true;
    } finally {
      await f.close();
    }
  }

  List<String> buildJoinArgs(
    OutputSettings s,
    String outPath, {
    DateTime? shotAt,
    bool hasAudio = true,
    int rotation = 0,
  }) {
    return [
      '-hide_banner',
      '-nostdin',
      '-y',
      '-progress', 'pipe:1',
      '-f', 'concat',
      '-safe', '0',
      // 세로로 찍은 폰 영상은 눕혀 저장하고 '돌려서 보여 달라'는 표시를 붙여 둔다.
      // 중간 단계(MPEG-TS)를 거치면 그 표시가 없어져 옆으로 누우므로 다시 붙인다.
      // 이 옵션은 시계 반대 방향이다.
      if (rotation != 0) ...[
        '-display_rotation:v:0',
        '${(360 - rotation) % 360}',
      ],
      '-i', 'list.txt',
      // 트랙을 콕 집어 둔다. 맡겨 두면 소리를 알아보지 못했을 때 조용히 빼 버린다.
      '-map', '0:v:0',
      if (hasAudio) ...['-map', '0:a:0'],
      '-c', 'copy',
      // H.265 는 태그를 hvc1 로 박아야 Windows 기본 재생기와
      // 애플 기기에서 정상 재생된다. 기본값(hev1)이면 안 열리는 경우가 있다.
      // 그대로 이어붙일 때는 [_markHvc1] 이 따로 한다.
      if (s.codec == CodecChoice.hevc && !s.lossless) ...['-tag:v', 'hvc1'],
      // 파일 앞쪽에 인덱스를 배치한다. 큰 파일에서는 이 재배치 자체가
      // 파일을 한 번 다시 쓰는 작업이라 시간이 걸린다.
      // 원래 찍은 시각을 적어 둔다(파일 날짜는 그대로 만든 날).
      if (shotAt != null) ...[
        '-metadata',
        'creation_time=${creationTimeValue(shotAt)}',
      ],
      '-movflags', '+faststart',
      outPath,
    ];
  }

  /// 영상 한 개에 적용할 필터 체인.
  ///
  /// 순서가 중요하다:
  ///   회전 → HDR 톤매핑 → 크기 맞춤 → SAR 정규화 → 프레임레이트 고정
  ///
  /// ffmpeg 은 컨테이너의 회전 메타데이터를 자동으로 적용(autorotate)한 뒤
  /// 필터에 프레임을 넘긴다. 그래서 여기서 다루는 회전은 "화면에 보이는
  /// 상태에서 추가로 얼마나 더 돌릴 것인가"이고, 사용자가 목록에서 누르는
  /// 회전 버튼과 정확히 일치한다.
  static String buildFilterChain(
    ClipItem clip,
    OutputSettings s, {
    Fx? fx,
    String? stabDetect,
    String? stabFile,
    bool fadeIn = false,
    bool fadeOut = false,
    double duration = 0,
    double fadeSec = kFadeSec,
    TransitionStyle fadeColor = TransitionStyle.dipBlack,
  }) {
    final f = fx ?? clip.edit.fxAt(0, clip.userRotation);
    final parts = <String>[];

    // 비월주사 영상(캠코더의 1080i)을 그대로 줄이거나 다시 만들면 움직이는 곳에
    // 빗살무늬가 박힌다. 크기·방향을 바꾸기 전에 한 장면으로 합친다.
    if (clip.spec.interlaced) {
      parts.add('bwdif=mode=send_frame:deint=interlaced');
    }

    // 0) 픽셀 종횡비 정규화.
    // 옛날 DV/DVD 영상은 픽셀이 정사각형이 아니다(아나모픽). 예를 들어
    // 720×480 에 SAR 32:27 이면 실제로는 16:9 로 보여야 한다.
    // 정사각 픽셀로 먼저 펴 놓지 않으면 뒤의 scale 계산이 전부 틀어져서
    // 그 구간만 가로로 찌그러진 채 이어붙는다.
    // 회전보다 먼저 해야 축이 꼬이지 않는다.
    if (clip.spec.hasNonSquarePixels) {
      parts.add('scale=iw*sar:ih');
      parts.add('setsar=1');
    }

    // 1) 사용자 지정 회전 (시계방향)
    switch (f.rotation) {
      case 90:
        parts.add('transpose=1'); // 시계방향 90도
        break;
      case 180:
        // transpose 두 번보다 flip 두 번이 싸다.
        parts.add('hflip');
        parts.add('vflip');
        break;
      case 270:
        parts.add('transpose=2'); // 반시계방향 90도
        break;
    }

    // 2) HDR → SDR 톤매핑
    // 이걸 건너뛰면 HDR 로 찍은 요즘 폰 영상이 색 빠진 회색빛으로 나온다.
    if (clip.spec.isHdr) {
      parts.addAll([
        'zscale=t=linear:npl=100',
        'format=gbrpf32le',
        'zscale=p=bt709',
        'tonemap=tonemap=hable:desat=0',
        'zscale=t=bt709:m=bt709:r=tv',
        'format=yuv420p',
      ]);
    }

    // 2-1) 흔들림 줄이기(두 번 읽기). 크기를 맞추기 전, 원본 해상도에서 재고 다듬는다.
    // 재기(detect)는 여기까지의 체인 + vidstabdetect 로 끝낸다. 다듬기는 같은 자리에
    // 같은 순서로 들어가야 프레임이 맞는다.
    if (stabDetect != null) {
      parts.add('vidstabdetect=shakiness=6:accuracy=12:result=$stabDetect');
      return parts.join(',');
    }
    if (stabFile != null) {
      // 확대는 모든 조각에 같은 값(5%). 조각마다 알맞은 확대를 고르게 하면
      // 효과 경계로 나뉜 조각 사이에서 화면 크기가 툭 바뀐다.
      parts.add(
        'vidstabtransform=input=$stabFile:smoothing=15:optzoom=0:zoom=5'
        ':interpol=bicubic',
      );
      parts.add('unsharp=5:5:0.6:3:3:0.3');
    }

    // 3) 목표 크기에 맞춤
    final w = s.width;
    final h = s.height;
    final color = _toBt709(clip.spec);
    if (s.fitMode == FitMode.crop) {
      parts.add('scale=$w:$h:force_original_aspect_ratio=increase$color');
      parts.add('crop=$w:$h');
    } else {
      parts.add('scale=$w:$h:force_original_aspect_ratio=decrease$color');
      parts.add('pad=$w:$h:(ow-iw)/2:(oh-ih)/2:color=black');
    }

    // 4) 픽셀 종횡비를 1:1 로 고정.
    // 옛날 DV/아나모픽 영상은 SAR 이 1이 아니라서, 이걸 안 하면
    // 이어붙인 결과에서 특정 구간만 가로로 늘어나 보인다.
    parts.add('setsar=1');

    // 4-1) 속도. 시간축을 줄이거나 늘린 뒤 fps 가 프레임을 솎거나 채운다
    // (빠르게면 장면을 건너뛰고, 느리게면 같은 장면을 되풀이).
    if (f.speed != 1.0) {
      parts.add('setpts=(PTS-STARTPTS)/${f.speed.toStringAsFixed(6)}');
    }

    // 5) 프레임레이트 고정 (VFR → CFR)
    // 폰 영상은 대부분 가변 프레임레이트다. 고정하지 않으면
    // 뒤로 갈수록 소리와 화면이 어긋난다.
    parts.add('fps=${s.frameRate.toFFmpegArg()}');

    parts.add('format=yuv420p');
    // 어느 규칙으로 담은 색인지 적어 둔다([_toBt709]).
    parts.add(
      'setparams=range=tv:colorspace=bt709'
      ':color_primaries=bt709:color_trc=bt709',
    );

    // 6) 밝기. 톤매핑 뒤, 8비트로 내린 다음에 건다.
    final b = f.brightness;
    if (b != BrightnessLevel.normal) {
      parts.add('eq=gamma=${b.gamma.toStringAsFixed(2)}');
    }

    // 7) 이음매 페이드. fps 로 시간축을 고정한 뒤라야 시각이 정확하다.
    // 검은색은 fade 의 기본값이라 색 인자를 붙이지 않는다.
    final colorArg = fadeColor.ffmpegName == 'black'
        ? ''
        : ':color=${fadeColor.ffmpegName}';
    if (fadeIn) parts.add('fade=t=in:st=0:d=$fadeSec$colorArg');
    if (fadeOut && duration > fadeSec) {
      parts.add(
        'fade=t=out:st=${(duration - fadeSec).toStringAsFixed(3)}'
        ':d=$fadeSec$colorArg',
      );
    }

    return parts.join(',');
  }

  /// 색을 담는 규칙을 하나(bt709, 제한 범위)로 맞추는 scale 옵션.
  ///
  /// 옛 SD 영상은 bt601, 일부 폰은 전체 범위로 담는다. 결과물에는 규칙이 하나만
  /// 적히므로, 섞어 만들면 첫 영상과 규칙이 다른 영상의 색이 틀어진다.
  /// 규칙이 적혀 있지 않으면 재생기들처럼 크기로 짐작한다.
  static String _toBt709(VideoSpec v) {
    final cs = v.colorSpace ?? '';
    // HDR 은 톤매핑이 이미 bt709 로 바꿔 놓았다.
    final known =
        v.isHdr || cs.isNotEmpty && cs != 'unknown' && cs != 'reserved';
    final hd = v.rawWidth >= 1280 || v.rawHeight >= 720;
    return '${known ? '' : ':in_color_matrix=${hd ? 'bt709' : 'bt601'}'}'
        ':out_color_matrix=bt709:out_range=tv';
  }

  // --- 프로세스 실행 ------------------------------------------------------

  /// [onGpu] 면 그래픽카드로 압축하는 것이다. [gpuStallAfter] 동안 진행이 전혀
  /// 없으면 멈춘 것으로 보고 끈다([_kStalled]). 중지할 때는 [_stop] 을 보라.
  Future<RunResult> _runFFmpeg(
    List<String> args, {
    required String workingDirectory,
    void Function(int outTimeUs, double? speed, int totalSize)? onProgress,
    bool onGpu = false,
  }) async {
    final proc = await Process.start(
      tools.ffmpegPath,
      // 표준 입력으로 'q' 를 받아 스스로 끝나게 하려면 이 옵션이 없어야 한다.
      onGpu ? [...args.where((a) => a != '-nostdin')] : args,
      workingDirectory: workingDirectory,
      runInShell: false,
    );
    _procs.add(proc);
    if (onGpu) _onGpu.add(proc.pid);
    // 이미 끝난 것에 쓰면 나는 오류. 받아 두지 않으면 프로그램 오류로 번진다.
    unawaited(proc.stdin.done.catchError((_) {}));

    // 이 프로그램이 어떤 식으로 끝나든 ffmpeg 이 주인 없이 남지 않게 묶는다.
    ProcessGuard.attach(proc.pid);
    EncodePriority.add(proc.pid);

    // 띄우는 사이에 중지를 눌렀으면 이 프로세스는 [cancel] 이 보지 못했다.
    if (_cancelled || _aborting) unawaited(_stop(proc));

    // 파일과 파일 사이의 짧은 틈에 일시정지를 눌렀을 수 있다.
    // 그때 새로 뜬 프로세스는 얼지 않은 채로 달리기 시작하므로 여기서 잡는다.
    if (_paused) ProcessFreezer.freeze(proc.pid);

    final errBytes = <int>[];

    // -progress pipe:1 의 출력은 stdout 으로 나온다.
    // key=value 가 줄 단위로 오다가 progress=continue|end 로 블록이 끝난다.
    var pendingUs = 0;
    var pendingSize = 0;
    double? pendingSpeed;

    // ffmpeg 은 멈춰 있어도 같은 숫자를 계속 내보내므로 숫자가 바뀌는지를 본다.
    // 시각이 아니라 틱을 세어야 PC 가 절전에서 깨어났을 때 오래 멈췄던 것으로
    // 잘못 보지 않는다.
    var seenUs = -1, seenSize = -1;
    var quiet = Duration.zero;
    const tick = Duration(seconds: 5);
    final watch = !onGpu
        ? null
        : Timer.periodic(tick, (_) {
            // 편집 창에 CPU 를 양보하는 동안은 아주 느릴 수 있으므로 세지 않는다.
            if (_paused ||
                EncodePriority.lowered ||
                pendingUs != seenUs ||
                pendingSize != seenSize) {
              seenUs = pendingUs;
              seenSize = pendingSize;
              quiet = Duration.zero;
              return;
            }
            quiet += tick;
            if (quiet < gpuStallAfter) return;
            log.line('진행이 ${quiet.inSeconds}초 동안 없어 끕니다 (pid ${proc.pid})');
            _stalled.add(proc.pid);
            proc.kill(ProcessSignal.sigkill);
          });

    final stdoutDone = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          final idx = line.indexOf('=');
          if (idx <= 0) return;
          final key = line.substring(0, idx).trim();
          final value = line.substring(idx + 1).trim();

          switch (key) {
            case 'out_time_us':
            case 'out_time_ms':
              // out_time_ms 는 이름과 달리 마이크로초 단위다(ffmpeg 의 오래된 관행).
              // 둘 다 같은 값이라 어느 쪽이 와도 그대로 쓴다.
              final v = int.tryParse(value);
              if (v != null && v >= 0) pendingUs = v;
              break;
            case 'total_size':
              // 지금까지 출력 파일에 쓰인 바이트. 최종 용량을 실측으로
              // 역산하는 근거가 된다.
              final v = int.tryParse(value);
              if (v != null && v >= 0) pendingSize = v;
              break;
            case 'speed':
              final v = double.tryParse(value.replaceAll('x', '').trim());
              if (v != null && v > 0) pendingSpeed = v;
              break;
            case 'progress':
              onProgress?.call(pendingUs, pendingSpeed, pendingSize);
              break;
          }
        })
        .asFuture<void>();

    final stderrDone = proc.stderr.forEach(errBytes.addAll);

    final code = await proc.exitCode;
    watch?.cancel();
    await Future.wait([stdoutDone, stderrDone]).catchError((_) => <void>[]);
    _procs.remove(proc);
    _onGpu.remove(proc.pid);
    EncodePriority.remove(proc.pid);

    final stalled = _stalled.remove(proc.pid);
    return RunResult(
      stalled ? -1 : code,
      '',
      '${utf8.decode(errBytes, allowMalformed: true)}'
          '${stalled ? '\n$_kStalled' : ''}',
    );
  }

  // --- 더 다듬기 ------------------------------------------------------------

  /// 영상마다 소리 크기(LUFS)를 재서 보정값(dB)으로. 결과는 작업 폴더에 남겨
  /// 이어하기 때 다시 재지 않는다. 소리 없는 영상·재기 실패는 보정 없음(0).
  Future<Map<String, double>> _measureLoudness(
    List<ClipItem> clips,
    Directory jobDir,
    StreamController<JobProgress> out,
  ) async {
    final f = File(p.join(jobDir.path, 'loudness.json'));
    final saved = <String, double>{};
    try {
      if (f.existsSync()) {
        final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        m.forEach((k, v) {
          if (v is num) saved[k] = v.toDouble();
        });
      }
    } on Object {
      // 깨졌으면 다시 잰다.
    }
    final result = <String, double>{};
    for (var i = 0; i < clips.length; i++) {
      if (_cancelled) throw JobCancelledException();
      final c = clips[i];
      if (!c.spec.hasAudio) continue;
      // 편집이 끝난 결과를 잰다. 편집이 바뀌면 다시 잰다.
      final key = '${c.spec.path}|${c.spec.fileSize}|${c.edit.signature}';
      var lufs = saved[key];
      if (lufs == null) {
        out.add(
          JobProgress(
            stage: JobStage.preparing,
            progress: 0,
            fileIndex: i + 1,
            fileCount: clips.length,
            currentFile: c.spec.fileName,
            message: '소리 크기를 재는 중  ${i + 1} / ${clips.length}',
          ),
        );
        lufs = await measureEditedLoudness(c);
        if (_cancelled) throw JobCancelledException();
        saved[key] = lufs ?? double.nan;
        try {
          f.writeAsStringSync(
            jsonEncode({
              for (final e in saved.entries)
                if (!e.value.isNaN) e.key: e.value,
            }),
            flush: true,
          );
        } on Object {
          // 못 남겨도 이번 작업은 진행한다.
        }
      }
      final g = lufs == null ? 0.0 : loudnessGainDb(lufs);
      log.line(
        '소리 크기: ${c.spec.fileName} '
        '${lufs == null || lufs.isNaN ? '재지 못함' : '${lufs.toStringAsFixed(1)} LUFS'}'
        ' → ${g >= 0 ? '+' : ''}${g.toStringAsFixed(1)} dB',
      );
      if (g != 0) result[c.id] = g;
    }
    return result;
  }

  /// 편집이 끝난 결과(남긴 구간 · 그 구간의 소리 크기·끄기)의 통합 소리 크기.
  /// 메인 창 기능은 모두 편집 결과를 한 영상으로 본다. 그래서 편집 창에서
  /// 작게·크게로 손으로 맞춘 영상도 결과물 기준으로 다시 맞춰지고, 소리를 끈
  /// 곳은 재는 데서 빠진다(전부 껐으면 거의 무음 → 보정 없음). 속도는 소리
  /// 크기를 거의 바꾸지 않아 재는 데서 뺀다.
  Future<double?> measureEditedLoudness(ClipItem c) async {
    final pcs = c.pieces;
    // 조각이 너무 많으면 입력이 많아지므로 파일 전체로 잰다.
    if (pcs.length > 60) return measureLoudness(c.spec.path);
    final whole = !c.edit.isTrimmed && pcs.length == 1;
    final args = <String>['-hide_banner', '-nostdin', '-progress', 'pipe:1'];
    final chains = <String>[];
    for (var i = 0; i < pcs.length; i++) {
      final pc = pcs[i];
      if (!whole) {
        args.addAll([
          '-ss',
          pc.range.start.toStringAsFixed(3),
          '-t',
          pc.range.length.toStringAsFixed(3),
        ]);
      }
      args.addAll([
        ...SeekPlan.probeArgs(c.spec.path),
        '-i',
        c.spec.path,
      ]);
      final v = pc.fx.volume;
      chains.add(
        '[$i:a:0]aresample=48000,aformat=channel_layouts=stereo'
        '${v == VolumeLevel.normal ? '' : ',volume=${v.gain.toStringAsFixed(2)}'}'
        '[a$i]',
      );
    }
    final cat = [for (var i = 0; i < pcs.length; i++) '[a$i]'].join();
    chains.add(
      '${cat}concat=n=${pcs.length}:v=0:a=1,ebur128=framelog=quiet[o]',
    );
    args.addAll([
      '-filter_complex',
      chains.join(';'),
      '-map',
      '[o]',
      '-f',
      'null',
      '-',
    ]);
    final r = await _runFFmpeg(args, workingDirectory: p.dirname(c.spec.path));
    if (!r.ok) return null;
    final m = RegExp(r'I:\s+(-?[\d.]+) LUFS').allMatches(r.stderr).lastOrNull;
    return m == null ? null : double.tryParse(m.group(1)!);
  }

  /// 파일 전체의 통합 소리 크기(LUFS). 못 재면 null.
  Future<double?> measureLoudness(String path) async {
    final r = await _runFFmpeg([
      '-hide_banner',
      '-nostdin',
      '-progress',
      'pipe:1',
      ...SeekPlan.probeArgs(path),
      '-i',
      path,
      '-map',
      '0:a:0',
      '-af',
      'ebur128=framelog=quiet',
      '-f',
      'null',
      '-',
    ], workingDirectory: p.dirname(path));
    if (!r.ok) return null;
    final m = RegExp(r'I:\s+(-?[\d.]+) LUFS').allMatches(r.stderr).lastOrNull;
    return m == null ? null : double.tryParse(m.group(1)!);
  }

  /// 흔들림 재기(vidstabdetect). [range] 가 null 이면 영상 전체. 결과는 작업 폴더의
  /// [name] 파일. 이미 다 잰 것(.done)이 있으면 건너뛴다.
  Future<bool> _detectShake(
    ClipItem clip,
    TimeRange? range,
    Fx fx,
    OutputSettings s,
    Directory jobDir,
    String name,
    void Function(double) onProgress,
  ) async {
    final file = File(p.join(jobDir.path, name));
    final mark = File('${file.path}.done');
    if (mark.existsSync() && file.existsSync()) return true;
    final len = range?.length ?? clip.spec.durationSec;
    final sk = SeekPlan(clip.spec.path, range?.start ?? 0);
    final chain =
        sk.video(range?.length) +
        buildFilterChain(clip, s, fx: fx, stabDetect: name);
    final args = [
      '-hide_banner',
      '-nostdin',
      '-y',
      '-progress',
      'pipe:1',
      if (range != null) ...[
        ...sk.inputArgs,
        '-t',
        sk.inputLength(range.length).toStringAsFixed(3),
      ],
      ...SeekPlan.probeArgs(clip.spec.path),
      '-i',
      clip.spec.path,
      '-map',
      '0:V:0',
      '-an',
      '-vf',
      chain,
      '-f',
      'null',
      '-',
    ];
    final r = await _runFFmpeg(
      args,
      workingDirectory: jobDir.path,
      onProgress: (us, _, _) {
        if (len > 0) onProgress((us / 1e6 / len).clamp(0.0, 1.0));
      },
    );
    if (!r.ok || !file.existsSync()) {
      log.line('흔들림 재기 실패(이 조각은 그대로 만듦): ${clip.spec.fileName}');
      log.command(tools.ffmpegPath, args, cwd: jobDir.path);
      log.ffmpegOutput(r.stderr);
      return false;
    }
    mark.writeAsStringSync('ok', flush: true);
    return true;
  }

  // --- 보조 ---------------------------------------------------------------

  static Duration? _estimateRemaining(
    DateTime started,
    double processedDuration,
    double totalDuration,
  ) {
    if (processedDuration < 1 || totalDuration <= 0) return null;
    final elapsed = DateTime.now().difference(started).inMilliseconds / 1000.0;
    if (elapsed < 2) return null;
    // 실측 배속으로 남은 시간을 낸다. 초기 추정치보다 훨씬 정확하다.
    final rate = processedDuration / elapsed;
    if (rate <= 0) return null;
    final remainSec = (totalDuration - processedDuration) / rate;
    if (remainSec.isNaN || remainSec.isInfinite || remainSec < 0) return null;
    return Duration(seconds: remainSec.round().clamp(0, 60 * 60 * 24));
  }

  /// [_jobId] 를 테스트에서 확인하기 위한 통로.
  static String jobIdFor(List<ClipItem> clips, OutputSettings s) =>
      _jobId(clips, s);

  /// 입력 목록과 설정이 같으면 같은 작업 폴더를 쓴다 → 이어하기가 된다.
  static String _jobId(List<ClipItem> clips, OutputSettings s) {
    final sb = StringBuffer();
    for (final c in clips) {
      sb.write(c.spec.path);
      sb.write('|${c.spec.fileSize}|${c.userRotation}|${c.edit.signature}|');
    }
    sb.write(
      '${s.lossless}|${s.width}x${s.height}|${s.frameRate.toFFmpegArg()}',
    );
    if (!s.lossless) {
      if (s.smoothTransitions) {
        sb.write(
          '|smooth|${s.transitionStyle.name}|${s.transitionLength.name}',
        );
      }
      if (s.polish.any) {
        sb.write(
          '|polish|${s.polish.loudness}|${s.polish.wind}|${s.polish.stabilize}',
        );
      }
      if (s.fadeEnds) {
        // 처음·끝 페이드는 거치는 색(검정/흰색)과 길이를 따른다.
        sb.write(
          '|ends|${s.transitionStyle.endsDip.name}|${s.transitionLength.name}',
        );
      }
    }
    sb.write(
      '|${s.videoBitrate}|${s.audioBitrate}|${s.codec.name}|${s.fitMode.name}',
    );

    // FNV-1a 32bit. 암호학적 강도가 필요 없고 같은 폴더 안에서만
    // 구분되면 되므로 이걸로 충분하다.
    var hash = 0x811c9dc5;
    for (final unit in utf8.encode(sb.toString())) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// 다 만든 임시 파일을 저장할 이름으로 옮긴다. 같은 이름 파일은 사용자가
  /// 덮어쓰기에 동의한 것이라 바꿔치운다. 옮기기가 안 되면(다른 드라이브 등)
  /// 복사한 뒤 임시 파일을 지운다.
  void _moveIntoPlace(File temp, String outPath) {
    try {
      temp.renameSync(outPath);
      return;
    } on FileSystemException catch (e) {
      log.line('옮기기 실패, 복사로 대신함: ${e.message}');
    }
    try {
      temp.copySync(outPath);
    } on FileSystemException catch (e) {
      throw JobFailure(
        '완성한 영상을 저장할 이름으로 옮기지 못했습니다.',
        detail: '같은 이름의 파일이 다른 프로그램에서 열려 있으면 닫고 다시 해 주세요. (${e.message})',
      );
    }
    try {
      temp.deleteSync();
    } on Object {
      // 작업 폴더째 지워지므로 그냥 둔다.
    }
  }

  void _cleanup(Directory? dir) {
    if (dir == null) return;
    try {
      forceDeleteDir(dir);
      // 비어 있으면 부모(.videojoin_temp)도 치운다.
      // 읽기 전용 속성이 붙은 빈 폴더가 영상 폴더에 남던 문제가 있어서
      // 속성에 상관없이 지우는 쪽을 쓴다.
      final parent = dir.parent;
      if (parent.existsSync() &&
          p.basename(parent.path) == '.videojoin_temp' &&
          parent.listSync().isEmpty) {
        forceDeleteDir(parent, recursive: false);
      }
    } on Object {
      // 정리에 실패해도 결과물은 이미 만들어졌다. 조용히 넘어간다.
    }
  }

  static const _kSourceGone = '영상 파일을 찾을 수 없습니다. 이동하거나 지워졌을 수 있습니다.';

  /// 원본이 온전하지 않아(복사하다 끊김 등) 비어 버린 뒷부분의 길이(초). 없으면 null.
  ///
  /// ffmpeg 은 읽을 수 있는 데까지만 만들고 성공했다고 한다. 나머지는 멈춘 화면과
  /// 무음으로 채워지므로, 알려 주지 않으면 재생해 보기 전에는 모른다.
  /// [fps] 는 다시 만들 때의 프레임 수(그대로 이어붙이기면 null). 마지막 장면이 길게
  /// 이어지는 멀쩡한 영상도 있어서, 읽다가 난 오류가 함께 있을 때만 그렇게 본다.
  static double? missingTail(String stderr, double expected, double? fps) {
    if (!RegExp(
      'corrupt|partial file|error during demuxing|invalid nal unit|'
      'truncat|ended prematurely|invalid data found',
      caseSensitive: false,
    ).hasMatch(stderr)) {
      return null;
    }
    double made;
    if (fps != null) {
      final m = RegExp(r'frame=\s*(\d+)').allMatches(stderr).lastOrNull;
      if (m == null) return null;
      // 끝에 늘려 붙인 1초(kVideoTailPad)는 진짜 장면이 아니다.
      made = int.parse(m.group(1)!) / fps;
      if (made < expected - 0.2) made -= 1;
    } else {
      final m = RegExp(
        r'time=(\d+):(\d+):(\d+\.\d+)',
      ).allMatches(stderr).lastOrNull;
      if (m == null) return null;
      made =
          int.parse(m.group(1)!) * 3600.0 +
          int.parse(m.group(2)!) * 60 +
          double.parse(m.group(3)!);
    }
    final lost = expected - made;
    return lost > 1 ? lost.clamp(0, expected).toDouble() : null;
  }

  /// 완성된 작업 아래에 보여 줄 말. 문제가 없으면 null.
  static String? brokenNotice(Map<String, double> broken) {
    if (broken.isEmpty) return null;
    final first = broken.entries.first;
    final more = broken.length > 1 ? ' 외 ${broken.length - 1}개' : '';
    final lost = formatDurationKorean(first.value.roundToDouble());
    return '끝까지 읽지 못한 영상이 있습니다: ${first.key} (뒷부분 약 $lost 없음)$more\n'
        '복사가 덜 된 파일일 수 있습니다. 원본을 확인해 주세요.';
  }

  /// 다 만든 파일을 열어 보고, 예상과 다르면 알려 줄 말을 돌려준다.
  ///
  /// ffmpeg 은 소리나 뒷부분을 빠뜨리고도 성공했다고 할 때가 있다.
  Future<String?> _inspect(
    String path, {
    required double seconds,
    required bool lossless,
    required bool wantAudio,
  }) async {
    final res = await runCaptured(tools.ffprobePath, [
      '-v',
      'error',
      '-print_format',
      'json',
      '-show_entries',
      'stream=codec_type,codec_name,sample_rate,duration,nb_frames',
      path,
    ], timeout: const Duration(seconds: 60));
    try {
      final streams = ((jsonDecode(res.stdout) as Map)['streams'] as List)
          .cast<Map<String, dynamic>>();
      log.line('결과 확인(예상 ${seconds.toStringAsFixed(2)}초): ${jsonEncode(streams)}');
      return resultNotice(
        streams,
        seconds: seconds,
        lossless: lossless,
        wantAudio: wantAudio,
      );
    } on Object {
      log.line('결과 확인 못 함: ${res.stderr}');
      return null;
    }
  }

  /// 만든 파일([streams] 는 ffprobe 결과)이 예상과 다르면 보여 줄 말. 멀쩡하면 null.
  static String? resultNotice(
    List<Map<String, dynamic>> streams, {
    required double seconds,
    required bool lossless,
    required bool wantAudio,
  }) {
    Map<String, dynamic>? find(String type) =>
        streams.where((s) => s['codec_type'] == type).firstOrNull;
    double number(Object? v) => double.tryParse('$v') ?? 0;
    // 조각마다 남는 여백이나 원본에 적힌 길이의 오차로는 걸리지 않을 만큼.
    bool tooShort(double made, double want) => made < want * 0.98 - 2;
    const check = '재생해서 확인해 주세요.';

    final shown = number(find('video')?['duration']);
    if (tooShort(shown, seconds)) {
      return '만든 영상이 예상보다 짧습니다 (예상 ${formatDurationKorean(seconds)}, '
          '실제 ${formatDurationKorean(shown)}). $check';
    }
    if (!wantAudio) return null;
    final audio = find('audio');
    if (audio == null) return '만든 영상에 소리가 들어 있지 않습니다. $check';
    // 중간이 비어도 소리 길이는 그대로 적히므로, 담긴 양(한 토막 1024표본)을 센다.
    // 그대로 이어붙이면 원본의 소리 형식마다 한 토막의 크기가 달라 세지 않는다.
    final rate = number(audio['sample_rate']);
    if (lossless || rate <= 0) return null;
    if (tooShort(number(audio['nb_frames']) * 1024 / rate, shown)) {
      return '만든 영상에서 소리가 일부 빠졌을 수 있습니다. $check';
    }
    return null;
  }

  /// 저장 공간·권한·파일 없음처럼 만드는 방법을 바꿔도 소용없는 오류인가.
  static bool _diskProblem(String stderr) {
    final s = stderr.toLowerCase();
    return s.contains('no space left') ||
        s.contains('permission denied') ||
        s.contains('access is denied') ||
        s.contains('no such file');
  }

  static bool _looksLikeGpuFailure(String stderr) {
    final s = stderr.toLowerCase();
    // 만들다가 난 오류에는 인코더 이름이 늘 섞여 있다. 저장 공간이나 파일 문제는
    // 다시 해도 같으므로(공간이 찰 때까지 또 만든다) 그래픽카드 탓으로 보지 않는다.
    if (_diskProblem(stderr)) return false;
    return s.contains(_kStalled) ||
        s.contains('nvenc') ||
        s.contains('cuda') ||
        s.contains('qsv') ||
        s.contains('amf') ||
        s.contains('no capable devices') ||
        s.contains('driver does not support');
  }

  /// [_friendlyError] 가 원인을 아는 오류인가(사용자가 고칠 수 있는 것).
  /// 크기 맞추기 실패와 알 수 없는 오류는 프로그램 쪽 문제라 false.
  static bool _knownError(String stderr) {
    final s = stderr.toLowerCase();
    return s.contains('no space left') ||
        s.contains('permission denied') ||
        s.contains('access is denied') ||
        s.contains('invalid data found') ||
        s.contains('moov atom not found') ||
        s.contains('no such file');
  }

  static String _friendlyError(String stderr, String fileName) {
    final s = stderr.toLowerCase();
    if (s.contains('no space left')) {
      return '저장 공간이 부족합니다.';
    }
    if (s.contains('permission denied') || s.contains('access is denied')) {
      return '파일에 접근할 권한이 없습니다.';
    }
    if (s.contains('invalid data found') || s.contains('moov atom not found')) {
      return fileName.isEmpty
          ? '영상 파일이 손상되었습니다.'
          : '$fileName 파일이 손상되어 읽을 수 없습니다.';
    }
    if (s.contains('no such file')) {
      return _kSourceGone;
    }
    if (s.contains('height not divisible') ||
        s.contains('width not divisible')) {
      return '영상 크기를 맞추는 데 실패했습니다.';
    }
    return fileName.isEmpty
        ? '영상을 만드는 중 문제가 발생했습니다.'
        : '$fileName 처리 중 문제가 발생했습니다.';
  }
}

/// 이음매 페이드 길이(초). 어두워지는 데 0.5초, 밝아지는 데 0.5초.
const double kFadeSec = 0.5;

/// 1단계에서 만드는 조각 하나 = 영상 한 개의 한 구간.
class SegmentUnit {
  final ClipItem clip;

  /// 원래 목록에서 몇 번째 영상인가(로그·진행 표시용).
  final int clipIndex;
  final TimeRange range;

  /// 영상을 잘랐는가. 자르지 않았으면 -ss/-t 없이 통째로 쓴다 —
  /// 길이를 못 읽은 영상(durationSec 0)도 그대로 처리되게 하기 위해서다.
  final bool trimmed;

  /// 이 조각에 거는 효과(소리·밝기·속도·회전). 겹치기 전환 조각이면 앞 영상 쪽.
  final Fx fx;
  final bool fadeIn;
  final bool fadeOut;
  final double fadeSec;
  final TransitionStyle fadeColor;

  /// 겹치기 전환 조각이면 두 입력 정보. 이때 [clip]·[range] 는 앞 영상 쪽.
  final TransitionJoin? join;

  const SegmentUnit({
    required this.clip,
    required this.clipIndex,
    required this.range,
    required this.trimmed,
    this.fx = Fx.none,
    this.fadeIn = false,
    this.fadeOut = false,
    this.fadeSec = kFadeSec,
    this.fadeColor = TransitionStyle.dipBlack,
    this.join,
  });

  /// 결과물에서의 길이(속도 반영).
  double get duration => join != null
      ? join!.d
      : (trimmed ? range.length : clip.spec.durationSec) / fx.speed;
}
