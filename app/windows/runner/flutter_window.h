#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>
#include <vector>

#include "desktop_ipc.h"
#include "drop_shelf_window.h"
#include "remote_host_win32.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  void SetInitialIpcBatch(std::wstring target_fp,
                          std::vector<std::wstring> paths);

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // Cold-start --target / --send arguments captured before engine startup.
  std::wstring initial_ipc_target_;
  std::vector<std::wstring> initial_ipc_paths_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<RemoteHostWin32> remote_host_;
  std::unique_ptr<linksend::DesktopIpcHost> desktop_ipc_;
  std::unique_ptr<linksend::DropShelfWindow> drop_shelf_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      drop_shelf_channel_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
