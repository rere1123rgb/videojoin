import 'dart:ffi';
import 'dart:io';

/// 돌고 있는 프로세스를 얼렸다 녹인다. "일시정지" 에 쓴다.
///
/// ffmpeg 을 죽였다 다시 켜면 만들던 조각을 처음부터 다시 해야 하므로 얼려 둔다.
/// ntdll 의 `NtSuspendProcess` / `NtResumeProcess` (비공개 API, 작업 관리자의
/// "일시 중단" 과 같다)를 쓰며, 실패하면 그냥 안 멈출 뿐 인코딩엔 영향이 없다.
class ProcessFreezer {
  static const int _processSuspendResume = 0x0800;

  static bool _looked = false;
  static int Function(int, int, int)? _openProcess;
  static int Function(int)? _closeHandle;
  static int Function(int)? _suspend;
  static int Function(int)? _resume;

  static void _lookup() {
    if (_looked) return;
    _looked = true;
    if (!Platform.isWindows) return;
    try {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final nt = DynamicLibrary.open('ntdll.dll');
      _openProcess = k32
          .lookupFunction<
            IntPtr Function(Uint32, Int32, Uint32),
            int Function(int, int, int)
          >('OpenProcess');
      _closeHandle = k32
          .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'CloseHandle',
          );
      _suspend = nt.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'NtSuspendProcess',
      );
      _resume = nt.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'NtResumeProcess',
      );
    } on Object {
      _openProcess = null;
    }
  }

  static bool _act(int pid, {required bool freeze}) {
    _lookup();
    final open = _openProcess;
    final close = _closeHandle;
    final fn = freeze ? _suspend : _resume;
    if (open == null || close == null || fn == null || pid <= 0) return false;

    final handle = open(_processSuspendResume, 0, pid);
    if (handle == 0) return false;
    try {
      // NTSTATUS 는 0(STATUS_SUCCESS)일 때만 성공이다.
      return fn(handle) == 0;
    } on Object {
      return false;
    } finally {
      close(handle);
    }
  }

  static bool freeze(int pid) => _act(pid, freeze: true);

  static bool thaw(int pid) => _act(pid, freeze: false);
}

/// 이 프로그램이 죽으면 띄워 둔 ffmpeg 도 함께 죽게 묶어 둔다.
///
/// 비정상 종료 시에는 정리 코드가 불리지 않아 ffmpeg 이 고아로 남을 수 있다
/// (얼어 있었다면 파일을 붙잡은 채). Job Object 에 `KILL_ON_JOB_CLOSE` 를 걸어
/// 두면 이 프로세스가 어떻게 끝나든 윈도우가 대신 정리한다.
class ProcessGuard {
  static const int _jobObjectExtendedLimitInformation = 9;
  static const int _killOnJobClose = 0x2000;
  static const int _processSetQuota = 0x0100;
  static const int _processTerminate = 0x0001;

  /// JOBOBJECT_EXTENDED_LIMIT_INFORMATION 의 크기(64비트)와 그 안의 LimitFlags 위치.
  static const int _infoSize = 144;

  static const int _limitFlagsOffset = 16;

  static bool _tried = false;
  static int _job = 0;
  static int Function(int, int, int)? _openProcess;
  static int Function(int)? _closeHandle;
  static int Function(int, int)? _assign;

  static void _init() {
    if (_tried) return;
    _tried = true;
    if (!Platform.isWindows) return;
    try {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final createJob = k32
          .lookupFunction<
            IntPtr Function(IntPtr, IntPtr),
            int Function(int, int)
          >('CreateJobObjectW');
      final setInfo = k32
          .lookupFunction<
            Int32 Function(IntPtr, Int32, IntPtr, Uint32),
            int Function(int, int, int, int)
          >('SetInformationJobObject');
      final localAlloc = k32
          .lookupFunction<
            IntPtr Function(Uint32, IntPtr),
            int Function(int, int)
          >('LocalAlloc');
      final localFree = k32
          .lookupFunction<IntPtr Function(IntPtr), int Function(int)>(
            'LocalFree',
          );
      _openProcess = k32
          .lookupFunction<
            IntPtr Function(Uint32, Int32, Uint32),
            int Function(int, int, int)
          >('OpenProcess');
      _closeHandle = k32
          .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'CloseHandle',
          );
      _assign = k32
          .lookupFunction<
            Int32 Function(IntPtr, IntPtr),
            int Function(int, int)
          >('AssignProcessToJobObject');

      final job = createJob(0, 0);
      if (job == 0) return;

      // LPTR(0x40) 은 0 으로 채운 메모리를 준다.
      final mem = localAlloc(0x40, _infoSize);
      if (mem == 0) return;
      try {
        Pointer<Uint32>.fromAddress(mem + _limitFlagsOffset).value =
            _killOnJobClose;
        if (setInfo(job, _jobObjectExtendedLimitInformation, mem, _infoSize) ==
            0) {
          return;
        }
      } finally {
        localFree(mem);
      }
      // 핸들은 일부러 닫지 않는다. 프로세스 종료 시 닫히는 것이 목적이다.
      _job = job;
    } on Object {
      _job = 0;
    }
  }

  /// [pid] 를 이 프로그램의 수명에 묶는다. 실패해도 조용히 넘어간다.
  static bool attach(int pid) {
    _init();
    final open = _openProcess;
    final close = _closeHandle;
    final assign = _assign;
    if (_job == 0 || open == null || close == null || assign == null) {
      return false;
    }
    final h = open(_processSetQuota | _processTerminate, 0, pid);
    if (h == 0) return false;
    try {
      return assign(_job, h) != 0;
    } on Object {
      return false;
    } finally {
      close(h);
    }
  }
}

/// 영상을 만드는 ffmpeg 의 우선순위.
///
/// 편집 창을 열어 두거나 멈춘 장면을 찾는 동안만 낮춘다([whileBusy]). 같은
/// 우선순위면 CPU 가 약한 PC 에서 미리보기가 밀린다. 늘 낮추면 코어가 두 종류인
/// CPU 에서 윈도우가 느린 코어로만 돌릴 수 있어, 평소에는 건드리지 않는다.
class EncodePriority {
  static const int _idle = 0x0040;
  static const int _belowNormal = 0x4000;

  /// PROCESS_SET_INFORMATION | PROCESS_QUERY_LIMITED_INFORMATION
  static const int _access = 0x0200 | 0x1000;

  static final Set<int> _pids = {};

  /// 낮춘 것들의 원래 값.
  static final Map<int, int> _original = {};
  static int _busy = 0;

  /// 지금 낮춰 둔 상태인가.
  static bool get lowered => _busy > 0;

  /// 만드는 ffmpeg 을 띄울 때마다 알린다. 끝나면 [remove].
  static void add(int pid) {
    _pids.add(pid);
    if (_busy > 0) _lower(pid);
  }

  static void remove(int pid) {
    _pids.remove(pid);
    _original.remove(pid);
  }

  /// [body] 가 끝날 때까지 만드는 쪽이 CPU 를 양보한다.
  static Future<T> whileBusy<T>(Future<T> Function() body) async {
    if (_busy++ == 0) _pids.forEach(_lower);
    try {
      return await body();
    } finally {
      if (--_busy == 0) {
        _original
          ..forEach((pid, v) => _withProcess(pid, (_, set, h) => set(h, v)))
          ..clear();
      }
    }
  }

  static void _lower(int pid) => _withProcess(pid, (get, set, h) {
    final now = get(h);
    // 사용자가 이미 더 낮춰 둔 것을 올리지 않는다.
    if (now == 0 || now == _idle || now == _belowNormal) return 0;
    if (set(h, _belowNormal) != 0) _original[pid] = now;
    return now;
  });

  /// 지금 우선순위(윈도우의 priority class). 모르면 0.
  static int classOf(int pid) => _withProcess(pid, (get, _, h) => get(h));

  static int _withProcess(
    int pid,
    int Function(int Function(int) get, int Function(int, int) set, int handle)
    act,
  ) {
    if (!Platform.isWindows || pid <= 0) return 0;
    try {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final open = k32
          .lookupFunction<
            IntPtr Function(Uint32, Int32, Uint32),
            int Function(int, int, int)
          >('OpenProcess');
      final close = k32
          .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'CloseHandle',
          );
      final get = k32
          .lookupFunction<Uint32 Function(IntPtr), int Function(int)>(
            'GetPriorityClass',
          );
      final set = k32
          .lookupFunction<
            Int32 Function(IntPtr, Uint32),
            int Function(int, int)
          >('SetPriorityClass');
      final h = open(_access, 0, pid);
      if (h == 0) return 0;
      try {
        return act(get, set, h);
      } finally {
        close(h);
      }
    } on Object {
      return 0;
    }
  }
}

/// 지금 쓸 수 있는 메모리(바이트). 알 수 없으면 null.
int? availableMemory() {
  if (!Platform.isWindows) return null;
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
    final status = k32
        .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'GlobalMemoryStatusEx',
        );
    // MEMORYSTATUSEX 는 64바이트. 첫 칸에 크기를 적어 넘기고 16번째 자리에서
    // 남은 실제 메모리를 읽는다.
    final mem = alloc(0x40, 64);
    if (mem == 0) return null;
    try {
      Pointer<Uint32>.fromAddress(mem).value = 64;
      if (status(mem) == 0) return null;
      return Pointer<Uint64>.fromAddress(mem + 16).value;
    } finally {
      free(mem);
    }
  } on Object {
    return null;
  }
}
