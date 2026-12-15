#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <shellapi.h>

#include "desktop_ipc.h"
#include "flutter_window.h"
#include "utils.h"
#include "winrt_ext.h"

namespace {

std::vector<std::wstring> GetWideCommandLineArgs() {
  std::vector<std::wstring> result;
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return result;
  }
  for (int i = 1; i < argc; ++i) {
    result.emplace_back(argv[i]);
  }
  ::LocalFree(argv);
  return result;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  const std::vector<std::wstring> wide_args = GetWideCommandLineArgs();

  HANDLE single_instance_mutex =
      ::CreateMutexW(nullptr, TRUE, L"Local\\LinkSend_SingleInstance_Mutex");
  if (single_instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS) {
    const bool forwarded = linksend::ForwardArgsToPrimaryInstance(wide_args);
    if (!forwarded &&
        (command_line == nullptr || wcsstr(command_line, L"--hidden") == nullptr)) {
      HWND existing =
          ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"LinkSend");
      if (existing != nullptr) {
        if (::IsIconic(existing)) {
          ::ShowWindow(existing, SW_RESTORE);
        } else {
          ::ShowWindow(existing, SW_SHOW);
        }
        ::SetForegroundWindow(existing);
      }
    }
    ::CloseHandle(single_instance_mutex);
    return EXIT_SUCCESS;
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

  std::wstring initial_ipc_target;
  std::vector<std::wstring> initial_ipc_paths;
  linksend::ExtractSendArgs(wide_args, &initial_ipc_target, &initial_ipc_paths);

  std::vector<std::string> command_line_arguments =
      linksend::StripSendCliArgs(GetCommandLineArguments());

  if (IsRunningWithIdentity()) {
    winrt::hstring share_arg = GetSharedMedia();
    if (!share_arg.empty()) {
      printf("share: %ls\n", share_arg.c_str());
      command_line_arguments.push_back("--share");
      command_line_arguments.push_back(Utf8FromUtf16(share_arg.c_str()));
    }
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  window.SetInitialIpcBatch(std::move(initial_ipc_target),
                            std::move(initial_ipc_paths));
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(920, 640);
  if (!window.Create(L"LinkSend", origin, size)) {
    if (single_instance_mutex != nullptr) {
      ::CloseHandle(single_instance_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance_mutex != nullptr) {
    ::CloseHandle(single_instance_mutex);
  }
  return EXIT_SUCCESS;
}
