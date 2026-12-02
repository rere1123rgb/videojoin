part of 'app_state.dart';

// ignore_for_file: invalid_use_of_protected_member

/// 업데이트 확인·받기·설치 시작. 서버 쪽 약속(버전 파일 형식)을 따른다.
extension AppStateUpdate on AppState {
  Updater get _upd => updater ??= Updater.forThisApp();

  bool get updateEnabled => _upd.enabled;
  bool get updateAvailable => updateCheck == UpdateCheck.available;

  /// 판 정보를 받아 새 판이 있는지 본다. 실패해도 조용히 넘어간다.
  Future<UpdateCheck> checkForUpdate() async {
    if (!_upd.enabled) {
      updateCheck = UpdateCheck.disabled;
      notifyListeners();
      return updateCheck;
    }
    if (updateChecking) return updateCheck;
    updateChecking = true;
    notifyListeners();
    final r = await _upd.check();
    updateChecking = false;
    // 다시 확인하다 인터넷이 끊겼다고 이미 찾은 새 판을 잊지 않는다.
    if (!(r.kind == UpdateCheck.failed && updateAvailable)) {
      updateCheck = r.kind;
    }
    if (r.manifest != null) updateManifest = r.manifest;
    if (r.kind == UpdateCheck.available) {
      _upd.note('새 판 있음: ${r.manifest!.version} (지금 $kBuildStamp)');
    }
    notifyListeners();
    return updateCheck;
  }

  Future<void> setUpdateNoPopup(bool v) async {
    updateNoPopup = v;
    await _prefs?.setBool('updateNoPopup', v);
    notifyListeners();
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
    if (m == null || !updateAvailable) return '새 판 정보가 없습니다.';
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
