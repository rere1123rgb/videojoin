import 'dart:convert';
import 'dart:io';

import 'models.dart';

/// 파일에 적어 둔 현재 목록(아직 대기열에 올리지 않은 영상들)과 저장 설정.
class StoredList {
  final List<({String path, int rotation, ClipEdit edit})> clips;

  /// 저장 설정에서 고른 것들. 뜻은 app_state_list_store.dart 가 안다.
  final Map<String, dynamic> choices;

  const StoredList(this.clips, this.choices);
}

/// 현재 목록을 바뀔 때마다 남겨 두는 파일.
///
/// 창을 닫거나 정전이 나도 올리기 전 목록과 편집을 잃지 않게 한다. 다시 켰을 때
/// 불러올지 묻는다. 대기열은 [QueueStore] 가 따로 남긴다.
///
/// **BOM 없는 UTF-8 바이트로 직접 읽고 쓴다.** 한글 경로가 그대로 들어간다.
class ListStore {
  static const int _version = 1;

  final String path;
  String? _last;

  /// 파일은 있는데 읽지 못했다. 덮어쓰거나 지우기 전에 [setAside] 로 옮긴다.
  bool _unread = false;

  ListStore(this.path);

  /// 대기열 파일과 같은 폴더.
  static String? defaultPath() {
    final appData = Platform.environment['APPDATA'];
    if (appData == null || appData.isEmpty) return null;
    return '$appData\\com.example\\videojoin\\current_list.json';
  }

  /// 지난번에 적은 것과 같으면 쓰지 않는다. 목록이 비면 파일을 지운다.
  void save(List<ClipItem> clips, Map<String, dynamic> choices) {
    final text = clips.isEmpty
        ? ''
        : jsonEncode({
            'version': _version,
            'clips': [
              for (final c in clips)
                {
                  'path': c.spec.path,
                  'rotation': c.userRotation,
                  if (!c.edit.isDefault) 'edit': c.edit.toJson(),
                },
            ],
            'choices': choices,
          });
    if (text == _last) return;
    try {
      final file = File(path);
      if (_unread) {
        setAside(file);
        _unread = false;
      }
      if (text.isEmpty) {
        if (file.existsSync()) file.deleteSync();
      } else {
        file.parent.createSync(recursive: true);
        // 임시 파일에 다 쓴 뒤 바꿔치기한다. 쓰는 도중 전원이 나가도
        // 반쯤 쓰인 파일이 남지 않는다.
        final tmp = File('$path.tmp');
        tmp.writeAsBytesSync(utf8.encode(text), flush: true);
        tmp.renameSync(path);
      }
      _last = text;
    } on Object {
      // 저장에 실패해도 하던 일은 계속돼야 한다. 다음에 바뀔 때 다시 쓴다.
    }
  }

  /// 없거나 깨졌거나 빈 목록이면 null.
  StoredList? load() {
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      final json =
          jsonDecode(utf8.decode(file.readAsBytesSync(), allowMalformed: true))
              as Map<String, dynamic>;
      final clips = <({String path, int rotation, ClipEdit edit})>[];
      for (final e in (json['clips'] as List?) ?? const []) {
        final m = (e as Map).cast<String, dynamic>();
        final p = m['path'] as String?;
        if (p == null || p.isEmpty) continue;
        clips.add((
          path: p,
          rotation: (m['rotation'] as num?)?.toInt() ?? 0,
          edit: ClipEdit.fromJson(m['edit']),
        ));
      }
      if (clips.isEmpty) return null;
      final ch = json['choices'];
      return StoredList(
        clips,
        ch is Map ? ch.cast<String, dynamic>() : const {},
      );
    } on Object {
      _unread = true;
      return null;
    }
  }

  /// 읽지 못한 저장 파일을 지우지 않고 옆에(`.bak`) 남긴다. 잠깐 잠겨 있었거나
  /// 깨진 것일 수 있다.
  static void setAside(File file) {
    try {
      if (file.existsSync()) file.renameSync('${file.path}.bak');
    } on Object {
      // 못 옮기면 그대로 둔다.
    }
  }
}
