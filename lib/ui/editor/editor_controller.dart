import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../engine/frame_grabber.dart';
import '../../engine/still_finder.dart';
import '../../engine/models.dart';
import '../../player/audio_track.dart';
import '../../player/clip_player.dart';
import '../../state/app_state.dart';
import 'edit_pieces.dart';

export 'editor_cut_actions.dart';
export 'editor_fx_actions.dart';

/// 되돌리기용으로 찍어 두는 한 장면.
class _Snapshot {
  final EditPieces pieces;
  final ClipEdit fx;
  final int rotation;
  const _Snapshot(this.pieces, this.fx, this.rotation);
}

/// 영상 손보기 창의 화면 밖 상태와 동작 전부.
///
/// 화면(위젯)은 이 객체를 그리고 입력을 넘기기만 한다. 위젯 없이도 만들어
/// 시험할 수 있도록 [state]·[clip]·[grabber] 는 밖에서 받고, 재생기는
/// [player] 로 바꿔 끼우거나 [createPlayer] 를 꺼서 아예 없앨 수 있다.
/// 소리 모양 읽기(ffmpeg)는 [loadAudio] 로 끈다.
class ClipEditorController extends ChangeNotifier {
  /// 장면 띠의 칸 수.
  static const int stripCount = 12;

  final AppState state;
  final ClipItem clip;
  final FrameGrabber grabber;

  EditPieces pieces;

  /// 소리·밝기·속도(영상 전체 값)와 구간 효과. [ClipEdit.keep] 은 쓰지 않는다
  /// (자르기는 [pieces]). 바꾸는 동작은 editor_fx_actions.dart.
  ClipEdit fx;

  /// 영상 전체 회전. 구간 회전은 [fx] 의 rotationAt.
  int rotation;

  VolumeLevel get volume => fx.volume;
  BrightnessLevel get brightness => fx.brightness;
  final List<_Snapshot> _undo = [];

  double pos = 0;

  /// 멈춰 있을 때 보이는 장면.
  String? frame;
  bool frameLoading = false;
  int _frameReq = 0;
  Timer? _frameTimer;
  List<String?> strip = const [];

  String? hint;
  Timer? _hintTimer;

  // 끌어서 고른 구간. 둘 다 null 이면 고른 것이 없다.
  double? selA;
  double? selB;
  double? dragStart;

  // 재생
  ClipPlayer? _player;
  AudioTrack? audio;
  bool audioLoading = false;

  // 멈춘 장면 찾기(editor_cut_actions.dart).
  /// 같은 실행 안에서는 한 번 잰 값을 다시 쓴다(파일 키 → 잰 값).
  static final Map<String, List<StillSample>> stillCache = StillFinder.cache;

  /// 장면 띠를 끌기 시작할 때 재생 중이었는지(editor_cut_actions.dart).
  static final Expando<bool> dragWasPlaying = Expando();
  List<StillSample>? stillSamples;
  bool stillSearching = false;
  double stillProgress = 0;

  /// 처음·끝 자동 다듬기를 위해 재는 중(editor_cut_actions.dart).
  /// 멈춘 장면 목록과 따로 둔다 — 그쪽 표시를 열지 않으려고.
  bool autoTrimming = false;
  double autoTrimProgress = 0;

  /// 이 길이 이상 멈춘 곳만 보여준다.
  double stillMinSec = 30;
  static const List<double> stillMinChoices = [10, 30, 300];

  /// 목록에서 체크를 끈 구간(시작 시각). 찾으면 모두 체크된 상태로 시작한다.
  final Set<double> stillUnchecked = {};
  String get stillKey => StillFinder.keyOf(spec);

  /// 빨리 보기 단계. 미리 볼 때만 빨라진다(만들어지는 영상은 그대로).
  static const List<double> speeds = [0.5, 1.0, 1.5, 2.0, 3.0];

  /// 편집 창을 닫았다 열어도(다음·이전 영상 포함) 유지하되, 프로그램을 다시 켜면
  /// 1배로 돌아온다. 끝나도 기억하면 다음에 켰을 때 빠른 줄 모르고 당황한다.
  static double _sessionSpeed = 1.0;
  double speed = _sessionSpeed;

  /// 이 속도의 소리를 만드는 중(그동안은 소리 없이 빨리 본다).
  bool speedAudioLoading = false;

  /// 재생 중에 자리를 옮기면 잠깐 멈췄다가 이 타이머가 끝날 때 새 자리에서
  /// 다시 튼다. 버튼을 연달아 누르거나 끄는 동안 매번 다시 띄우지 않으려고.
  Timer? _resumeTimer;
  static const Duration resumeDelay = Duration(milliseconds: 250);

  /// 재생이 멈춘 뒤 정지 장면이 준비될 때까지는 재생기의 마지막 화면을 둔다.
  /// 바로 정지 장면으로 바꾸면 한순간 옛 장면이 번쩍인다.
  bool showPlayerFrame = false;

  bool _disposed = false;

  ClipEditorController({
    required this.state,
    required this.clip,
    required this.grabber,
    ClipPlayer? player,
    bool createPlayer = true,
    bool loadAudio = true,
  }) : pieces = EditPieces.fromKeep(clip.spec.durationSec, clip.edit.keep),
       fx = clip.edit.copyWith(keep: const []),
       rotation = clip.userRotation {
    final e = clip.edit;
    // 메인 창에서 고른 기준으로 시작한다(결과 창에서 [열기] 해도 같은 목록).
    stillMinSec = state.stillMinSec;
    pos = e.keep.isNotEmpty ? e.keep.first.start : 0;
    stillSamples = stillCache[stillKey];
    frame = clip.thumbnailPath;
    requestFrame(immediate: true);
    unawaited(_loadStrip());

    final p =
        player ??
        (createPlayer ? ClipPlayer(tools: grabber.tools, spec: spec) : null);
    _player = p;
    if (p != null) {
      p.position.addListener(_onPlayerPosition);
      p.playing.addListener(_onPlayerState);
      if (spec.hasAudio && loadAudio) _loadAudio(p);
    }
  }

  VideoSpec get spec => clip.spec;
  double get dur => spec.durationSec;
  bool get canTrim => dur >= kMinRangeSec * 2;

  /// 재생 중(자리를 옮겨 다시 틀기를 기다리는 동안도 재생 중으로 본다).
  bool get playing => (_player?.playing.value ?? false) || _resumeTimer != null;
  ClipPlayer? get player => _player;
  bool get canUndo => _undo.isNotEmpty;
  bool get disposed => _disposed;

  ({double lo, double hi})? get sel {
    final a = selA, b = selB;
    if (a == null || b == null) return null;
    final lo = a < b ? a : b;
    final hi = a < b ? b : a;
    if (hi - lo < kMinRangeSec) return null;
    return (lo: lo, hi: hi);
  }

  /// 처음 상태에서 뭔가 바뀌었는가. [처음 상태로] 를 켤지 정한다.
  bool get isEdited =>
      pieces.toKeep().isNotEmpty || !fx.isDefault || rotation != 0;

  /// 전부 뺀 상태. 이대로는 적용할 수 없다.
  bool get nothingLeft =>
      pieces.toKeep().isEmpty && !pieces.pieces.every((p) => p.keep);

  /// 지금 고른 내용을 저장 형태로. 영상 전체 회전은 [apply] 가 따로 쓴다.
  ClipEdit get currentEdit => fx.copyWith(keep: pieces.toKeep());

  /// 화면에 알린다. [ClipEditorCutActions] 확장에서도 쓰므로 공개해 둔다.
  void refresh() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    final p = _player;
    if (p != null) {
      p.position.removeListener(_onPlayerPosition);
      p.playing.removeListener(_onPlayerState);
      p.onEnded = null;
      p.dispose();
    }
    _frameTimer?.cancel();
    _hintTimer?.cancel();
    _resumeTimer?.cancel();
    _holdTimer?.cancel();
    super.dispose();
  }

  // --- 준비 ---

  void _loadAudio(ClipPlayer player) {
    audioLoading = true;
    AudioPrep(grabber.tools)
        .prepare(spec)
        .then((t) {
          if (_disposed) return;
          player.audio = t;
          audio = t;
          audioLoading = false;
          refresh();
          // 꾹 눌러 2배로 감을 때 쓸 소리를 미리 만들어 둔다(몇 초).
          if (t != null) _ensureSpeedAudio(2.0, quiet: speed != 2.0);
          if (t != null && speed != 1.0) {
            // 빨리 보기 중이면 그 속도의 소리를 만든 뒤에 붙인다.
            _ensureSpeedAudio(speed);
          } else if (t != null && player.playing.value) {
            // 소리를 읽는 동안 이미 재생을 눌렀으면 소리 없이 돌고 있다.
            // 지금 자리에서 다시 틀어 소리를 붙인다.
            playFrom(pos);
          }
        })
        .catchError((Object _) {
          if (_disposed) return;
          audioLoading = false;
          refresh();
        });
  }

  Future<void> _loadStrip() async {
    if (dur <= 0) return;
    final list = await grabber.filmstrip(spec, stripCount);
    if (_disposed) return;
    strip = list;
    refresh();
  }

  // --- 재생 ---

  void _onPlayerPosition() {
    final p = _player;
    if (p == null || !p.playing.value || _disposed) return;
    // 자리를 옮겨 다시 틀기를 기다리는 동안 옛 재생의 위치로 되돌아가지 않게.
    if (_resumeTimer != null) return;
    final v = p.position.value;
    if ((v - pos).abs() < 0.03) return;
    pos = v.clamp(0.0, dur);
    refresh();
  }

  void _onPlayerState() {
    if (_disposed) return;
    if (_player?.playing.value ?? false) {
      // 다시 틀기 시작했으면 재생 화면을 보인다(멈춘 사이에 요청한 정지 장면이
      // 늦게 도착해 재생 화면을 가리지 않게).
      showPlayerFrame = true;
    } else if (!playing) {
      // 멈춘 자리의 선명한 장면을 가져온다.
      requestFrame(immediate: true);
    }
    refresh();
  }

  /// 지금 자리에서 재생한다. 뺀 구간은 건너뛴다 — 결과물 그대로 들린다.
  void play() {
    if (_disposed || _player == null || dur <= 0) return;
    var from = pos;
    if (from >= dur - 0.15) from = 0;
    playFrom(from);
  }

  void playFrom(double from) {
    final p = _player;
    if (p == null || _disposed) return;
    var i = pieces.indexAt(from);
    if (!pieces.pieces[i].keep) {
      final next = _nextKept(i);
      if (next == null) {
        // 뒤에 남은 구간이 없으면 맨 앞의 남은 구간부터.
        final first = _nextKept(-1);
        if (first == null) return;
        i = first;
      } else {
        i = next;
      }
      from = pieces.pieces[i].start;
    }
    final piece = pieces.pieces[i];
    final isLast = i == pieces.pieces.length - 1;
    final index = i;
    // 구간 효과(속도·소리)가 바뀌는 곳에서 끊어 그 구간의 값으로 다시 튼다.
    final here = fx.fxAt(from, rotation);
    double? fxEnd;
    for (final b in fx.fxBounds) {
      if (b > from + 0.01 && b < piece.end - 0.01) {
        fxEnd = b;
        break;
      }
    }
    p.onEnded = () {
      if (_disposed) return;
      if (fxEnd != null) {
        playFrom(fxEnd);
        return;
      }
      final n = _nextKept(index);
      if (n != null) {
        playFrom(pieces.pieces[n].start);
      } else {
        refresh();
      }
    };
    pos = from;
    showPlayerFrame = true;
    // 멈춘 사이에 요청해 둔 정지 장면은 버린다. 늦게 도착하면 재생 화면 대신
    // 그 사진이 계속 보인다(속도를 바꾼 직후 화면이 멈춘다).
    _frameTimer?.cancel();
    _frameReq++;
    frameLoading = false;
    // 실제 재생 배속 = 미리보기 속도(또는 꾹 눌러 훑기) × 구간 속도.
    final total = (holding ? holdSpeed : speed) * here.speed;
    _playSpeed = total;
    if (total != 1.0 && !holding) _ensureSpeedAudio(total);
    refresh();
    unawaited(
      p.play(
        from,
        untilSec: fxEnd ?? (isLast ? null : piece.end),
        // 5·10배로 훑을 때는 소리가 알아들을 수 없으니 끄고 키프레임만 푼다.
        muted: here.volume == VolumeLevel.mute || (holding && holdSpeed >= 5),
        gain: here.volume.gain,
        speed: total,
        // 10배 이상은 키프레임만. 그 아래는 모든 장면을 풀고, 못 따라가면 재생기가
        // 알아서 키프레임으로 내려간다.
        keyOnly: total >= 10,
      ),
    );
  }

  /// 지금 재생 중인 실제 배속(미리보기 속도 × 구간 속도).
  double _playSpeed = 1.0;

  // --- 꾹 눌러 훑기 ---
  //
  // 화면·◀▶ 버튼·방향키를 누르고 있는 동안 빠르게 훑는다. 처음 2배, 3초 뒤 5배,
  // 10초 뒤 10배. 손을 떼면 원래대로(재생 중이었으면 원래 속도로 이어 재생,
  // 멈춰 있었으면 그 자리에 멈춤). 뒤로는 키프레임 장면을 이어 보여준다.

  int _holdDir = 0;
  Timer? _holdTimer;
  final Stopwatch _holdWatch = Stopwatch();
  bool _holdWasPlaying = false;
  bool _skimBusy = false;

  /// 누르고 있는 동안의 배속(0 이면 누르고 있지 않다).
  double holdSpeed = 0;

  bool get holding => _holdDir != 0;

  /// 앞(1)으로 훑는지 뒤(-1)로 훑는지. 0 이면 누르고 있지 않다.
  int get holdDirection => _holdDir;

  /// 누른 시간에 따른 배속.
  static double holdSpeedFor(Duration held) {
    if (held < const Duration(milliseconds: 2500)) return 2;
    if (held < const Duration(seconds: 5)) return 5;
    return 10;
  }

  /// 키로 시작한 훑기에서 그 키가 아직 눌려 있는지(다른 창으로 넘어가 손 뗌을
  /// 못 받는 경우를 대비해 틱마다 확인한다).
  bool Function()? _stillPressed;

  void startHold(int dir, {bool Function()? stillPressed}) {
    if (_holdDir != 0 || _disposed || dur <= 0 || dir == 0) return;
    _stillPressed = stillPressed;
    _holdWasPlaying = playing;
    _resumeTimer?.cancel();
    _resumeTimer = null;
    _holdDir = dir > 0 ? 1 : -1;
    _holdWatch
      ..reset()
      ..start();
    holdSpeed = holdSpeedFor(Duration.zero);
    if (_holdDir > 0) {
      playFrom(pos);
    } else {
      _stopPlayer();
      _skim();
    }
    _holdTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _holdTick(),
    );
    refresh();
  }

  void _holdTick() {
    if (_disposed || _holdDir == 0) return;
    final pressed = _stillPressed;
    if (pressed != null && !pressed()) {
      endHold();
      return;
    }
    final s = holdSpeedFor(_holdWatch.elapsed);
    if (_holdDir > 0) {
      if (s != holdSpeed) {
        holdSpeed = s;
        final p = _player;
        if (p != null && p.playing.value) {
          // 끊지 않고 새 배속으로 넘겨받는다(10배만 키프레임).
          p.switchSpeed(s, keyOnly: s >= 10);
        } else {
          playFrom(pos);
        }
      }
    } else {
      holdSpeed = s;
      // 0.25초마다 배속만큼 뒤로(2배면 0.5초, 10배면 2.5초).
      final next = pos - s * 0.25;
      pos = next < 0 ? 0 : next;
      _skim();
    }
    refresh();
  }

  /// 뒤로 훑을 때 지금 자리의 키프레임 장면. 앞 장면이 나오기 전에는 새로
  /// 요청하지 않는다(요청마다 앞 것을 버리면 느린 PC 에서 아무것도 안 보인다).
  void _skim() {
    if (_skimBusy || _disposed) return;
    _skimBusy = true;
    final at = pos;
    grabber.frameAt(spec, at, width: 640, waitTurn: false, keyOnly: true).then((
      path,
    ) {
      _skimBusy = false;
      if (_disposed || _holdDir >= 0) return;
      if (path != null) {
        frame = path;
        showPlayerFrame = false;
        refresh();
      }
    });
  }

  void endHold() {
    if (_holdDir == 0) return;
    _holdTimer?.cancel();
    _holdTimer = null;
    _holdWatch.stop();
    _holdDir = 0;
    holdSpeed = 0;
    if (_holdWasPlaying) {
      playFrom(pos); // 원래 속도로
    } else {
      stop();
      requestFrame(immediate: true);
    }
    refresh();
  }

  int? _nextKept(int after) {
    for (var j = after + 1; j < pieces.pieces.length; j++) {
      if (pieces.pieces[j].keep) return j;
    }
    return null;
  }

  void stop() {
    _resumeTimer?.cancel();
    _resumeTimer = null;
    _stopPlayer();
  }

  void _stopPlayer() {
    final p = _player;
    if (p == null || !p.playing.value) return;
    p.onEnded = null;
    unawaited(p.stop());
  }

  // --- 빨리 보기 ---

  void setSpeed(double s) {
    if (s == speed || !speeds.contains(s)) return;
    speed = s;
    _sessionSpeed = s;
    if (s != 1.0) _ensureSpeedAudio(s);
    // 재생 중이면 그 자리에서 새 속도로 이어 간다.
    if (playing) {
      _resumeTimer?.cancel();
      _resumeTimer = null;
      playFrom(pos);
    }
    refresh();
  }

  /// 곰플레이어처럼 C(빠르게)·X(느리게)·Z(1배).
  void faster() {
    final i = speeds.indexOf(speed);
    if (i >= 0 && i < speeds.length - 1) setSpeed(speeds[i + 1]);
  }

  void slower() {
    final i = speeds.indexOf(speed);
    if (i > 0) setSpeed(speeds[i - 1]);
  }

  void normalSpeed() => setSpeed(1.0);

  /// 이 속도의 소리를 만든다(음 높이 유지). 다 되면 재생 중일 때 다시 틀어 붙인다.
  void _ensureSpeedAudio(double s, {bool quiet = false}) {
    final p = _player;
    final base = audio;
    if (p == null || base == null || p.spedAudio.containsKey(s)) return;
    if (!quiet) {
      speedAudioLoading = true;
      refresh();
    }
    AudioPrep(grabber.tools).prepareSpeed(base, s).then((t) {
      if (_disposed) return;
      if (t != null) p.spedAudio[s] = t;
      // 다른 속도로 바꾼 사이에 끝났으면 지금 속도의 준비 상태를 따른다.
      speedAudioLoading =
          _playSpeed != 1.0 &&
          !p.spedAudio.containsKey(_playSpeed) &&
          audio != null;
      if (t != null && _playSpeed == s && playing) playFrom(pos);
      refresh();
    });
  }

  void togglePlay() => playing ? stop() : play();

  // --- 장면 ---

  /// 끌고 있는 동안에는 매번 뽑지 않고 손이 멈추면 뽑는다.
  /// 늦게 도착한 옛 장면이 새 장면을 덮지 않도록 요청 번호로 거른다.
  void requestFrame({bool immediate = false}) {
    _frameTimer?.cancel();
    void go() async {
      final req = ++_frameReq;
      final at = pos;
      frameLoading = true;
      refresh();
      final path = await grabber.frameAt(spec, at, waitTurn: false);
      if (_disposed || req != _frameReq) return;
      frameLoading = false;
      if (path != null) {
        frame = path;
        // 다시 틀기를 기다리는 동안에도 새 자리의 장면을 보여준다.
        if (!(_player?.playing.value ?? false)) showPlayerFrame = false;
      }
      refresh();
    }

    if (immediate) {
      go();
    } else {
      _frameTimer = Timer(const Duration(milliseconds: 140), go);
    }
  }

  /// 자리를 옮긴다. 재생 중이었으면 잠깐 멈췄다가 새 자리에서 이어서 튼다
  /// (멈춘 동안 새 자리의 장면을 보여준다). 연달아 옮기면 마지막 자리에서 한 번만.
  void seek(double t, {bool immediate = false}) {
    final wasPlaying = playing;
    _stopPlayer();
    final max = dur <= 0 ? 0.0 : dur - 0.05;
    pos = t.clamp(0.0, max < 0 ? 0.0 : max);
    refresh();
    requestFrame(immediate: immediate);
    if (wasPlaying) {
      _resumeTimer?.cancel();
      _resumeTimer = Timer(resumeDelay, () {
        _resumeTimer = null;
        if (!_disposed) playFrom(pos);
      });
    }
  }

  void showHint(String msg) {
    _hintTimer?.cancel();
    hint = msg;
    refresh();
    _hintTimer = Timer(const Duration(seconds: 4), () {
      if (_disposed) return;
      hint = null;
      refresh();
    });
  }

  // --- 되돌리기 ---

  /// 되돌리기용으로 지금 상태를 찍어 둔다. 바꾸기 직전에 부른다.
  void remember() {
    _undo.add(_Snapshot(pieces.copy(), fx, rotation));
    if (_undo.length > 50) _undo.removeAt(0);
  }

  void undo() {
    if (_undo.isEmpty) return;
    stop();
    final s = _undo.removeLast();
    pieces = s.pieces;
    fx = s.fx;
    rotation = s.rotation;
    selA = selB = null;
    refresh();
  }

  /// 자른 것·소리·밝기·회전을 모두 처음으로. 되돌리기로 다시 살릴 수 있다.
  void resetAll() {
    stop();
    remember();
    pieces = EditPieces(dur, [EditPiece(0, dur, true)]);
    fx = ClipEdit.none;
    rotation = 0;
    selA = selB = null;
    refresh();
  }

  // 소리·밝기·속도·회전을 바꾸는 동작은 editor_fx_actions.dart.

  // --- 적용 ---

  /// 고른 내용을 영상에 저장한다. 전부 뺀 상태면 안내만 하고 false.
  /// 창을 닫는 일은 부른 쪽이 한다.
  /// 창을 열 때와 달라진 것이 있는지([취소] 때 물어볼지).
  bool get hasUnsaved =>
      currentEdit != clip.edit || rotation != clip.userRotation;

  bool apply() {
    stop();
    if (nothingLeft) {
      showHint('남는 것이 없습니다. 뺀 구간을 눌러 [선택한 구간 다시 넣기]로 살려 주세요.');
      return false;
    }
    state.setClipEdit(clip.id, currentEdit);
    final delta = rotation - clip.userRotation;
    if (delta != 0) state.rotateClip(clip.id, delta);
    return true;
  }
}
