#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <iterator>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

// One aued per Windows session (each remote desktop session is its own):
// if one runs in this session, hands it `arguments` and the current
// folder and answers true, so this launch ends. False if none runs, or
// it couldn't be reached (still starting, or running elevated): this
// launch then starts on its own.
static bool HandOverToRunning(const std::vector<std::string>& arguments) {
  // Held until this process ends; released by Windows then.
  ::CreateMutexW(nullptr, FALSE, L"Local\\com.aurlen.aued");
  if (::GetLastError() != ERROR_ALREADY_EXISTS) return false;
  wchar_t cwd[MAX_PATH * 4] = L"";
  ::GetCurrentDirectoryW(static_cast<DWORD>(std::size(cwd)), cwd);
  std::string payload = Utf8FromUtf16(cwd);
  payload.push_back('\0');
  for (const std::string& argument : arguments) {
    payload += argument;
    payload.push_back('\0');
  }
  // The running one may still be opening its window.
  for (int attempt = 0; attempt < 50; attempt++) {
    HWND window = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"aued");
    if (window != nullptr && ::GetPropW(window, kInstanceProperty) != nullptr) {
      DWORD process = 0;
      ::GetWindowThreadProcessId(window, &process);
      ::AllowSetForegroundWindow(process);
      COPYDATASTRUCT data = {kHandOverId, static_cast<DWORD>(payload.size()),
                             payload.data()};
      DWORD_PTR answer = 0;
      return ::SendMessageTimeoutW(window, WM_COPYDATA, 0,
                                   reinterpret_cast<LPARAM>(&data),
                                   SMTO_ABORTIFHUNG, 5000, &answer) != 0 &&
             answer == TRUE;
    }
    ::Sleep(100);
  }
  return false;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  if (HandOverToRunning(command_line_arguments)) {
    return EXIT_SUCCESS;
  }

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"aued", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
