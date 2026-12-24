#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// One aued per Windows session (lib/src/instance.dart): the window
// carries this property, and a later launch in the same session hands it
// its command line in a WM_COPYDATA marked kHandOverId: the folder it
// started in, then each argument, all UTF-8 and NUL-separated.
constexpr const wchar_t kInstanceProperty[] = L"net.aurlen.aued.instance";
constexpr ULONG_PTR kHandOverId = 0x61756564;  // "aued"

// Posted to the window by aued/window's "quit": it then destroys itself,
// as its close button does, so the engine shuts down while the message
// loop still runs.
constexpr UINT kQuitMessage = WM_APP + 1;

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

  // aued/window: lets the app size its own window (lib/src/window.dart),
  // for when its borders can't be dragged, as over RDP.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  void HandleWindowCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void SetFullscreen(bool on);

  // aued/dialogs: Explorer's Open and Save dialogs
  // (lib/src/file_dialogs.dart).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      dialogs_channel_;
  void HandleDialogsCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // aued/clipboard: an image on the clipboard, which Flutter's own
  // clipboard can't read (lib/src/clipboard_image.dart).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      clipboard_channel_;
  void HandleClipboardCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // aued/instance: the command lines later launches hand over.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      instance_channel_;
  // Hands `data` (see kHandOverId) to the app and comes to the front.
  void HandOver(const COPYDATASTRUCT* data);

  // Asked to maximize before the first frame: shown maximized then.
  bool maximize_on_show_ = false;
  bool fullscreen_ = false;
  // The window as it was before full screen, to go back to.
  LONG style_before_fullscreen_ = 0;
  WINDOWPLACEMENT placement_before_fullscreen_ = {sizeof(WINDOWPLACEMENT)};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
