#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // 두 번째로 실행된 프로그램이 넘겨준 파일을 Dart 로 전하는 통로.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      instance_channel_;
};

// 이 프로그램의 창이라는 표시(두 번째 실행이 기존 창을 찾을 때 쓴다).
constexpr wchar_t kMainWindowProp[] = L"videojoin.main";

// 두 번째 실행 → 기존 창으로 파일 목록을 보낼 때의 WM_COPYDATA 표시.
constexpr ULONG_PTR kOpenFilesCopyData = 0x564A0001;

#endif  // RUNNER_FLUTTER_WINDOW_H_
