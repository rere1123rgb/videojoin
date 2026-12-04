#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // 중복 실행 막기: 두 번째 실행이 이 창을 찾을 수 있게 표시하고,
  // 넘겨받은 파일을 Dart 로 보낼 통로를 연다.
  ::SetPropW(GetHandle(), kMainWindowProp, reinterpret_cast<HANDLE>(1));
  instance_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "videojoin/instance",
          &flutter::StandardMethodCodec::GetInstance());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  ::RemovePropW(GetHandle(), kMainWindowProp);
  instance_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_COPYDATA: {
      // 두 번째로 실행된 프로그램이 보낸 파일 목록(줄바꿈으로 이음, UTF-16).
      auto* cds = reinterpret_cast<COPYDATASTRUCT*>(lparam);
      if (cds && cds->dwData == kOpenFilesCopyData) {
        flutter::EncodableList files;
        if (cds->lpData && cds->cbData >= sizeof(wchar_t)) {
          std::wstring all(static_cast<const wchar_t*>(cds->lpData),
                           cds->cbData / sizeof(wchar_t));
          size_t start = 0;
          while (start <= all.size()) {
            size_t end = all.find(L'\n', start);
            if (end == std::wstring::npos) end = all.size();
            if (end > start) {
              std::wstring one = all.substr(start, end - start);
              files.push_back(flutter::EncodableValue(Utf8FromUtf16(one.c_str())));
            }
            start = end + 1;
          }
        }
        // 창을 앞으로(최소화돼 있으면 펼친다).
        if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
        ::ShowWindow(hwnd, SW_SHOW);
        ::SetForegroundWindow(hwnd);
        if (instance_channel_) {
          instance_channel_->InvokeMethod(
              "activate", std::make_unique<flutter::EncodableValue>(files));
        }
        return TRUE;
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
