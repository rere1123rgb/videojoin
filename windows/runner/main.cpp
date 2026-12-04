#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

// 이미 켜져 있는 이 프로그램의 창(없으면 nullptr).
HWND FindRunningWindow() {
  HWND found = nullptr;
  ::EnumWindows(
      [](HWND hwnd, LPARAM lp) -> BOOL {
        if (::GetPropW(hwnd, kMainWindowProp)) {
          *reinterpret_cast<HWND*>(lp) = hwnd;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&found));
  return found;
}

// 이미 켜져 있으면 그 창에 파일을 넘기고 앞으로 가져온 뒤 true(이 프로그램은 끝낸다).
// 창이 아직 뜨는 중이면 잠깐 기다린다.
bool HandOffToRunningInstance() {
  HWND target = nullptr;
  for (int i = 0; i < 50 && !target; i++) {  // 최대 5초
    target = FindRunningWindow();
    if (!target) ::Sleep(100);
  }
  if (!target) return false;

  // 파일 목록(옵션 '--' 로 시작하는 것은 뺀다).
  std::wstring payload;
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv) {
    for (int i = 1; i < argc; i++) {
      std::wstring a = argv[i];
      if (a.rfind(L"--", 0) == 0) continue;
      if (!payload.empty()) payload += L'\n';
      payload += a;
    }
    ::LocalFree(argv);
  }

  DWORD pid = 0;
  ::GetWindowThreadProcessId(target, &pid);
  ::AllowSetForegroundWindow(pid);

  COPYDATASTRUCT cds;
  cds.dwData = kOpenFilesCopyData;
  cds.cbData = static_cast<DWORD>(payload.size() * sizeof(wchar_t));
  cds.lpData = payload.empty() ? nullptr : const_cast<wchar_t*>(payload.data());
  DWORD_PTR result = 0;
  ::SendMessageTimeoutW(target, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&cds),
                        SMTO_ABORTIFHUNG, 5000, &result);
  ::SetForegroundWindow(target);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // 중복 실행 막기: 이미 켜져 있으면 그 창을 앞으로 가져오고(넘긴 파일은 그 창의
  // 목록에 넣고) 이 프로그램은 바로 끝낸다. 대기열·설정 파일을 두 창이 같이 쓰거나
  // 업데이트 중 파일이 잠기는 일을 막는다.
  HANDLE single = ::CreateMutexW(nullptr, TRUE, L"Local\\videojoin-single-instance");
  if (single && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    if (HandOffToRunningInstance()) {
      ::CloseHandle(single);
      return EXIT_SUCCESS;
    }
    // 기존 것이 끝나는 중이라 창을 못 찾으면 그냥 새로 켠다.
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"videojoin", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single) ::CloseHandle(single);
  return EXIT_SUCCESS;
}
