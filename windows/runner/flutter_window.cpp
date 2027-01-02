#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

// How a window of this app is told from those of other Flutter apps.
constexpr const wchar_t kMark[] = L"PingNotesWindow";
constexpr const wchar_t kMutex[] = L"Local\\io.github.paolomongini.pingnotes";

// The kind of WM_COPYDATA with paths in it, in UTF-8, one on each line.
constexpr ULONG_PTR kOpenFiles = 0x50494E47;

BOOL CALLBACK FindMarked(HWND window, LPARAM found) {
  if (::GetPropW(window, kMark) == nullptr) return TRUE;
  *reinterpret_cast<HWND*>(found) = window;
  return FALSE;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::GiveToOpenApp(const std::vector<std::string>& arguments) {
  // Kept until the process ends.
  HANDLE mutex = ::CreateMutexW(nullptr, FALSE, kMutex);
  if (mutex == nullptr || ::GetLastError() != ERROR_ALREADY_EXISTS) {
    return false;
  }

  // It may have just been started, and have no window yet.
  HWND window = nullptr;
  for (int i = 0; i < 100 && window == nullptr; i++) {
    if (i > 0) ::Sleep(100);
    ::EnumWindows(FindMarked, reinterpret_cast<LPARAM>(&window));
  }
  if (window == nullptr) return true;

  std::string paths;
  for (const std::string& argument : arguments) {
    if (argument.empty() || argument[0] == '-') continue;
    if (!paths.empty()) paths += '\n';
    paths += argument;
  }
  DWORD process = 0;
  ::GetWindowThreadProcessId(window, &process);
  ::AllowSetForegroundWindow(process);
  COPYDATASTRUCT data = {};
  data.dwData = kOpenFiles;
  data.cbData = static_cast<DWORD>(paths.size());
  data.lpData = paths.data();
  DWORD_PTR result = 0;
  ::SendMessageTimeoutW(window, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data),
                        SMTO_ABORTIFHUNG, 5000, &result);
  return true;
}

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
  open_files_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "pingnotes/open_files",
          &flutter::StandardMethodCodec::GetInstance());
  ::SetPropW(GetHandle(), kMark, reinterpret_cast<HANDLE>(1));
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  return true;
}

void FlutterWindow::OnDestroy() {
  ::RemovePropW(GetHandle(), kMark);
  open_files_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_COPYDATA && open_files_) {
    const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (data != nullptr && data->dwData == kOpenFiles) {
      if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
      ::SetForegroundWindow(hwnd);
      const std::string paths(static_cast<const char*>(data->lpData),
                              data->lpData == nullptr ? 0 : data->cbData);
      flutter::EncodableList files;
      for (size_t start = 0; start < paths.size();) {
        const size_t end = std::min(paths.find('\n', start), paths.size());
        files.emplace_back(paths.substr(start, end - start));
        start = end + 1;
      }
      if (!files.empty()) {
        open_files_->InvokeMethod(
            "open", std::make_unique<flutter::EncodableValue>(files));
      }
      return TRUE;
    }
  }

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
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
