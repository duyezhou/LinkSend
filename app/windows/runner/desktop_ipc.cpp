#include "desktop_ipc.h"

#include <mmsystem.h>
#include <sddl.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>

namespace linksend {

namespace {

constexpr wchar_t kPipePrefix[] = L"\\\\.\\pipe\\LinkSend_SingleInstance_IPC_";

std::wstring TrimWhitespace(const std::wstring& input) {
  const auto start = input.find_first_not_of(L" \t\r\n");
  if (start == std::wstring::npos) return {};
  const auto end = input.find_last_not_of(L" \t\r\n");
  return input.substr(start, end - start + 1);
}

bool EqualsIgnoreCase(const std::wstring& a, const std::wstring& b) {
  if (a.size() != b.size()) return false;
  return _wcsicmp(a.c_str(), b.c_str()) == 0;
}

const std::vector<uint8_t>& GetMessageAlertWav() {
  static const std::vector<uint8_t> kWav = []() {
    constexpr uint32_t kSampleRate = 44100;
    constexpr uint32_t kTotalSamples = 14112;  // ~320 ms
    constexpr uint32_t kDataBytes = kTotalSamples * 2;
    constexpr double kTwoPi = 6.28318530717958647692;

    std::vector<uint8_t> buf;
    buf.reserve(44 + kDataBytes);

    auto append_u16 = [&](uint16_t v) {
      buf.push_back(static_cast<uint8_t>(v & 0xFF));
      buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
    };
    auto append_u32 = [&](uint32_t v) {
      buf.push_back(static_cast<uint8_t>(v & 0xFF));
      buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
      buf.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
      buf.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
    };
    auto append_tag = [&](const char tag[4]) {
      for (int i = 0; i < 4; ++i) buf.push_back(static_cast<uint8_t>(tag[i]));
    };

    append_tag("RIFF");
    append_u32(36 + kDataBytes);
    append_tag("WAVE");
    append_tag("fmt ");
    append_u32(16);
    append_u16(1);               // PCM
    append_u16(1);               // Mono
    append_u32(kSampleRate);
    append_u32(kSampleRate * 2); // ByteRate
    append_u16(2);               // BlockAlign
    append_u16(16);              // BitsPerSample
    append_tag("data");
    append_u32(kDataBytes);

    for (uint32_t i = 0; i < kTotalSamples; ++i) {
      const double t = static_cast<double>(i) / static_cast<double>(kSampleRate);
      // Two-note ascending chime (A5 -> E6) with smooth attack and decay.
      const double attack1 = std::min(1.0, t / 0.006);
      const double env1 = attack1 * std::exp(-t * 20.0);
      const double tone1 =
          0.85 * std::sin(kTwoPi * 880.0 * t) +
          0.15 * std::sin(kTwoPi * 1760.0 * t);

      double tone2_weighted = 0.0;
      const double t2 = t - 0.095;
      if (t2 >= 0.0) {
        const double attack2 = std::min(1.0, t2 / 0.006);
        const double env2 = attack2 * std::exp(-t2 * 13.5);
        const double tone2 =
            0.88 * std::sin(kTwoPi * 1318.51 * t2) +
            0.12 * std::sin(kTwoPi * 2637.02 * t2);
        tone2_weighted = env2 * tone2 * 0.46;
      }

      const double tail = std::min(1.0, static_cast<double>(kTotalSamples - 1 - i) / 441.0);
      const double sample = std::clamp((env1 * tone1 * 0.42 + tone2_weighted) * tail, -1.0, 1.0);
      const int16_t pcm = static_cast<int16_t>(std::lround(sample * 32767.0));
      append_u16(static_cast<uint16_t>(pcm));
    }

    return buf;
  }();
  return kWav;
}

void PlayMessageAlertChime() {
  const auto& wav = GetMessageAlertWav();
  if (!::PlaySoundW(reinterpret_cast<LPCWSTR>(wav.data()), nullptr,
                    SND_MEMORY | SND_ASYNC | SND_NODEFAULT)) {
    ::MessageBeep(MB_OK);
  }
}

}  // namespace

std::wstring BuildUserIpcPipeName() {
  HANDLE token = nullptr;
  if (::OpenProcessToken(::GetCurrentProcess(), TOKEN_QUERY, &token)) {
    DWORD needed = 0;
    ::GetTokenInformation(token, TokenUser, nullptr, 0, &needed);
    if (needed > 0) {
      std::vector<BYTE> buffer(needed);
      if (::GetTokenInformation(token, TokenUser, buffer.data(), needed, &needed)) {
        auto* user = reinterpret_cast<TOKEN_USER*>(buffer.data());
        LPWSTR sid_string = nullptr;
        if (::ConvertSidToStringSidW(user->User.Sid, &sid_string) && sid_string != nullptr) {
          std::wstring name = std::wstring(kPipePrefix) + sid_string;
          ::LocalFree(sid_string);
          ::CloseHandle(token);
          return name;
        }
      }
    }
    ::CloseHandle(token);
  }
  return std::wstring(kPipePrefix) + L"default";
}

bool ExtractSendArgs(const std::vector<std::wstring>& args,
                     std::wstring* out_target_fp,
                     std::vector<std::wstring>* out_paths) {
  if (out_target_fp) out_target_fp->clear();
  if (out_paths) out_paths->clear();

  std::wstring target_fp;
  std::vector<std::wstring> paths;

  for (size_t i = 0; i < args.size(); ++i) {
    if (args[i] == L"--target" && i + 1 < args.size()) {
      target_fp = TrimWhitespace(args[++i]);
    } else if (args[i] == L"--send" && i + 1 < args.size()) {
      std::wstring path = TrimWhitespace(args[++i]);
      if (!path.empty()) {
        const bool dup = std::any_of(paths.begin(), paths.end(), [&](const std::wstring& existing) {
          return EqualsIgnoreCase(existing, path);
        });
        if (!dup) {
          paths.push_back(std::move(path));
        }
      }
    }
  }

  if (out_target_fp) *out_target_fp = std::move(target_fp);
  if (out_paths) *out_paths = std::move(paths);
  return out_paths ? !out_paths->empty() : false;
}

bool ForwardArgsToPrimaryInstance(const std::vector<std::wstring>& args) {
  std::wstring target_fp;
  std::vector<std::wstring> paths;
  if (!ExtractSendArgs(args, &target_fp, &paths)) {
    return false;
  }

  std::wstring payload;
  for (const auto& path : paths) {
    payload += path;
    payload += L"\n";
  }
  std::wstring message = target_fp + L"\t" + payload;

  const std::wstring pipe_name = BuildUserIpcPipeName();
  HANDLE pipe = INVALID_HANDLE_VALUE;

  // Explorer spawns N processes simultaneously on multi-select; retry briefly
  // while the primary pipe server cycles or finishes startup.
  for (int attempt = 0; attempt < 25; ++attempt) {
    pipe = ::CreateFileW(pipe_name.c_str(), GENERIC_WRITE, 0, nullptr,
                         OPEN_EXISTING, 0, nullptr);
    if (pipe != INVALID_HANDLE_VALUE) {
      break;
    }
    const DWORD err = ::GetLastError();
    if (err == ERROR_PIPE_BUSY) {
      ::WaitNamedPipeW(pipe_name.c_str(), 200);
    } else {
      ::Sleep(80);
    }
  }

  if (pipe == INVALID_HANDLE_VALUE) {
    return false;
  }

  const BYTE* data_ptr = reinterpret_cast<const BYTE*>(message.data());
  DWORD total_bytes = static_cast<DWORD>(message.size() * sizeof(wchar_t));
  DWORD offset = 0;
  bool ok = true;
  while (offset < total_bytes) {
    DWORD written = 0;
    if (!::WriteFile(pipe, data_ptr + offset, total_bytes - offset, &written, nullptr) ||
        written == 0) {
      ok = false;
      break;
    }
    offset += written;
  }
  ::FlushFileBuffers(pipe);
  ::CloseHandle(pipe);
  return ok;
}

std::vector<std::string> StripSendCliArgs(const std::vector<std::string>& args) {
  std::vector<std::string> filtered;
  filtered.reserve(args.size());
  for (size_t i = 0; i < args.size(); ++i) {
    if ((args[i] == "--target" || args[i] == "--send") && i + 1 < args.size()) {
      ++i;
      continue;
    }
    filtered.push_back(args[i]);
  }
  return filtered;
}

DesktopIpcHost::DesktopIpcHost(HWND hwnd,
                               flutter::BinaryMessenger* messenger,
                               std::wstring initial_target,
                               std::vector<std::wstring> initial_paths)
    : hwnd_(hwnd), pipe_name_(BuildUserIpcPipeName()) {
  if (!initial_paths.empty()) {
    std::lock_guard<std::mutex> lock(mutex_);
    AppendBatchLocked(initial_target, initial_paths);
  }

  if (messenger != nullptr) {
    channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        messenger, "org.localsend.linksend/desktop_ipc",
        &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<flutter::EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
          HandleMethodCall(call, std::move(result));
        });
  }
}

DesktopIpcHost::~DesktopIpcHost() {
  Stop();
}

void DesktopIpcHost::Start() {
  if (listener_thread_.joinable()) {
    return;
  }
  if (hwnd_ != nullptr && !clipboard_listener_registered_) {
    if (::AddClipboardFormatListener(hwnd_)) {
      clipboard_listener_registered_ = true;
      last_clipboard_seq_ = ::GetClipboardSequenceNumber();
    }
  }
  stopping_.store(false);
  listener_thread_ = std::thread(&DesktopIpcHost::ListenerLoop, this);
}

void DesktopIpcHost::Stop() {
  if (stopping_.exchange(true)) {
    return;
  }
  if (hwnd_ != nullptr) {
    ::KillTimer(hwnd_, kIpcFlushTimerId);
    if (clipboard_listener_registered_) {
      ::RemoveClipboardFormatListener(hwnd_);
      clipboard_listener_registered_ = false;
    }
  }
  // Connect briefly to unblock ConnectNamedPipe in the listener thread.
  HANDLE wake = ::CreateFileW(pipe_name_.c_str(), GENERIC_WRITE, 0, nullptr,
                              OPEN_EXISTING, 0, nullptr);
  if (wake != INVALID_HANDLE_VALUE) {
    ::CloseHandle(wake);
  }
  if (listener_thread_.joinable()) {
    listener_thread_.join();
  }
  channel_.reset();
}

bool DesktopIpcHost::HandleWindowMessage(UINT message, WPARAM wparam) {
  if (message == kWmIpcDataAvailable) {
    if (hwnd_ != nullptr) {
      ::SetTimer(hwnd_, kIpcFlushTimerId, 200, nullptr);
    }
    return true;
  }
  if (message == WM_TIMER && wparam == kIpcFlushTimerId) {
    if (hwnd_ != nullptr) {
      ::KillTimer(hwnd_, kIpcFlushTimerId);
    }
    FlushToDart();
    return true;
  }
  if (message == WM_CLIPBOARDUPDATE) {
    HandleClipboardUpdate();
    return true;
  }
  return false;
}

void DesktopIpcHost::ListenerLoop() {
  while (!stopping_.load()) {
    HANDLE pipe = ::CreateNamedPipeW(
        pipe_name_.c_str(),
        PIPE_ACCESS_INBOUND,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
        PIPE_UNLIMITED_INSTANCES,
        0,
        65536,
        0,
        nullptr);
    if (pipe == INVALID_HANDLE_VALUE) {
      ::Sleep(150);
      continue;
    }

    BOOL connected = ::ConnectNamedPipe(pipe, nullptr)
                         ? TRUE
                         : (::GetLastError() == ERROR_PIPE_CONNECTED);
    if (connected && !stopping_.load()) {
      std::vector<BYTE> raw;
      BYTE chunk[4096];
      DWORD bytes_read = 0;
      while (::ReadFile(pipe, chunk, sizeof(chunk), &bytes_read, nullptr) &&
             bytes_read > 0) {
        raw.insert(raw.end(), chunk, chunk + bytes_read);
        if (raw.size() > 4 * 1024 * 1024) {
          break;
        }
      }

      if (raw.size() >= sizeof(wchar_t)) {
        const size_t wchar_count = raw.size() / sizeof(wchar_t);
        std::wstring msg(wchar_count, L'\0');
        std::memcpy(msg.data(), raw.data(), wchar_count * sizeof(wchar_t));

        const size_t tab_pos = msg.find(L'\t');
        std::wstring target_fp;
        std::wstring body = msg;
        if (tab_pos != std::wstring::npos) {
          target_fp = TrimWhitespace(msg.substr(0, tab_pos));
          body = msg.substr(tab_pos + 1);
        }

        std::vector<std::wstring> incoming_paths;
        size_t pos = 0;
        while (pos < body.size()) {
          size_t nl = body.find(L'\n', pos);
          if (nl == std::wstring::npos) nl = body.size();
          std::wstring line = TrimWhitespace(body.substr(pos, nl - pos));
          if (!line.empty()) {
            incoming_paths.push_back(std::move(line));
          }
          pos = nl + 1;
        }

        if (!incoming_paths.empty()) {
          {
            std::lock_guard<std::mutex> lock(mutex_);
            AppendBatchLocked(target_fp, incoming_paths);
          }
          if (hwnd_ != nullptr) {
            ::PostMessageW(hwnd_, kWmIpcDataAvailable, 0, 0);
          }
        }
      }
    }

    ::DisconnectNamedPipe(pipe);
    ::CloseHandle(pipe);
  }
}

void DesktopIpcHost::AppendBatchLocked(const std::wstring& target_fp,
                                       const std::vector<std::wstring>& paths) {
  if (!target_fp.empty()) {
    pending_target_ = target_fp;
  }
  for (const auto& path : paths) {
    const bool dup = std::any_of(
        pending_paths_.begin(), pending_paths_.end(),
        [&](const std::wstring& existing) { return EqualsIgnoreCase(existing, path); });
    if (!dup) {
      pending_paths_.push_back(path);
    }
  }
}

void DesktopIpcHost::FlushToDart() {
  std::wstring target_fp;
  std::vector<std::wstring> paths;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!dart_ready_ || pending_paths_.empty()) {
      return;
    }
    target_fp = std::move(pending_target_);
    paths = std::move(pending_paths_);
    pending_target_.clear();
    pending_paths_.clear();
  }

  if (!channel_) return;

  flutter::EncodableList encoded_paths;
  encoded_paths.reserve(paths.size());
  for (const auto& p : paths) {
    encoded_paths.push_back(flutter::EncodableValue(WideToUtf8(p)));
  }

  flutter::EncodableMap args;
  args[flutter::EncodableValue("targetFingerprint")] =
      flutter::EncodableValue(WideToUtf8(target_fp));
  args[flutter::EncodableValue("paths")] = flutter::EncodableValue(encoded_paths);

  channel_->InvokeMethod("onSendFiles",
                         std::make_unique<flutter::EncodableValue>(args));
}

void DesktopIpcHost::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "consumePendingSend") {
    std::wstring target_fp;
    std::vector<std::wstring> paths;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      dart_ready_ = true;
      target_fp = std::move(pending_target_);
      paths = std::move(pending_paths_);
      pending_target_.clear();
      pending_paths_.clear();
    }

    if (paths.empty()) {
      result->Success(flutter::EncodableValue());
      return;
    }

    flutter::EncodableList encoded_paths;
    encoded_paths.reserve(paths.size());
    for (const auto& p : paths) {
      encoded_paths.push_back(flutter::EncodableValue(WideToUtf8(p)));
    }
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("targetFingerprint")] =
        flutter::EncodableValue(WideToUtf8(target_fp));
    payload[flutter::EncodableValue("paths")] =
        flutter::EncodableValue(encoded_paths);
    result->Success(flutter::EncodableValue(payload));
    return;
  }

  if (call.method_name() == "playMessageAlertSound") {
    PlayMessageAlertChime();
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (call.method_name() == "setClipboardText") {
    std::string text;
    bool is_sensitive = false;
    if (const auto* map = std::get_if<flutter::EncodableMap>(call.arguments())) {
      if (auto it = map->find(flutter::EncodableValue("text")); it != map->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          text = *s;
        }
      }
      if (auto it = map->find(flutter::EncodableValue("isSensitive")); it != map->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          is_sensitive = *b;
        }
      }
    }
    const bool ok = WriteClipboardText(Utf8ToWide(text), is_sensitive);
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  result->NotImplemented();
}

void DesktopIpcHost::HandleClipboardUpdate() {
  if (!channel_) return;
  const DWORD seq = ::GetClipboardSequenceNumber();
  if (seq == 0 || seq == last_clipboard_seq_ || seq == last_written_seq_) {
    return;
  }

  bool opened = false;
  for (int attempt = 0; attempt < 3; ++attempt) {
    if (::OpenClipboard(hwnd_)) {
      opened = true;
      break;
    }
    ::Sleep(15);
  }
  if (!opened) return;

  bool is_sensitive = false;
  static const UINT kFmtExclude =
      ::RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing");
  static const UINT kFmtHistory =
      ::RegisterClipboardFormatW(L"CanIncludeInClipboardHistory");

  if (kFmtExclude != 0 && ::IsClipboardFormatAvailable(kFmtExclude)) {
    is_sensitive = true;
  }
  if (!is_sensitive && kFmtHistory != 0 && ::IsClipboardFormatAvailable(kFmtHistory)) {
    HANDLE h_hist = ::GetClipboardData(kFmtHistory);
    if (h_hist != nullptr) {
      const auto* ptr = static_cast<const DWORD*>(::GlobalLock(h_hist));
      if (ptr != nullptr) {
        if (::GlobalSize(h_hist) >= sizeof(DWORD) && *ptr == 0) {
          is_sensitive = true;
        }
        ::GlobalUnlock(h_hist);
      }
    }
  }

  std::string utf8_text;
  if (::IsClipboardFormatAvailable(CF_UNICODETEXT)) {
    HANDLE h_data = ::GetClipboardData(CF_UNICODETEXT);
    if (h_data != nullptr) {
      const auto* wptr = static_cast<const wchar_t*>(::GlobalLock(h_data));
      if (wptr != nullptr) {
        const size_t max_chars = ::GlobalSize(h_data) / sizeof(wchar_t);
        size_t len = 0;
        while (len < max_chars && wptr[len] != L'\0') {
          ++len;
        }
        // Cap conversion size to avoid allocating huge buffers.
        if (len > 0 && len <= 256 * 1024) {
          utf8_text = WideToUtf8(std::wstring(wptr, len));
        }
        ::GlobalUnlock(h_data);
      }
    }
  }
  ::CloseClipboard();

  last_clipboard_seq_ = seq;
  if (utf8_text.empty() || utf8_text.size() > 256 * 1024) {
    return;
  }

  flutter::EncodableMap args;
  args[flutter::EncodableValue("text")] = flutter::EncodableValue(utf8_text);
  args[flutter::EncodableValue("isSensitive")] = flutter::EncodableValue(is_sensitive);
  args[flutter::EncodableValue("seq")] = flutter::EncodableValue(static_cast<int64_t>(seq));
  channel_->InvokeMethod("onClipboardChanged",
                         std::make_unique<flutter::EncodableValue>(args));
}

bool DesktopIpcHost::WriteClipboardText(const std::wstring& text, bool is_sensitive) {
  bool opened = false;
  for (int attempt = 0; attempt < 3; ++attempt) {
    if (::OpenClipboard(hwnd_)) {
      opened = true;
      break;
    }
    ::Sleep(15);
  }
  if (!opened) return false;

  if (!::EmptyClipboard()) {
    ::CloseClipboard();
    return false;
  }

  const size_t bytes = (text.size() + 1) * sizeof(wchar_t);
  HGLOBAL h_text = ::GlobalAlloc(GMEM_MOVEABLE, bytes);
  if (h_text == nullptr) {
    ::CloseClipboard();
    return false;
  }
  void* dst = ::GlobalLock(h_text);
  if (dst == nullptr) {
    ::GlobalFree(h_text);
    ::CloseClipboard();
    return false;
  }
  std::memcpy(dst, text.c_str(), bytes);
  ::GlobalUnlock(h_text);
  if (::SetClipboardData(CF_UNICODETEXT, h_text) == nullptr) {
    ::GlobalFree(h_text);
    ::CloseClipboard();
    return false;
  }

  if (is_sensitive) {
    static const UINT kFmtExclude =
        ::RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing");
    static const UINT kFmtHistory =
        ::RegisterClipboardFormatW(L"CanIncludeInClipboardHistory");
    if (kFmtExclude != 0) {
      HGLOBAL h_ex = ::GlobalAlloc(GMEM_MOVEABLE, sizeof(DWORD));
      if (h_ex != nullptr) {
        auto* ex_ptr = static_cast<DWORD*>(::GlobalLock(h_ex));
        if (ex_ptr != nullptr) {
          *ex_ptr = 1;
          ::GlobalUnlock(h_ex);
          if (::SetClipboardData(kFmtExclude, h_ex) == nullptr) {
            ::GlobalFree(h_ex);
          }
        } else {
          ::GlobalFree(h_ex);
        }
      }
    }
    if (kFmtHistory != 0) {
      HGLOBAL h_hi = ::GlobalAlloc(GMEM_MOVEABLE, sizeof(DWORD));
      if (h_hi != nullptr) {
        auto* hi_ptr = static_cast<DWORD*>(::GlobalLock(h_hi));
        if (hi_ptr != nullptr) {
          *hi_ptr = 0;
          ::GlobalUnlock(h_hi);
          if (::SetClipboardData(kFmtHistory, h_hi) == nullptr) {
            ::GlobalFree(h_hi);
          }
        } else {
          ::GlobalFree(h_hi);
        }
      }
    }
  }

  ::CloseClipboard();
  const DWORD new_seq = ::GetClipboardSequenceNumber();
  last_written_seq_ = new_seq;
  last_clipboard_seq_ = new_seq;
  return true;
}

std::string DesktopIpcHost::WideToUtf8(const std::wstring& wstr) {
  if (wstr.empty()) return {};
  const int len = ::WideCharToMultiByte(
      CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()),
      nullptr, 0, nullptr, nullptr);
  if (len <= 0) return {};
  std::string out(static_cast<size_t>(len), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()),
                        out.data(), len, nullptr, nullptr);
  return out;
}

std::wstring DesktopIpcHost::Utf8ToWide(const std::string& str) {
  if (str.empty()) return {};
  const int len = ::MultiByteToWideChar(
      CP_UTF8, 0, str.data(), static_cast<int>(str.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, str.data(), static_cast<int>(str.size()),
                        out.data(), len);
  return out;
}

}  // namespace linksend
