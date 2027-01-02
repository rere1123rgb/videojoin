part of 'app_state.dart';

// 확장 메서드 안에서 notifyListeners 를 부르는 건 의도된 것이다. 이 파일들은
// AppState 의 한 부분일 뿐이라 알림 시점과 순서가 원래와 같다.
// ignore_for_file: invalid_use_of_protected_member

/// 초기화·바로가기·화면 배율 같은 시작 단계 동작.
extension AppStateInit on AppState {
  // --- 초기화 ---------------------------------------------------------------

  Future<void> init() async {
    final found = FFTools.locate();
    if (found == null) {
      fatalError =
          'ffmpeg 파일을 찾을 수 없습니다.\n'
          '프로그램을 다시 설치해 주세요.';
      initialized = true;
      notifyListeners();
      return;
    }
    tools = found;

    _prefs = await SharedPreferences.getInstance();
    outputDir = _prefs?.getString('outputDir') ?? AppState._defaultOutputDir();
    useGpu = _prefs?.getBool('useGpu') ?? true;
    uiScaleBoost = _prefs?.getDouble('uiScaleBoost') ?? 1.0;
    editorZoom = (_prefs?.getDouble('editorZoom') ?? 1.0).clamp(0.5, 2.0);
    editorPreviewH = _prefs?.getDouble('editorPreviewH');
    stopOnMark = _prefs?.getBool('stopOnMark') ?? false;
    final steps = _prefs?.getStringList('seekSteps');
    if (steps != null && steps.length == 3) {
      final v = steps.map(double.tryParse).toList();
      if (v.every((x) => x != null && x >= 0.1 && x <= 3600)) {
        seekSteps = v.cast<double>();
      }
    }
    updateAuto = _prefs?.getBool('updateAuto') ?? false;
    // 예전 '켤 때 업데이트 알림 띄우지 않기'는 '켤 때 업데이트 체크하지 않기'로 합쳤다.
    // 그 체크를 켜 두었던 사람은 켤 때 묻지 않기를 원한 것이라 그대로 옮긴다.
    updateNoCheck =
        _prefs?.getBool('updateNoCheck') ??
        (_prefs?.getBool('updateNoPopup') ?? false);
    updateSkipVersion = _prefs?.getInt('updateSkipVersion');
    updateIntroShown = _prefs?.getBool('updateIntroShown') ?? false;
    updateShowNotes = _prefs?.getBool('updateShowNotes') ?? true;
    openFolderWhenDone = _prefs?.getBool('openFolderWhenDone') ?? false;
    unseenNotices = _prefs?.getStringList('unseenNotices') ?? const [];
    preventSleep = _prefs?.getBool('preventSleep') ?? false;
    smoothTransitions = _prefs?.getBool('smoothTransitions') ?? false;
    // 예전 버전은 'transitionColor'(black/white)만 저장했다.
    final oldColor = _prefs?.getString('transitionColor');
    transitionStyle = TransitionStyle.values.firstWhere(
      (c) => c.name == _prefs?.getString('transitionStyle'),
      orElse: () => oldColor == 'white'
          ? TransitionStyle.dipWhite
          : TransitionStyle.dipBlack,
    );
    transitionLength = TransitionLength.values.firstWhere(
      (c) => c.name == _prefs?.getString('transitionLength'),
      orElse: () => TransitionLength.normal,
    );
    fadeEnds = _prefs?.getBool('fadeEnds') ?? false;
    polish = Polish(
      loudness: _prefs?.getBool('polishLoudness') ?? false,
      wind: _prefs?.getBool('polishWind') ?? false,
      stabilize: _prefs?.getBool('polishStabilize') ?? false,
    );
    polishOpen = _prefs?.getBool('polishOpen') ?? true;
    stillMinSec = _prefs?.getDouble('stillMinSec') ?? 30;
    autoNaming = _prefs?.getBool('autoNaming') ?? true;
    nameSuffix = _prefs?.getString('nameSuffix') ?? '';
    nameRules = NameRules.fromJsonString(_prefs?.getString('nameRules'));
    // 예전 'copied'(PC로 옮긴 날짜)는 '수정한 날짜'로 바꿨다.
    final nd = _prefs?.getString('autoNameDate');
    autoNameDate = nd == 'copied'
        ? NameDate.modified
        : NameDate.values.firstWhere(
            (v) => v.name == nd,
            orElse: () => NameDate.none,
          );

    JobLog.prune();
    Thumbnailer.prune();
    FrameGrabber.prune();
    StillFinder.prune();
    AudioPrep.prune();

    initialized = true;
    notifyListeners();

    // 하드웨어 인코더 감지는 시간이 조금 걸리므로 화면을 먼저 띄우고 뒤에서 돌린다.
    final detecting = () async {
      try {
        encoders = await EncoderSupport.detect(found);
      } on Object {
        // 확인하지 못하면 그래픽카드 없이 만든다.
      }
      if (!encoders.anyGpu) useGpu = false;
    }();
    _detecting = detecting;
    await detecting;
    _detecting = null;
    notifyListeners();
  }

  /// 시작할 때 바로가기를 점검한다.
  ///
  /// [init] 과 분리해 둔 이유: 이 작업은 사용자 시스템(시작 메뉴, 바탕화면)에
  /// 파일을 만든다. 상태 초기화에 그런 부작용이 섞여 있으면 테스트에서도
  /// 바로가기가 생겨 테스트끼리 간섭한다.
  /// 진짜 앱을 띄울 때만 부르도록 밖으로 뺀다.
  Future<void> checkShortcutsOnStartup() async {
    // 시작 메뉴에는 조용히 등록한다. 이미 있으면 아무 일도 하지 않는다.
    try {
      await Shortcuts.ensureStartMenu();
    } on Object {
      // 실패해도 프로그램 사용에는 지장이 없다.
    }
    if (_disposed) return;

    // 바탕화면은 사용자 화면을 건드리는 일이라 물어보고 만든다.
    // 물어보는 건 딱 한 번뿐 — 대답이 무엇이었든 다시 묻지 않는다.
    final asked = _prefs?.getBool('askedDesktopShortcut') ?? false;
    if (asked) return;

    final exists = await Shortcuts.desktopExists();
    if (_disposed) return;
    if (exists) {
      // 이미 있으면 물어볼 이유가 없다. 물어본 것으로 표시해 둔다.
      await _prefs?.setBool('askedDesktopShortcut', true);
      return;
    }

    needAskDesktopShortcut = true;
    notifyListeners();
  }

  /// 팝업에 답한 뒤 호출한다. [create] 가 true 면 바로가기를 만든다.
  Future<void> answerDesktopShortcut(bool create) async {
    needAskDesktopShortcut = false;
    await _prefs?.setBool('askedDesktopShortcut', true);
    notifyListeners();
    if (create) {
      try {
        await Shortcuts.createDesktop();
      } on Object {
        // 무시
      }
    }
  }

  Future<void> setStopOnMark(bool v) async {
    stopOnMark = v;
    await _prefs?.setBool('stopOnMark', v);
    notifyListeners();
  }

  Future<void> setEditorZoom(double v) async {
    editorZoom = v.clamp(0.5, 2.0);
    await _prefs?.setDouble('editorZoom', editorZoom);
    notifyListeners();
  }

  /// null 이면 자동 크기로 되돌린다.
  Future<void> setEditorPreviewH(double? v) async {
    editorPreviewH = v;
    if (v == null) {
      await _prefs?.remove('editorPreviewH');
    } else {
      await _prefs?.setDouble('editorPreviewH', v);
    }
  }

  /// 넘김 단위 세 개를 한꺼번에 바꾼다(0.1~3600초).
  Future<void> setSeekSteps(List<double> v) async {
    if (v.length != 3 || v.any((x) => x < 0.1 || x > 3600)) return;
    seekSteps = List.of(v);
    await _prefs?.setStringList(
      'seekSteps',
      v.map((x) => x.toString()).toList(),
    );
    notifyListeners();
  }

  Future<void> setUiScaleBoost(double v) async {
    uiScaleBoost = v.clamp(0.5, 2.0);
    await _prefs?.setDouble('uiScaleBoost', uiScaleBoost);
    notifyListeners();
  }

  // --- 완료 후 동작 ----------------------------------------------------------

  void openLogFolder() {
    try {
      Process.run('explorer', [JobLog.logDirectory().path], runInShell: false);
    } on Object {
      // 무시
    }
  }
}
