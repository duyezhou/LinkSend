#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::SetInitialIpcBatch(std::wstring target_fp,
                                       std::vector<std::wstring> paths) {
  initial_ipc_target_ = std::move(target_fp);
  initial_ipc_paths_ = std::move(paths);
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
  auto* messenger = flutter_controller_->engine()->messenger();
  remote_host_ = std::make_unique<RemoteHostWin32>(messenger);
  desktop_ipc_ = std::make_unique<linksend::DesktopIpcHost>(
      GetHandle(), messenger, std::move(initial_ipc_target_),
      std::move(initial_ipc_paths_));
  desktop_ipc_->Start();

  drop_shelf_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "org.localsend.linksend/drop_shelf",
          &flutter::StandardMethodCodec::GetInstance());

  drop_shelf_ = std::make_unique<linksend::DropShelfWindow>(
      [this](const linksend::ShelfDropPayload& payload) {
        if (!drop_shelf_channel_) return;
        flutter::EncodableList files;
        for (const auto& f : payload.file_paths) {
          files.emplace_back(f);
        }
        flutter::EncodableMap args;
        args[flutter::EncodableValue("targetFingerprint")] =
            flutter::EncodableValue(payload.target_fingerprint);
        args[flutter::EncodableValue("files")] = flutter::EncodableValue(files);
        args[flutter::EncodableValue("text")] =
            flutter::EncodableValue(payload.url_or_text);
        drop_shelf_channel_->InvokeMethod(
            "onDropPayload",
            std::make_unique<flutter::EncodableValue>(args));
      });
  drop_shelf_->Create(::GetModuleHandleW(nullptr));

  drop_shelf_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (!drop_shelf_) {
          result->Success();
          return;
        }
        const std::string& method = call.method_name();
        const auto* raw_args = call.arguments();
        if (method == "setEnabled") {
          bool enabled = false;
          if (raw_args) {
            if (const auto* b = std::get_if<bool>(raw_args)) {
              enabled = *b;
            } else if (const auto* m =
                           std::get_if<flutter::EncodableMap>(raw_args)) {
              auto it = m->find(flutter::EncodableValue("enabled"));
              if (it != m->end()) {
                if (const auto* mb = std::get_if<bool>(&it->second)) {
                  enabled = *mb;
                }
              }
            }
          }
          drop_shelf_->SetEnabled(enabled);
          result->Success();
          return;
        }
        if (method == "setEdge") {
          linksend::ShelfEdge edge = linksend::ShelfEdge::kRight;
          if (raw_args) {
            if (const auto* i = std::get_if<int32_t>(raw_args)) {
              edge = (*i == 1) ? linksend::ShelfEdge::kLeft
                               : linksend::ShelfEdge::kRight;
            } else if (const auto* s = std::get_if<std::string>(raw_args)) {
              edge = (*s == "left") ? linksend::ShelfEdge::kLeft
                                    : linksend::ShelfEdge::kRight;
            } else if (const auto* m =
                           std::get_if<flutter::EncodableMap>(raw_args)) {
              auto it = m->find(flutter::EncodableValue("edge"));
              if (it != m->end()) {
                if (const auto* mi = std::get_if<int32_t>(&it->second)) {
                  edge = (*mi == 1) ? linksend::ShelfEdge::kLeft
                                    : linksend::ShelfEdge::kRight;
                } else if (const auto* ms =
                               std::get_if<std::string>(&it->second)) {
                  edge = (*ms == "left") ? linksend::ShelfEdge::kLeft
                                         : linksend::ShelfEdge::kRight;
                }
              }
            }
          }
          drop_shelf_->SetEdge(edge);
          result->Success();
          return;
        }
        if (method == "updateDevices") {
          std::vector<linksend::ShelfDeviceItem> items;
          if (raw_args) {
            if (const auto* list =
                    std::get_if<flutter::EncodableList>(raw_args)) {
              for (const auto& entry : *list) {
                const auto* map = std::get_if<flutter::EncodableMap>(&entry);
                if (!map) continue;
                linksend::ShelfDeviceItem item;
                if (auto it = map->find(flutter::EncodableValue("fingerprint"));
                    it != map->end()) {
                  if (const auto* s = std::get_if<std::string>(&it->second)) {
                    item.fingerprint = *s;
                  }
                }
                if (auto it = map->find(flutter::EncodableValue("alias"));
                    it != map->end()) {
                  if (const auto* s = std::get_if<std::string>(&it->second)) {
                    item.alias = *s;
                  }
                }
                if (auto it = map->find(flutter::EncodableValue("deviceType"));
                    it != map->end()) {
                  if (const auto* s = std::get_if<std::string>(&it->second)) {
                    item.device_type = *s;
                  }
                }
                if (auto it = map->find(flutter::EncodableValue("online"));
                    it != map->end()) {
                  if (const auto* b = std::get_if<bool>(&it->second)) {
                    item.online = *b;
                  }
                }
                if (!item.fingerprint.empty() && !item.alias.empty()) {
                  items.push_back(std::move(item));
                }
              }
            }
          }
          drop_shelf_->UpdateDevices(items);
          result->Success();
          return;
        }
        if (method == "updateProgress") {
          std::string fp;
          double progress = -1.0;
          if (raw_args) {
            if (const auto* map =
                    std::get_if<flutter::EncodableMap>(raw_args)) {
              if (auto it = map->find(flutter::EncodableValue("fingerprint"));
                  it != map->end()) {
                if (const auto* s = std::get_if<std::string>(&it->second)) {
                  fp = *s;
                }
              }
              if (auto it = map->find(flutter::EncodableValue("progress"));
                  it != map->end()) {
                if (const auto* d = std::get_if<double>(&it->second)) {
                  progress = *d;
                } else if (const auto* i = std::get_if<int32_t>(&it->second)) {
                  progress = static_cast<double>(*i);
                }
              }
            }
          }
          if (!fp.empty()) {
            drop_shelf_->UpdateProgress(fp, progress);
          }
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  return true;
}

void FlutterWindow::OnDestroy() {
  if (drop_shelf_channel_) {
    drop_shelf_channel_->SetMethodCallHandler(nullptr);
    drop_shelf_channel_.reset();
  }
  if (drop_shelf_) {
    drop_shelf_->Destroy();
    drop_shelf_.reset();
  }
  if (desktop_ipc_) {
    desktop_ipc_->Stop();
    desktop_ipc_.reset();
  }
  remote_host_ = nullptr;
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

  if (desktop_ipc_ && desktop_ipc_->HandleWindowMessage(message, wparam)) {
    return 0;
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
