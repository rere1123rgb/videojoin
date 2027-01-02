part of 'app_state.dart';

// 확장 메서드 안에서 notifyListeners 를 부르는 건 의도된 것이다. 이 파일들은
// AppState 의 한 부분일 뿐이라 알림 시점과 순서가 원래와 같다.
// ignore_for_file: invalid_use_of_protected_member

/// 현재 목록(대기열에 올리기 전)을 바뀔 때마다 남기고, 다시 켰을 때 불러온다.
extension AppStateListStore on AppState {
  /// 실제 앱을 띄울 때만 부른다(테스트가 사용자의 파일을 건드리지 않게).
  /// [init] 보다 먼저 불러야 업데이트 뒤 첫 화면에서 바로 불러올 수 있다.
  void enableListStore([String? path]) {
    final at = path ?? ListStore.defaultPath();
    if (at == null) return;
    final store = ListStore(at);
    _listStore = store;
    _pendingList = store.load();
  }

  /// 바뀐 것이 있으면 잠시 뒤 적는다. 만드는 중에는 알림이 쉬지 않고 오므로
  /// 타이머를 미루지 않고, 이미 걸려 있으면 그대로 둔다.
  void _scheduleListSave() {
    if (_listStore == null || _pendingList != null) return;
    _listSaveTimer ??= Timer(const Duration(milliseconds: 500), flushList);
  }

  /// 지금 바로 적는다. 창을 닫거나 대기열과 주고받을 때 부른다.
  void flushList() {
    _listSaveTimer?.cancel();
    _listSaveTimer = null;
    // 아직 불러올지 대답을 듣지 못했거나 불러오는 중이면 덮어쓰지 않는다.
    if (_pendingList != null) return;
    if (loading) {
      // 읽는 동안 생긴 변화는 다 읽은 뒤의 알림이 적는다.
      return;
    }
    _listStore?.save(clips, _listChoices());
  }

  /// 지난번 목록을 불러올지에 대한 대답. 불러온 영상 수와 찾지 못한 수를 돌려준다.
  ///
  /// 찾지 못한 영상도 편집과 함께 목록에 남긴다. 외장하드를 잠깐 안 꽂은 것이면
  /// 꽂고 다시 켰을 때 그대로 살아난다.
  Future<({int restored, int missing})> answerList(bool resume) async {
    final stored = _pendingList;
    if (stored == null || _listRestoring) return (restored: 0, missing: 0);
    if (resume && tools == null) return (restored: 0, missing: 0);
    if (!resume) {
      _pendingList = null;
      flushList();
      notifyListeners();
      return (restored: 0, missing: 0);
    }

    _listRestoring = true;
    try {
      // 아이콘에 끌어다 놓은 영상을 읽는 중이면 끝난 뒤에 앞에 붙인다.
      while (loading && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      loading = true;
      loadDone = 0;
      loadTotal = stored.clips.length;
      notifyListeners();

      final specs = await Prober(tools!).probeAll(
        [for (final c in stored.clips) c.path],
        onProgress: (done, total) {
          loadDone = done;
          notifyListeners();
        },
      );
      if (_disposed) return (restored: 0, missing: 0);

      String key(String s) => p.normalize(s).toLowerCase();
      final old = {for (final c in stored.clips) key(c.path)};
      clips.removeWhere((c) => old.contains(key(c.spec.path)));
      clips.insertAll(0, [
        for (var i = 0; i < specs.length; i++)
          ClipItem(
            id: '${_idSeq++}',
            spec: specs[i],
            userRotation: stored.clips[i].rotation,
            edit: AppState._restoredEdit(stored.clips[i].edit, specs[i]),
          ),
      ]);
      _applyListChoices(stored.choices);
      _pendingList = null;
      unawaited(_fillThumbnails());
      return (
        restored: specs.length,
        missing: specs.where((s) => !s.ok).length,
      );
    } finally {
      loading = false;
      _listRestoring = false;
      flushList();
      notifyListeners();
    }
  }

  /// 불러왔지만 원본을 찾지 못한 영상 수.
  int get missingClipCount => clips.where((c) => c.spec.missing).length;

  /// 찾지 못한 영상을 다시 찾는다. 찾은 것은 편집까지 그 자리에서 살아난다.
  /// 아직 못 찾은 수를 돌려준다.
  Future<int> findClipsAgain() async {
    final lost = clips.where((c) => c.spec.missing).toList();
    if (tools == null || loading || lost.isEmpty) return lost.length;
    final specs = await Prober(
      tools!,
    ).probeAll([for (final c in lost) c.spec.path]);
    if (_disposed) return lost.length;
    var found = 0;
    for (var k = 0; k < lost.length; k++) {
      if (!specs[k].ok) continue;
      // 그 사이 목록에서 뺐을 수 있다.
      final i = clips.indexOf(lost[k]);
      if (i < 0) continue;
      found++;
      clips[i] = ClipItem(
        id: lost[k].id,
        spec: specs[k],
        userRotation: lost[k].userRotation,
        edit: AppState._restoredEdit(lost[k].edit, specs[k]),
      );
    }
    if (found > 0) {
      final held = _heldChoices;
      if (held != null) {
        _applyListChoices(held);
      } else {
        // 지금 고른 그대로 다시 맞춘다. 그 크기가 다시 생겼으면 직접 입력을 끈다.
        final now = _listChoices();
        if (_customForMissing) {
          now
            ..['width'] = customWidth
            ..['height'] = customHeight
            ..['fpsNum'] = effectiveFps.num
            ..['fpsDen'] = effectiveFps.den
            ..remove('customWidth')
            ..remove('customHeight')
            ..remove('customFps');
          _dropCustomForMissing();
        }
        _applyListChoices(now);
      }
      unawaited(_fillThumbnails());
    }
    notifyListeners();
    return missingClipCount;
  }

  void _dropCustomForMissing() {
    if (!_customForMissing) return;
    _customForMissing = false;
    useCustomResolution = false;
    useCustomFps = false;
  }

  /// 저장 설정에서 고른 것들. 설정 파일에 늘 남는 것(접미사·이름 규칙 등)은 뺀다.
  Map<String, dynamic> _listChoices() {
    // 영상을 하나도 찾지 못하면 고를 수 있는 것이 없어 값이 빈다. 그때는 불러온
    // 그대로 둬야 다음에 영상을 찾았을 때 살아난다.
    final held = _heldChoices;
    if (clips.any((c) => c.spec.ok)) {
      _heldChoices = null;
    } else if (held != null) {
      return held;
    }
    return {
      'lossless': useLossless,
      if (resolution != null) ...{
        'width': resolution!.width,
        'height': resolution!.height,
      },
      // 29.97 은 30000/1001 이다. 소수로 적으면 되읽을 때 값이 달라진다.
      if (fps != null) ...{'fpsNum': fps!.fps.num, 'fpsDen': fps!.fps.den},
      'bitrate': bitrateKind.name,
      'codec': codec.name,
      'fitMode': fitMode.name,
      if (useCustomResolution) ...{
        'customWidth': customWidth,
        'customHeight': customHeight,
      },
      if (useCustomFps) 'customFps': customFpsValue,
      if (useCustomBitrate) 'customBitrate': customBitrateMbps,
      'smooth': smoothTransitions,
      'transStyle': transitionStyle.name,
      'transLen': transitionLength.name,
      'fadeEnds': fadeEnds,
      'polish': polish.toJson(),
      'autoNaming': autoNaming,
      'outputName': outputName,
      if (outputDirManual) 'outputDir': outputDir,
    };
  }

  void _applyListChoices(Map<String, dynamic> m) {
    T pick<T extends Enum>(List<T> values, Object? name, T now) =>
        values.where((v) => v.name == name).firstOrNull ?? now;
    num? n(String k) => m[k] is num ? m[k] as num : null;

    // 전환·보정은 무손실 가능 여부를 바꾸므로 계획보다 먼저 되살린다.
    if (m['smooth'] is bool) smoothTransitions = m['smooth'] as bool;
    transitionStyle = pick(
      TransitionStyle.values,
      m['transStyle'],
      transitionStyle,
    );
    transitionLength = pick(
      TransitionLength.values,
      m['transLen'],
      transitionLength,
    );
    if (m['fadeEnds'] is bool) fadeEnds = m['fadeEnds'] as bool;
    if (m['polish'] is Map) polish = Polish.fromJson(m['polish']);
    codec = pick(CodecChoice.values, m['codec'], codec);
    fitMode = pick(FitMode.values, m['fitMode'], fitMode);

    _recomputePlan(resetChoices: true);
    // 읽을 수 있는 영상이 하나도 없으면 고를 크기·프레임이 없다.
    final pl = clips.any((c) => c.spec.ok) ? plan : null;
    _heldChoices = pl == null ? m : null;

    if (pl != null) {
      if (m['lossless'] is bool) {
        useLossless = m['lossless'] as bool && pl.losslessPossible;
      }
      final w = n('width')?.toInt(), h = n('height')?.toInt();
      if (w != null && h != null) {
        final r = pl.resolutions
            .where((o) => o.width == w && o.height == h)
            .firstOrNull;
        if (r != null) {
          resolution = r;
        } else {
          // 일부 영상을 찾지 못해 그 크기가 목록에 없을 때. 수치는 지킨다.
          useCustomResolution = true;
          customWidth = w;
          customHeight = h;
          _customForMissing = true;
        }
      }
      final fn = n('fpsNum')?.toInt(), fd = n('fpsDen')?.toInt();
      if (fn != null && fd != null && fd > 0) {
        final want = Rational(fn, fd);
        final f = pl.frameRates.where((o) => o.fps == want).firstOrNull;
        if (f != null) {
          fps = f;
        } else {
          useCustomFps = true;
          customFpsValue = (want.toDouble() * 100).round() / 100;
          _customForMissing = true;
        }
      }
    }
    bitrateKind = pick(BitrateKind.values, m['bitrate'], bitrateKind);

    final cw = n('customWidth')?.toInt(), ch = n('customHeight')?.toInt();
    if (cw != null && ch != null) {
      useCustomResolution = true;
      customWidth = cw;
      customHeight = ch;
    }
    final cf = n('customFps')?.toDouble();
    if (cf != null) {
      useCustomFps = true;
      customFpsValue = cf;
    }
    final cb = n('customBitrate')?.toDouble();
    if (cb != null) {
      useCustomBitrate = true;
      customBitrateMbps = cb;
    }
    // 접힌 칸에 든 값이 결과를 좌우하면 안 되므로 펴 준다.
    if (useCustomResolution || useCustomFps || useCustomBitrate) {
      advancedOpen = true;
    }

    if (m['autoNaming'] is bool) autoNaming = m['autoNaming'] as bool;
    final name = m['outputName'];
    if (name is String) outputName = name;
    final dir = m['outputDir'];
    if (dir is String && dir.isNotEmpty) {
      outputDir = dir;
      outputDirManual = true;
    }
  }
}
