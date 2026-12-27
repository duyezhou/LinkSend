#pragma once

#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace linksend {

constexpr UINT kWmIpcDataAvailable = WM_APP + 101;
constexpr UINT_PTR kIpcFlushTimerId = 4101;

// Builds the per-user named pipe path:
// \\.\pipe\LinkSend_SingleInstance_IPC_<CurrentUserSID>
std::wstring BuildUserIpcPipeName();

// Parses --target <fp> and --send <path> arguments from argv (excluding argv[0]).
// Returns true if at least one --send path was extracted.
bool ExtractSendArgs(const std::vector<std::wstring>& args,
                     std::wstring* out_target_fp,
                     std::vector<std::wstring>* out_paths);

// Forwards --target / --send arguments to an already-running primary instance
// over the per-user named pipe. Returns true if a send payload was forwarded.
bool ForwardArgsToPrimaryInstance(const std::vector<std::wstring>& args);

// Strips --target <val> and --send <val> pairs from UTF-8 command line args
// so Dart's legacy positional argument handler does not double-process them.
std::vector<std::string> StripSendCliArgs(const std::vector<std::string>& args);

// Hosted inside FlutterWindow on the primary instance. Runs a background pipe
// listener, debounces bursts of Explorer multi-select launches over a 200ms
// window on the UI thread, and delivers aggregated payloads to Dart via
// MethodChannel("org.localsend.linksend/desktop_ipc").
class DesktopIpcHost {
 public:
  DesktopIpcHost(HWND hwnd,
                 flutter::BinaryMessenger* messenger,
                 std::wstring initial_target,
                 std::vector<std::wstring> initial_paths);
  ~DesktopIpcHost();

  DesktopIpcHost(const DesktopIpcHost&) = delete;
  DesktopIpcHost& operator=(const DesktopIpcHost&) = delete;

  void Start();
  void Stop();

  // Called from FlutterWindow::MessageHandler on the UI thread.
  // Returns true if the message was handled.
  bool HandleWindowMessage(UINT message, WPARAM wparam);

 private:
  void ListenerLoop();
  void AppendBatchLocked(const std::wstring& target_fp,
                         const std::vector<std::wstring>& paths);
  void FlushToDart();
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleClipboardUpdate();
  bool WriteClipboardText(const std::wstring& text, bool is_sensitive);

  static std::string WideToUtf8(const std::wstring& wstr);
  static std::wstring Utf8ToWide(const std::string& str);

  HWND hwnd_ = nullptr;
  std::wstring pipe_name_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  std::mutex mutex_;
  std::wstring pending_target_;
  std::vector<std::wstring> pending_paths_;
  bool dart_ready_ = false;
  bool clipboard_listener_registered_ = false;
  DWORD last_clipboard_seq_ = 0;
  DWORD last_written_seq_ = 0;

  std::atomic<bool> stopping_{false};
  std::thread listener_thread_;
};

}  // namespace linksend
