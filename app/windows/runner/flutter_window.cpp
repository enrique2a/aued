#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "clipboard_image.h"
#include "file_dialogs.h"
#include "flutter/generated_plugin_registrant.h"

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

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "aued/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleWindowCall(call, std::move(result));
      });
  dialogs_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "aued/dialogs",
          &flutter::StandardMethodCodec::GetInstance());
  dialogs_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleDialogsCall(call, std::move(result));
      });

  clipboard_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "aued/clipboard",
          &flutter::StandardMethodCodec::GetInstance());
  clipboard_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleClipboardCall(call, std::move(result));
      });

  instance_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "aued/instance",
          &flutter::StandardMethodCodec::GetInstance());
  SetPropW(GetHandle(), kInstanceProperty, reinterpret_cast<HANDLE>(1));

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (maximize_on_show_) {
      ShowWindow(GetHandle(), SW_SHOWMAXIMIZED);
    } else {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

namespace {

flutter::EncodableValue Key(const char* name) {
  return flutter::EncodableValue(std::string(name));
}

// An int from the map `args`, 0 if missing.
int GetInt(const flutter::EncodableMap& args, const char* name) {
  auto it = args.find(Key(name));
  if (it == args.end()) return 0;
  // Not `small`: the Windows headers define it as a macro (`char`).
  if (const auto* i32 = std::get_if<int32_t>(&it->second)) return *i32;
  if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*i64);
  }
  return 0;
}

// A string from the map `args`, empty if missing.
std::string GetString(const flutter::EncodableMap& args, const char* name) {
  auto it = args.find(Key(name));
  if (it == args.end()) return std::string();
  const auto* value = std::get_if<std::string>(&it->second);
  return value != nullptr ? *value : std::string();
}

}  // namespace

// "open" and "save": Explorer's dialog, modal over this window (Flutter
// keeps drawing while it is up). The texts come from the app, translated.
// Answers the chosen paths, none if cancelled, or an error if the dialog
// could not be shown (the app then uses its own file browser).
void FlutterWindow::HandleDialogsCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method != "open" && method != "save") {
    result->NotImplemented();
    return;
  }
  FileDialogRequest request;
  request.open = method == "open";
  if (const auto* args =
          std::get_if<flutter::EncodableMap>(call.arguments())) {
    request.folder = GetString(*args, "folder");
    request.name = GetString(*args, "name");
    request.title = GetString(*args, "title");
    request.all_files = GetString(*args, "all_files");
  }
  auto paths = ShowFileDialog(GetHandle(), request);
  if (!paths) {
    result->Error("no-dialog", "the file dialog could not be shown");
    return;
  }
  flutter::EncodableList list;
  for (const auto& path : *paths) list.emplace_back(path);
  result->Success(flutter::EncodableValue(list));
}

// "image": the clipboard's image as {"bytes", "type"}, or null for none.
// "copyImage": the image file in "bytes", of the kind "type", put on the
// clipboard; answers whether it is there.
void FlutterWindow::HandleClipboardCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "copyImage") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    const std::vector<uint8_t>* bytes = nullptr;
    std::string type;
    if (args != nullptr) {
      auto it = args->find(Key("bytes"));
      if (it != args->end()) {
        bytes = std::get_if<std::vector<uint8_t>>(&it->second);
      }
      type = GetString(*args, "type");
    }
    const bool copied =
        bytes != nullptr && WriteClipboardImage(GetHandle(), *bytes, type);
    result->Success(flutter::EncodableValue(copied));
    return;
  }
  if (call.method_name() != "image") {
    result->NotImplemented();
    return;
  }
  auto image = ReadClipboardImage(GetHandle());
  if (!image) {
    result->Success();
    return;
  }
  flutter::EncodableMap map = {
      {Key("bytes"), flutter::EncodableValue(std::move(image->bytes))},
      {Key("type"), flutter::EncodableValue(image->type)},
  };
  result->Success(flutter::EncodableValue(map));
}

void FlutterWindow::HandleWindowCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  HWND hwnd = GetHandle();
  const std::string& method = call.method_name();
  if (method == "quit") {
    // After answering, from the message loop.
    result->Success();
    PostMessage(hwnd, kQuitMessage, 0, 0);
    return;
  }
  if (method == "state") {
    RECT frame;
    GetWindowRect(hwnd, &frame);
    MONITORINFO monitor = {sizeof(MONITORINFO)};
    GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                   &monitor);
    const RECT& work = monitor.rcWork;
    flutter::EncodableMap state = {
        {Key("x"), flutter::EncodableValue(static_cast<int32_t>(frame.left))},
        {Key("y"), flutter::EncodableValue(static_cast<int32_t>(frame.top))},
        {Key("width"),
         flutter::EncodableValue(static_cast<int32_t>(frame.right - frame.left))},
        {Key("height"),
         flutter::EncodableValue(static_cast<int32_t>(frame.bottom - frame.top))},
        {Key("work_x"), flutter::EncodableValue(static_cast<int32_t>(work.left))},
        {Key("work_y"), flutter::EncodableValue(static_cast<int32_t>(work.top))},
        {Key("work_width"),
         flutter::EncodableValue(static_cast<int32_t>(work.right - work.left))},
        {Key("work_height"),
         flutter::EncodableValue(static_cast<int32_t>(work.bottom - work.top))},
        {Key("maximized"),
         flutter::EncodableValue(!fullscreen_ &&
                                 (IsZoomed(hwnd) != FALSE || maximize_on_show_))},
        {Key("fullscreen"), flutter::EncodableValue(fullscreen_)},
    };
    result->Success(flutter::EncodableValue(state));
    return;
  }
  if (method == "maximize") {
    if (IsWindowVisible(hwnd)) {
      ShowWindow(hwnd, SW_MAXIMIZE);
    } else {
      maximize_on_show_ = true;
    }
  } else if (method == "restore") {
    maximize_on_show_ = false;
    if (fullscreen_) SetFullscreen(false);
    if (IsZoomed(hwnd)) ShowWindow(hwnd, SW_RESTORE);
  } else if (method == "setFullscreen") {
    const auto* on = std::get_if<bool>(call.arguments());
    SetFullscreen(on != nullptr && *on);
  } else if (method == "setBounds") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args == nullptr) {
      result->Error("bad-args", "setBounds needs x, y, width and height");
      return;
    }
    if (fullscreen_) SetFullscreen(false);
    if (IsZoomed(hwnd)) ShowWindow(hwnd, SW_RESTORE);
    SetWindowPos(hwnd, nullptr, GetInt(*args, "x"), GetInt(*args, "y"),
                 GetInt(*args, "width"), GetInt(*args, "height"),
                 SWP_NOZORDER | SWP_NOACTIVATE);
  } else {
    result->NotImplemented();
    return;
  }
  result->Success();
}

// Full screen: no title bar or borders, covering the whole monitor; off,
// the window goes back to where and how it was.
void FlutterWindow::SetFullscreen(bool on) {
  HWND hwnd = GetHandle();
  if (on == fullscreen_) return;
  if (on) {
    style_before_fullscreen_ = GetWindowLong(hwnd, GWL_STYLE);
    GetWindowPlacement(hwnd, &placement_before_fullscreen_);
    MONITORINFO monitor = {sizeof(MONITORINFO)};
    GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                   &monitor);
    const RECT& r = monitor.rcMonitor;
    SetWindowLong(hwnd, GWL_STYLE,
                  static_cast<LONG>(style_before_fullscreen_ &
                                    ~static_cast<LONG>(WS_OVERLAPPEDWINDOW)));
    SetWindowPos(hwnd, HWND_TOP, r.left, r.top, r.right - r.left,
                 r.bottom - r.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    SetWindowLong(hwnd, GWL_STYLE, style_before_fullscreen_);
    SetWindowPlacement(hwnd, &placement_before_fullscreen_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
  }
  fullscreen_ = on;
}

void FlutterWindow::HandOver(const COPYDATASTRUCT* data) {
  if (instance_channel_ && data->lpData != nullptr && data->cbData > 0) {
    const char* bytes = static_cast<const char*>(data->lpData);
    std::vector<std::string> parts;
    std::string part;
    for (DWORD i = 0; i < data->cbData; i++) {
      if (bytes[i] == '\0') {
        parts.push_back(part);
        part.clear();
      } else {
        part += bytes[i];
      }
    }
    if (!part.empty()) parts.push_back(part);
    flutter::EncodableList args;
    for (size_t i = 1; i < parts.size(); i++) {
      args.push_back(flutter::EncodableValue(parts[i]));
    }
    flutter::EncodableMap map;
    map[flutter::EncodableValue("cwd")] =
        flutter::EncodableValue(parts.empty() ? std::string() : parts[0]);
    map[flutter::EncodableValue("args")] = flutter::EncodableValue(args);
    instance_channel_->InvokeMethod(
        "open", std::make_unique<flutter::EncodableValue>(map));
  }
  HWND hwnd = GetHandle();
  if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
}

void FlutterWindow::OnDestroy() {
  RemovePropW(GetHandle(), kInstanceProperty);
  instance_channel_ = nullptr;
  window_channel_ = nullptr;
  dialogs_channel_ = nullptr;
  clipboard_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kQuitMessage) {
    DestroyWindow(hwnd);
    return 0;
  }
  if (message == WM_COPYDATA) {
    const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (data != nullptr && data->dwData == kHandOverId) {
      HandOver(data);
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
