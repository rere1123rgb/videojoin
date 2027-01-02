import 'dart:ffi';
import 'dart:io';

/// [path] 가 있는 드라이브가 여러 곳을 번갈아 읽으면 느려지는가(하드디스크).
///
/// 하드디스크는 머리를 옮겨야 해서, 큰 영상 둘을 함께 읽으면 하나씩 읽을 때보다
/// 느리다. 윈도우가 알려 주지 않는 드라이브(일부 외장·네트워크)는 그럴 수 있는
/// 것으로 본다.
bool slowToSeek(String path) {
  if (!Platform.isWindows) return false;
  final m = RegExp(r'^([A-Za-z]):').firstMatch(path);
  if (m == null) return true; // \\서버\폴더
  final letter = m.group(1)!.toUpperCase();
  return _known[letter] ??= _seekPenalty(letter) ?? true;
}

final Map<String, bool> _known = {};

/// 윈도우에 물어본 값(StorageDeviceSeekPenaltyProperty). 모르면 null.
bool? _seekPenalty(String letter) {
  const queryProperty = 0x002D1400; // IOCTL_STORAGE_QUERY_PROPERTY
  const seekPenaltyProperty = 7;
  try {
    final k32 = DynamicLibrary.open('kernel32.dll');
    final alloc = k32
        .lookupFunction<
          IntPtr Function(Uint32, IntPtr),
          int Function(int, int)
        >('LocalAlloc');
    final free = k32
        .lookupFunction<IntPtr Function(IntPtr), int Function(int)>(
          'LocalFree',
        );
    final create = k32
        .lookupFunction<
          IntPtr Function(
            IntPtr,
            Uint32,
            Uint32,
            IntPtr,
            Uint32,
            Uint32,
            IntPtr,
          ),
          int Function(int, int, int, int, int, int, int)
        >('CreateFileW');
    final control = k32
        .lookupFunction<
          Int32 Function(
            IntPtr,
            Uint32,
            IntPtr,
            Uint32,
            IntPtr,
            Uint32,
            IntPtr,
            IntPtr,
          ),
          int Function(int, int, int, int, int, int, int, int)
        >('DeviceIoControl');
    final close = k32
        .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'CloseHandle',
        );

    // 0~: 이름(UTF-16), 32~: 질문 12바이트, 48~: 대답 12바이트, 64~: 받은 길이.
    final mem = alloc(0x40, 80);
    if (mem == 0) return null;
    try {
      final name = '\\\\.\\$letter:'.codeUnits;
      for (var i = 0; i < name.length; i++) {
        Pointer<Uint16>.fromAddress(mem + i * 2).value = name[i];
      }
      // 권한 0 으로 열면 관리자 권한 없이 물어볼 수 있다. 공유 읽기·쓰기, 있는 것 열기.
      final h = create(mem, 0, 3, 0, 3, 0, 0);
      if (h == -1 || h == 0) return null;
      try {
        Pointer<Uint32>.fromAddress(mem + 32).value = seekPenaltyProperty;
        if (control(h, queryProperty, mem + 32, 12, mem + 48, 12, mem + 64, 0) ==
            0) {
          return null;
        }
        return Pointer<Uint8>.fromAddress(mem + 48 + 8).value != 0;
      } finally {
        close(h);
      }
    } finally {
      free(mem);
    }
  } on Object {
    return null;
  }
}
