part of 'app_state.dart';

// ignore_for_file: invalid_use_of_protected_member

/// 업데이트 확인·받기·설치 시작. 서버 쪽 약속(버전 파일 형식)을 따른다.
extension AppStateUpdate on AppState {
  Updater get _upd => updater ??= Updater.forThisApp();

  bool get updateEnabled => _upd.enabled;
  bool get updateAvailable => updateCheck == UpdateCheck.available;

  /// 판 정보를 받아 새 판이 있는지 본다. 실패해도 조용히 넘어간다.
  /// [limit] 를 주면 그 시간 안에 끝나지 않을 때 실패로 보고 끊는다(켤 때 화면을
  /// 막고 확인하므로 오래 잡아 두지 않는다).
  Future<UpdateCheck> checkForUpdate({Duration? limit}) async {
    if (!_upd.enabled) {
      updateCheck = UpdateCheck.disabled;
      notifyListeners();
      return updateCheck;
    }
    if (updateChecking) return updateCheck;
    updateChecking = true;
    notifyListeners();
    final r = limit == null
        ? await _upd.check()
        : await _upd.check().timeout(
            limit,
            onTimeout: () => const UpdateCheckResult(UpdateCheck.failed),
          );
    updateChecking = false;
    // 다시 확인하다 인터넷이 끊겼다고 이미 찾은 새 판을 잊지 않는다.
    if (!(r.kind == UpdateCheck.failed && updateAvailable)) {
      updateCheck = r.kind;
    }
    if (r.manifest != null) updateManifest = r.manifest;
    updateFailReason = r.kind == UpdateCheck.failed ? r.reason : null;
    if (r.kind == UpdateCheck.available) {
      _upd.note('새 버전 있음: ${r.manifest!.version} (지금 $kBuildStamp)');
    }
    notifyListeners();
    return updateCheck;
  }

  void setStartupChecking(bool v) {
    updateStartupChecking = v;
    notifyListeners();
  }

  Future<void> markUpdateIntroShown() async {
    updateIntroShown = true;
    await _prefs?.setBool('updateIntroShown', true);
  }

  /// 이 판은 켤 때 묻지 않는다.
  Future<void> skipUpdateVersion(int version) async {
    updateSkipVersion = version;
    await _prefs?.setInt('updateSkipVersion', version);
    notifyListeners();
  }

  /// 켤 때 물어볼 새 판인가(건너뛴 판이면 아니다).
  bool get updateWorthAsking =>
      updateAvailable &&
      updateManifest != null &&
      updateManifest!.version != updateSkipVersion;

  /// 업데이트하는 동안 목록을 맡겨 두는 곳. 업데이트 폴더(덮어쓰기·되돌리기에
  /// 쓰는 곳)와 따로 둔다.
  static String get resumeListPath {
    final local =
        Platform.environment['LOCALAPPDATA'] ??
        p.join(Platform.environment['USERPROFILE'] ?? '.', 'AppData', 'Local');
    return p.join(local, 'videojoin', 'resume.vjlist');
  }

  /// 업데이트로 닫히기 전에 지금 목록(순서·회전·편집)을 저장한다. 비었으면 지운다.
  Future<void> saveResumeList({String? path}) async {
    final f = File(path ?? resumeListPath);
    try {
      if (clips.isEmpty) {
        if (f.existsSync()) f.deleteSync();
        return;
      }
      f.parent.createSync(recursive: true);
      await JobListFile.save(f.path, clips);
    } on Object catch (e) {
      _upd.note('목록 맡기기 실패: $e');
    }
  }

  /// 업데이트 뒤 다시 켜지면 맡겨 둔 목록을 되살린다(한 번만, 하루 넘은 것은 버림).
  /// 되살린 영상 수를 돌려준다.
  Future<int> restoreResumeList({String? path}) async {
    final f = File(path ?? resumeListPath);
    if (!f.existsSync()) return 0;
    try {
      final old =
          DateTime.now().difference(f.lastModifiedSync()) >
          const Duration(days: 1);
      if (old || clips.isNotEmpty) return 0;
      final err = await loadJobList(f.path);
      if (err != null) _upd.note('목록 되살리기: $err');
      return clips.length;
    } on Object catch (e) {
      _upd.note('목록 되살리기 실패: $e');
      return 0;
    } finally {
      try {
        f.deleteSync();
      } on Object {
        // 다음에 지운다.
      }
    }
  }

  /// 맡겨 둔 목록을 쓰지 않고 지운다([answerList] 로 이미 불러왔을 때).
  Future<void> dropResumeList({String? path}) async {
    try {
      final f = File(path ?? resumeListPath);
      if (f.existsSync()) f.deleteSync();
    } on Object {
      // 다음에 지운다.
    }
  }

  Future<void> setUpdateShowNotes(bool v) async {
    updateShowNotes = v;
    await _prefs?.setBool('updateShowNotes', v);
    notifyListeners();
  }

  /// 업데이트한 뒤 보여 줄 바뀐 내용을 적어 두는 곳(새 판이 켜지면 읽고 지운다).
  static String get whatsNewPath =>
      p.join(p.dirname(resumeListPath), 'whatsnew.json');

  /// 새 판으로 바꾸기 직전에 그 판의 바뀐 내용을 적어 둔다.
  void saveWhatsNew(UpdateManifest m, {String? path}) {
    try {
      final f = File(path ?? whatsNewPath);
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(
        jsonEncode({'version': m.version, 'note': m.note, 'items': m.items}),
        encoding: utf8,
        flush: true,
      );
    } on Object catch (e) {
      _upd.note('바뀐 내용 적기 실패: $e');
    }
  }

  /// 적어 둔 바뀐 내용을 읽고 지운다. 지금 판([build])의 것이 아니면(되돌린 경우 등) null.
  WhatsNew? takeWhatsNew({String? path, int build = kBuildStamp}) {
    final f = File(path ?? whatsNewPath);
    if (!f.existsSync()) return null;
    try {
      final j = jsonDecode(f.readAsStringSync(encoding: utf8));
      if (j is! Map || j['version'] != build) return null;
      final note = j['note'];
      final items = j['items'];
      return WhatsNew(
        note: note is String ? note : '',
        items: [
          if (items is List)
            for (final i in items)
              if (i is String) i,
        ],
      );
    } on Object {
      return null;
    } finally {
      try {
        f.deleteSync();
      } on Object {
        // 다음에 지운다.
      }
    }
  }

  Future<void> setUpdateAuto(bool v) async {
    updateAuto = v;
    await _prefs?.setBool('updateAuto', v);
    notifyListeners();
  }

  Future<void> setUpdateNoCheck(bool v) async {
    updateNoCheck = v;
    await _prefs?.setBool('updateNoCheck', v);
    notifyListeners();
  }

  void cancelUpdateDownload() => _updateCancel = true;

  /// 새 판을 받아 확인한 뒤 설치 도우미를 띄운다. 성공하면 true — 부른 쪽은
  /// 곧바로 프로그램을 닫아야 한다. 만드는 중이면 하지 않는다.
  /// 실패하면 이유 글을 돌려준다(취소면 빈 글).
  Future<String?> downloadAndLaunchUpdate() async {
    final m = updateManifest;
    if (m == null || !updateAvailable) return '새 버전 정보가 없습니다.';
    if (queueActive) return '다 만든 뒤에 업데이트할 수 있습니다.';
    _updateCancel = false;
    updateProgress = 0;
    notifyListeners();
    try {
      final needFf = await _upd.needsFfmpeg(m);
      final total = m.app.size + (needFf ? m.ffmpeg.size : 0);
      var base = 0;
      void progress(int got) {
        updateProgress = total == 0 ? 1 : (base + got) / total;
        notifyListeners();
      }

      final app = await _upd.download(
        m.app,
        'videojoin-app-${m.version}.zip',
        onProgress: progress,
        cancelled: () => _updateCancel,
      );
      base += m.app.size;
      File? ff;
      if (needFf) {
        ff = await _upd.download(
          m.ffmpeg,
          'videojoin-ffmpeg-${m.version}.zip',
          onProgress: progress,
          cancelled: () => _updateCancel,
        );
      }
      _upd.note('업데이트 받음: ${m.version} (ffmpeg ${needFf ? "포함" : "같아서 뺌"})');
      // 닫히기 전에 지금 목록을 맡겨 둔다. 새 판(또는 되돌린 옛 판)이 켜지면 되살린다.
      // 영상을 아직 읽는 중이면(목록에 다 들어오기 전) 끝날 때까지 기다린다.
      // 안 그러면 빈 목록을 맡겨 둬서 하던 목록을 잃는다.
      final waitUntil = DateTime.now().add(const Duration(minutes: 5));
      while (loading && DateTime.now().isBefore(waitUntil)) {
        if (_updateCancel) return '';
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await saveResumeList();
      flushList();
      saveWhatsNew(m);
      await _upd.launchInstaller(appZip: app, ffmpegZip: ff);
      return null;
    } on UpdateCancelled {
      return '';
    } on Object catch (e) {
      _upd.note('업데이트 실패: $e');
      return '업데이트하지 못했습니다. ($e)';
    } finally {
      updateProgress = null;
      notifyListeners();
    }
  }
}
