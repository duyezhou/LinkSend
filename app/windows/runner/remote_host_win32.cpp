#include "remote_host_win32.h"

#include <winsock2.h>
#include <iphlpapi.h>
#include <windows.h>
#include <mmsystem.h>
#include <objidl.h>

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <queue>
#include <string>
#include <vector>

using std::max;
using std::min;
#include <gdiplus.h>

#include <flutter/standard_method_codec.h>

namespace {

struct MonitorEntry {
  int index = 0;
  std::string name;
  RECT rect{};
  bool is_primary = false;
};

BOOL CALLBACK EnumMonitorsProc(HMONITOR hmon, HDC /*hdc*/, LPRECT /*lprect*/, LPARAM lparam) {
  auto* list = reinterpret_cast<std::vector<MonitorEntry>*>(lparam);
  MONITORINFOEXW info{};
  info.cbSize = sizeof(MONITORINFOEXW);
  if (::GetMonitorInfoW(hmon, &info)) {
    MonitorEntry entry;
    entry.index = static_cast<int>(list->size());
    entry.rect = info.rcMonitor;
    entry.is_primary = (info.dwFlags & MONITORINFOF_PRIMARY) != 0;
    char utf8_name[128] = {0};
    ::WideCharToMultiByte(CP_UTF8, 0, info.szDevice, -1, utf8_name, sizeof(utf8_name), nullptr, nullptr);
    entry.name = std::string("显示器 ") + std::to_string(entry.index + 1);
    if (entry.is_primary) {
      entry.name += " (主屏)";
    }
    list->push_back(entry);
  }
  return TRUE;
}

std::vector<MonitorEntry> EnumerateMonitors() {
  std::vector<MonitorEntry> monitors;
  ::EnumDisplayMonitors(nullptr, nullptr, EnumMonitorsProc, reinterpret_cast<LPARAM>(&monitors));
  if (monitors.empty()) {
    MonitorEntry fallback;
    fallback.index = 0;
    fallback.name = "主屏幕";
    fallback.rect = {0, 0, ::GetSystemMetrics(SM_CXSCREEN), ::GetSystemMetrics(SM_CYSCREEN)};
    fallback.is_primary = true;
    monitors.push_back(fallback);
  }
  return monitors;
}

flutter::EncodableList BuildDisplaysEncodable(const std::vector<MonitorEntry>& monitors) {
  flutter::EncodableList out;
  for (const auto& m : monitors) {
    flutter::EncodableMap item;
    item[flutter::EncodableValue("index")] = flutter::EncodableValue(m.index);
    item[flutter::EncodableValue("name")] = flutter::EncodableValue(m.name);
    item[flutter::EncodableValue("left")] = flutter::EncodableValue(static_cast<int>(m.rect.left));
    item[flutter::EncodableValue("top")] = flutter::EncodableValue(static_cast<int>(m.rect.top));
    item[flutter::EncodableValue("width")] = flutter::EncodableValue(static_cast<int>(m.rect.right - m.rect.left));
    item[flutter::EncodableValue("height")] = flutter::EncodableValue(static_cast<int>(m.rect.bottom - m.rect.top));
    item[flutter::EncodableValue("scaleFactor")] = flutter::EncodableValue(1.0);
    item[flutter::EncodableValue("isPrimary")] = flutter::EncodableValue(m.is_primary);
    out.push_back(flutter::EncodableValue(item));
  }
  return out;
}

std::vector<std::string> QueryLocalMacAddresses() {
  std::vector<std::string> macs;
  ULONG buf_len = 16384;
  std::vector<uint8_t> buffer(buf_len);
  auto* addrs = reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buffer.data());
  ULONG ret = ::GetAdaptersAddresses(AF_UNSPEC, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST, nullptr, addrs, &buf_len);
  if (ret == ERROR_BUFFER_OVERFLOW) {
    buffer.resize(buf_len);
    addrs = reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buffer.data());
    ret = ::GetAdaptersAddresses(AF_UNSPEC, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST, nullptr, addrs, &buf_len);
  }
  if (ret != NO_ERROR) {
    return macs;
  }
  for (PIP_ADAPTER_ADDRESSES cur = addrs; cur != nullptr; cur = cur->Next) {
    if (cur->IfType == IF_TYPE_SOFTWARE_LOOPBACK || cur->PhysicalAddressLength != 6) {
      continue;
    }
    if (cur->OperStatus != IfOperStatusUp) {
      continue;
    }
    char formatted[24] = {0};
    std::snprintf(
        formatted, sizeof(formatted), "%02X:%02X:%02X:%02X:%02X:%02X",
        cur->PhysicalAddress[0], cur->PhysicalAddress[1], cur->PhysicalAddress[2],
        cur->PhysicalAddress[3], cur->PhysicalAddress[4], cur->PhysicalAddress[5]);
    std::string mac_str(formatted);
    if (mac_str != "00:00:00:00:00:00" &&
        std::find(macs.begin(), macs.end(), mac_str) == macs.end()) {
      macs.push_back(mac_str);
    }
  }
  return macs;
}

class GdiPlusContext {
 public:
  GdiPlusContext() {
    Gdiplus::GdiplusStartupInput input;
    if (Gdiplus::GdiplusStartup(&token_, &input, nullptr) == Gdiplus::Ok) {
      initialized_ = FindEncoderClsid(L"image/jpeg", &jpeg_clsid_);
    }
  }

  ~GdiPlusContext() {
    if (token_ != 0) {
      Gdiplus::GdiplusShutdown(token_);
    }
  }

  bool initialized() const { return initialized_; }
  const CLSID& jpeg_clsid() const { return jpeg_clsid_; }

 private:
  static bool FindEncoderClsid(const wchar_t* format, CLSID* clsid) {
    UINT num = 0;
    UINT size = 0;
    Gdiplus::GetImageEncodersSize(&num, &size);
    if (size == 0) {
      return false;
    }
    std::vector<uint8_t> buf(size);
    auto* codecs = reinterpret_cast<Gdiplus::ImageCodecInfo*>(buf.data());
    if (Gdiplus::GetImageEncoders(num, size, codecs) != Gdiplus::Ok) {
      return false;
    }
    for (UINT i = 0; i < num; ++i) {
      if (std::wcscmp(codecs[i].MimeType, format) == 0) {
        *clsid = codecs[i].Clsid;
        return true;
      }
    }
    return false;
  }

  ULONG_PTR token_ = 0;
  bool initialized_ = false;
  CLSID jpeg_clsid_{};
};

GdiPlusContext& GetGdiPlus() {
  static GdiPlusContext ctx;
  return ctx;
}

uint64_t LastFrameHashStorage(bool update, uint64_t next_val) {
  static uint64_t last_hash = 0;
  if (update) {
    last_hash = next_val;
  }
  return last_hash;
}

uint64_t ComputeSampledHash(const uint8_t* pixels, size_t total_bytes, int width, int height) {
  uint64_t hash = 14695981039346656037ULL;
  hash ^= static_cast<uint64_t>(width);
  hash *= 1099511628211ULL;
  hash ^= static_cast<uint64_t>(height);
  hash *= 1099511628211ULL;
  const size_t step = max<size_t>(64, total_bytes / 4096);
  for (size_t i = 0; i < total_bytes; i += step) {
    hash ^= pixels[i];
    hash *= 1099511628211ULL;
  }
  return hash;
}

const flutter::EncodableValue* LookupMapValue(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

int GetIntArg(const flutter::EncodableMap& map, const char* key, int fallback) {
  const auto* val = LookupMapValue(map, key);
  if (!val) return fallback;
  if (const auto* i32 = std::get_if<int32_t>(val)) return *i32;
  if (const auto* i64 = std::get_if<int64_t>(val)) return static_cast<int>(*i64);
  return fallback;
}

double GetDoubleArg(const flutter::EncodableMap& map, const char* key, double fallback) {
  const auto* val = LookupMapValue(map, key);
  if (!val) return fallback;
  if (const auto* d = std::get_if<double>(val)) return *d;
  if (const auto* i32 = std::get_if<int32_t>(val)) return static_cast<double>(*i32);
  if (const auto* i64 = std::get_if<int64_t>(val)) return static_cast<double>(*i64);
  return fallback;
}

bool GetBoolArg(const flutter::EncodableMap& map, const char* key, bool fallback) {
  const auto* val = LookupMapValue(map, key);
  if (!val) return fallback;
  if (const auto* b = std::get_if<bool>(val)) return *b;
  return fallback;
}

std::string GetStringArg(const flutter::EncodableMap& map, const char* key) {
  const auto* val = LookupMapValue(map, key);
  if (!val) return "";
  if (const auto* s = std::get_if<std::string>(val)) return *s;
  return "";
}

WORD MapKeyToVk(const std::string& key) {
  if (key.size() == 1) {
    char c = key[0];
    if (c >= 'a' && c <= 'z') return static_cast<WORD>('A' + (c - 'a'));
    if (c >= 'A' && c <= 'Z') return static_cast<WORD>(c);
    if (c >= '0' && c <= '9') return static_cast<WORD>(c);
    if (c == ' ') return VK_SPACE;
    SHORT vk_scan = ::VkKeyScanA(c);
    if (vk_scan != -1) return static_cast<WORD>(vk_scan & 0xFF);
  }
  if (key == "Enter" || key == "NumpadEnter") return VK_RETURN;
  if (key == "Backspace") return VK_BACK;
  if (key == "Tab") return VK_TAB;
  if (key == "Escape" || key == "Esc") return VK_ESCAPE;
  if (key == "Space" || key == " ") return VK_SPACE;
  if (key == "Delete") return VK_DELETE;
  if (key == "Insert") return VK_INSERT;
  if (key == "Home") return VK_HOME;
  if (key == "End") return VK_END;
  if (key == "PageUp" || key == "Page Up") return VK_PRIOR;
  if (key == "PageDown" || key == "Page Down") return VK_NEXT;
  if (key == "ArrowUp" || key == "Arrow Up") return VK_UP;
  if (key == "ArrowDown" || key == "Arrow Down") return VK_DOWN;
  if (key == "ArrowLeft" || key == "Arrow Left") return VK_LEFT;
  if (key == "ArrowRight" || key == "Arrow Right") return VK_RIGHT;
  if (key == "Control" || key == "Control Left" || key == "Control Right") return VK_CONTROL;
  if (key == "Shift" || key == "Shift Left" || key == "Shift Right") return VK_SHIFT;
  if (key == "Alt" || key == "Alt Left" || key == "Alt Right") return VK_MENU;
  if (key == "Meta" || key == "Super" || key == "Meta Left") return VK_LWIN;
  if (key == "F1") return VK_F1;
  if (key == "F2") return VK_F2;
  if (key == "F3") return VK_F3;
  if (key == "F4") return VK_F4;
  if (key == "F5") return VK_F5;
  if (key == "F6") return VK_F6;
  if (key == "F7") return VK_F7;
  if (key == "F8") return VK_F8;
  if (key == "F9") return VK_F9;
  if (key == "F10") return VK_F10;
  if (key == "F11") return VK_F11;
  if (key == "F12") return VK_F12;
  return 0;
}

void SendKeyTap(WORD vk, bool down) {
  INPUT inp{};
  inp.type = INPUT_KEYBOARD;
  inp.ki.wVk = vk;
  inp.ki.dwFlags = down ? 0 : KEYEVENTF_KEYUP;
  ::SendInput(1, &inp, sizeof(INPUT));
}

void SendKeyCombo(const std::vector<WORD>& keys) {
  for (WORD vk : keys) {
    SendKeyTap(vk, true);
  }
  for (auto it = keys.rbegin(); it != keys.rend(); ++it) {
    SendKeyTap(*it, false);
  }
}

// Lightweight WinMM 16kHz 16-bit mono PCM audio stream manager for voice intercom.
class WinMmAudioEngine {
 public:
  bool Start() {
    std::lock_guard<std::mutex> lock(mu_);
    if (running_) return true;

    WAVEFORMATEX fmt{};
    fmt.wFormatTag = WAVE_FORMAT_PCM;
    fmt.nChannels = 1;
    fmt.nSamplesPerSec = 16000;
    fmt.wBitsPerSample = 16;
    fmt.nBlockAlign = 2;
    fmt.nAvgBytesPerSec = 32000;

    if (::waveOutOpen(&wave_out_, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL) != MMSYSERR_NOERROR) {
      wave_out_ = nullptr;
    }

    if (::waveInOpen(&wave_in_, WAVE_MAPPER, &fmt, reinterpret_cast<DWORD_PTR>(&WaveInProc),
                     reinterpret_cast<DWORD_PTR>(this), CALLBACK_FUNCTION) != MMSYSERR_NOERROR) {
      wave_in_ = nullptr;
      return wave_out_ != nullptr;
    }

    running_ = true;
    for (int i = 0; i < kNumInBuffers; ++i) {
      in_buffers_[i].assign(1280, 0);
      std::memset(&in_headers_[i], 0, sizeof(WAVEHDR));
      in_headers_[i].lpData = reinterpret_cast<LPSTR>(in_buffers_[i].data());
      in_headers_[i].dwBufferLength = static_cast<DWORD>(in_buffers_[i].size());
      ::waveInPrepareHeader(wave_in_, &in_headers_[i], sizeof(WAVEHDR));
      ::waveInAddBuffer(wave_in_, &in_headers_[i], sizeof(WAVEHDR));
    }
    ::waveInStart(wave_in_);
    return true;
  }

  void Stop() {
    HWAVEIN win = nullptr;
    HWAVEOUT wout = nullptr;
    {
      std::lock_guard<std::mutex> lock(mu_);
      if (!running_ && !wave_in_ && !wave_out_) return;
      running_ = false;
      win = wave_in_;
      wout = wave_out_;
      wave_in_ = nullptr;
      wave_out_ = nullptr;
    }
    if (win) {
      ::waveInReset(win);
      for (int i = 0; i < kNumInBuffers; ++i) {
        ::waveInUnprepareHeader(win, &in_headers_[i], sizeof(WAVEHDR));
      }
      ::waveInClose(win);
    }
    if (wout) {
      ::waveOutReset(wout);
      ::waveOutClose(wout);
    }
    std::lock_guard<std::mutex> lock(mu_);
    while (!captured_chunks_.empty()) {
      captured_chunks_.pop();
    }
  }

  std::vector<uint8_t> PopCaptured() {
    std::lock_guard<std::mutex> lock(mu_);
    if (captured_chunks_.empty()) {
      return {};
    }
    auto out = std::move(captured_chunks_.front());
    captured_chunks_.pop();
    return out;
  }

  void PlayChunk(const std::vector<uint8_t>& pcm) {
    std::lock_guard<std::mutex> lock(mu_);
    if (!wave_out_ || pcm.empty()) return;
    // Clean up completed output blocks
    for (auto it = out_blocks_.begin(); it != out_blocks_.end();) {
      if ((it->hdr.dwFlags & WHDR_DONE) != 0) {
        ::waveOutUnprepareHeader(wave_out_, &it->hdr, sizeof(WAVEHDR));
        it = out_blocks_.erase(it);
      } else {
        ++it;
      }
    }
    if (out_blocks_.size() > 16) {
      return;
    }
    out_blocks_.emplace_back();
    auto& blk = out_blocks_.back();
    blk.data = pcm;
    std::memset(&blk.hdr, 0, sizeof(WAVEHDR));
    blk.hdr.lpData = reinterpret_cast<LPSTR>(blk.data.data());
    blk.hdr.dwBufferLength = static_cast<DWORD>(blk.data.size());
    if (::waveOutPrepareHeader(wave_out_, &blk.hdr, sizeof(WAVEHDR)) == MMSYSERR_NOERROR) {
      ::waveOutWrite(wave_out_, &blk.hdr, sizeof(WAVEHDR));
    }
  }

 private:
  struct OutBlock {
    WAVEHDR hdr{};
    std::vector<uint8_t> data;
  };

  static void CALLBACK WaveInProc(HWAVEIN hwi, UINT msg, DWORD_PTR instance, DWORD_PTR param1, DWORD_PTR /*param2*/) {
    if (msg != WIM_DATA) return;
    auto* self = reinterpret_cast<WinMmAudioEngine*>(instance);
    auto* hdr = reinterpret_cast<WAVEHDR*>(param1);
    std::lock_guard<std::mutex> lock(self->mu_);
    if (!self->running_ || !self->wave_in_) return;
    if (hdr->dwBytesRecorded > 0) {
      if (self->captured_chunks_.size() < 25) {
        const auto* ptr = reinterpret_cast<const uint8_t*>(hdr->lpData);
        self->captured_chunks_.emplace(ptr, ptr + hdr->dwBytesRecorded);
      }
    }
    ::waveInAddBuffer(hwi, hdr, sizeof(WAVEHDR));
  }

  static constexpr int kNumInBuffers = 4;
  std::mutex mu_;
  bool running_ = false;
  HWAVEIN wave_in_ = nullptr;
  HWAVEOUT wave_out_ = nullptr;
  std::vector<uint8_t> in_buffers_[kNumInBuffers];
  WAVEHDR in_headers_[kNumInBuffers]{};
  std::queue<std::vector<uint8_t>> captured_chunks_;
  std::vector<OutBlock> out_blocks_;
};

WinMmAudioEngine& GetAudioEngine() {
  static WinMmAudioEngine engine;
  return engine;
}

}  // namespace

RemoteHostWin32::RemoteHostWin32(flutter::BinaryMessenger* messenger) {
  GetGdiPlus();
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "org.localsend.unidesk/native_remote",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) { HandleMethodCall(call, std::move(result)); });
}

RemoteHostWin32::~RemoteHostWin32() {
  GetAudioEngine().Stop();
}

void RemoteHostWin32::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  const flutter::EncodableMap empty_args;
  const auto* args_ptr = call.arguments() ? std::get_if<flutter::EncodableMap>(call.arguments()) : nullptr;
  const flutter::EncodableMap& args = args_ptr ? *args_ptr : empty_args;

  if (method == "getCapabilities") {
    const auto monitors = EnumerateMonitors();
    const auto macs = QueryLocalMacAddresses();
    flutter::EncodableList mac_list;
    for (const auto& m : macs) {
      mac_list.push_back(flutter::EncodableValue(m));
    }
    flutter::EncodableMap res;
    res[flutter::EncodableValue("platform")] = flutter::EncodableValue("windows");
    res[flutter::EncodableValue("screenCaptureSupported")] = flutter::EncodableValue(true);
    res[flutter::EncodableValue("screenCaptureGranted")] = flutter::EncodableValue(true);
    res[flutter::EncodableValue("inputControlSupported")] = flutter::EncodableValue(true);
    res[flutter::EncodableValue("inputControlGranted")] = flutter::EncodableValue(true);
    res[flutter::EncodableValue("cameraSupported")] = flutter::EncodableValue(false);
    res[flutter::EncodableValue("cameraGranted")] = flutter::EncodableValue(false);
    res[flutter::EncodableValue("audioSupported")] = flutter::EncodableValue(true);
    res[flutter::EncodableValue("audioGranted")] = flutter::EncodableValue(true);
    res[flutter::EncodableValue("macAddresses")] = flutter::EncodableValue(mac_list);
    res[flutter::EncodableValue("displays")] = flutter::EncodableValue(BuildDisplaysEncodable(monitors));
    result->Success(flutter::EncodableValue(res));
    return;
  }

  if (method == "getDisplays") {
    const auto monitors = EnumerateMonitors();
    result->Success(flutter::EncodableValue(BuildDisplaysEncodable(monitors)));
    return;
  }

  if (method == "captureScreen") {
    auto& gdip = GetGdiPlus();
    if (!gdip.initialized()) {
      result->Success(flutter::EncodableValue());
      return;
    }
    const int display_idx = GetIntArg(args, "displayIndex", 0);
    const int raw_max_width = GetIntArg(args, "maxWidth", 0);
    const int max_width = (raw_max_width <= 0) ? 0 : max(320, raw_max_width);
    const int quality = std::clamp(GetIntArg(args, "quality", 90), 25, 95);
    const bool force_keyframe = GetBoolArg(args, "forceKeyframe", false);

    const auto monitors = EnumerateMonitors();
    const auto& mon = (display_idx >= 0 && static_cast<size_t>(display_idx) < monitors.size())
                          ? monitors[static_cast<size_t>(display_idx)]
                          : monitors[0];

    const int src_w = max<int>(1, mon.rect.right - mon.rect.left);
    const int src_h = max<int>(1, mon.rect.bottom - mon.rect.top);
    int dst_w = src_w;
    int dst_h = src_h;
    if (max_width > 0 && src_w > max_width) {
      dst_w = max_width;
      dst_h = max(1, static_cast<int>((static_cast<int64_t>(src_h) * dst_w) / src_w));
    }

    HDC screen_dc = ::GetDC(nullptr);
    if (!screen_dc) {
      result->Success(flutter::EncodableValue());
      return;
    }
    HDC mem_dc = ::CreateCompatibleDC(screen_dc);

    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = dst_w;
    bmi.bmiHeader.biHeight = -dst_h;  // top-down
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    void* bits = nullptr;
    HBITMAP dib = ::CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!dib || !bits) {
      if (dib) ::DeleteObject(dib);
      ::DeleteDC(mem_dc);
      ::ReleaseDC(nullptr, screen_dc);
      result->Success(flutter::EncodableValue());
      return;
    }

    HGDIOBJ old_obj = ::SelectObject(mem_dc, dib);
    if (dst_w == src_w && dst_h == src_h) {
      ::BitBlt(mem_dc, 0, 0, dst_w, dst_h, screen_dc, mon.rect.left, mon.rect.top, SRCCOPY | CAPTUREBLT);
    } else {
      ::SetStretchBltMode(mem_dc, HALFTONE);
      ::SetBrushOrgEx(mem_dc, 0, 0, nullptr);
      ::StretchBlt(mem_dc, 0, 0, dst_w, dst_h, screen_dc, mon.rect.left, mon.rect.top, src_w, src_h, SRCCOPY | CAPTUREBLT);
    }

    // Draw cursor onto captured frame
    CURSORINFO ci{};
    ci.cbSize = sizeof(CURSORINFO);
    if (::GetCursorInfo(&ci) && (ci.flags & CURSOR_SHOWING) != 0) {
      const int rel_x = ci.ptScreenPos.x - mon.rect.left;
      const int rel_y = ci.ptScreenPos.y - mon.rect.top;
      if (rel_x >= 0 && rel_x < src_w && rel_y >= 0 && rel_y < src_h) {
        const int cur_x = static_cast<int>((static_cast<int64_t>(rel_x) * dst_w) / src_w);
        const int cur_y = static_cast<int>((static_cast<int64_t>(rel_y) * dst_h) / src_h);
        ::DrawIconEx(mem_dc, cur_x, cur_y, ci.hCursor, 0, 0, 0, nullptr, DI_NORMAL);
      }
    }

    const size_t total_bytes = static_cast<size_t>(dst_w) * static_cast<size_t>(dst_h) * 4;
    const uint64_t frame_hash = ComputeSampledHash(static_cast<const uint8_t*>(bits), total_bytes, dst_w, dst_h);
    if (!force_keyframe && frame_hash == LastFrameHashStorage(false, 0)) {
      ::SelectObject(mem_dc, old_obj);
      ::DeleteObject(dib);
      ::DeleteDC(mem_dc);
      ::ReleaseDC(nullptr, screen_dc);

      flutter::EncodableMap unchanged_res;
      unchanged_res[flutter::EncodableValue("unchanged")] = flutter::EncodableValue(true);
      unchanged_res[flutter::EncodableValue("width")] = flutter::EncodableValue(dst_w);
      unchanged_res[flutter::EncodableValue("height")] = flutter::EncodableValue(dst_h);
      result->Success(flutter::EncodableValue(unchanged_res));
      return;
    }
    LastFrameHashStorage(true, frame_hash);

    std::vector<uint8_t> jpeg_bytes;
    IStream* stream = nullptr;
    if (SUCCEEDED(::CreateStreamOnHGlobal(nullptr, TRUE, &stream)) && stream) {
      Gdiplus::Bitmap bmp(dst_w, dst_h, dst_w * 4, PixelFormat32bppRGB, static_cast<BYTE*>(bits));
      ULONG q_val = static_cast<ULONG>(quality);
      Gdiplus::EncoderParameters params{};
      params.Count = 1;
      params.Parameter[0].Guid = Gdiplus::EncoderQuality;
      params.Parameter[0].Type = Gdiplus::EncoderParameterValueTypeLong;
      params.Parameter[0].NumberOfValues = 1;
      params.Parameter[0].Value = &q_val;

      if (bmp.Save(stream, &gdip.jpeg_clsid(), &params) == Gdiplus::Ok) {
        HGLOBAL hglob = nullptr;
        if (SUCCEEDED(::GetHGlobalFromStream(stream, &hglob)) && hglob) {
          STATSTG stat{};
          if (SUCCEEDED(stream->Stat(&stat, STATFLAG_NONAME))) {
            const size_t sz = static_cast<size_t>(stat.cbSize.QuadPart);
            const void* locked = ::GlobalLock(hglob);
            if (locked && sz > 0) {
              const auto* byte_ptr = static_cast<const uint8_t*>(locked);
              jpeg_bytes.assign(byte_ptr, byte_ptr + sz);
              ::GlobalUnlock(hglob);
            }
          }
        }
      }
      stream->Release();
    }

    ::SelectObject(mem_dc, old_obj);
    ::DeleteObject(dib);
    ::DeleteDC(mem_dc);
    ::ReleaseDC(nullptr, screen_dc);

    flutter::EncodableMap res;
    res[flutter::EncodableValue("unchanged")] = flutter::EncodableValue(false);
    res[flutter::EncodableValue("width")] = flutter::EncodableValue(dst_w);
    res[flutter::EncodableValue("height")] = flutter::EncodableValue(dst_h);
    res[flutter::EncodableValue("jpegBytes")] = flutter::EncodableValue(jpeg_bytes);
    result->Success(flutter::EncodableValue(res));
    return;
  }

  if (method == "injectMouse") {
    const std::string action = GetStringArg(args, "action");
    const double norm_x = std::clamp(GetDoubleArg(args, "normX", 0.0), 0.0, 1.0);
    const double norm_y = std::clamp(GetDoubleArg(args, "normY", 0.0), 0.0, 1.0);
    const int display_idx = GetIntArg(args, "displayIndex", 0);
    const std::string button = GetStringArg(args, "button");
    const double delta_y = GetDoubleArg(args, "deltaY", 0.0);

    const auto monitors = EnumerateMonitors();
    const auto& mon = (display_idx >= 0 && static_cast<size_t>(display_idx) < monitors.size())
                          ? monitors[static_cast<size_t>(display_idx)]
                          : monitors[0];

    const double px = mon.rect.left + norm_x * max<int>(1, (mon.rect.right - mon.rect.left) - 1);
    const double py = mon.rect.top + norm_y * max<int>(1, (mon.rect.bottom - mon.rect.top) - 1);

    const int vx = ::GetSystemMetrics(SM_XVIRTUALSCREEN);
    const int vy = ::GetSystemMetrics(SM_YVIRTUALSCREEN);
    const int vw = max(1, ::GetSystemMetrics(SM_CXVIRTUALSCREEN) - 1);
    const int vh = max(1, ::GetSystemMetrics(SM_CYVIRTUALSCREEN) - 1);

    const LONG abs_x = static_cast<LONG>(((px - vx) * 65535.0) / vw);
    const LONG abs_y = static_cast<LONG>(((py - vy) * 65535.0) / vh);

    std::vector<INPUT> inputs;
    auto push_mouse = [&](DWORD flags, DWORD mouse_data = 0) {
      INPUT inp{};
      inp.type = INPUT_MOUSE;
      inp.mi.dx = abs_x;
      inp.mi.dy = abs_y;
      inp.mi.mouseData = mouse_data;
      inp.mi.dwFlags = flags | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
      inputs.push_back(inp);
    };

    push_mouse(MOUSEEVENTF_MOVE);
    DWORD down_flag = MOUSEEVENTF_LEFTDOWN;
    DWORD up_flag = MOUSEEVENTF_LEFTUP;
    if (button == "right") {
      down_flag = MOUSEEVENTF_RIGHTDOWN;
      up_flag = MOUSEEVENTF_RIGHTUP;
    } else if (button == "middle") {
      down_flag = MOUSEEVENTF_MIDDLEDOWN;
      up_flag = MOUSEEVENTF_MIDDLEUP;
    }

    if (action == "down") {
      push_mouse(down_flag);
    } else if (action == "up") {
      push_mouse(up_flag);
    } else if (action == "click") {
      push_mouse(down_flag);
      push_mouse(up_flag);
    } else if (action == "scroll") {
      const int wheel_delta = static_cast<int>(delta_y * 1.2);
      push_mouse(MOUSEEVENTF_WHEEL, static_cast<DWORD>(wheel_delta));
    }

    if (!inputs.empty()) {
      ::SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
    }
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "injectKey") {
    const std::string key = GetStringArg(args, "key");
    const bool down = GetBoolArg(args, "down", true);
    const WORD vk = MapKeyToVk(key);
    if (vk != 0) {
      SendKeyTap(vk, down);
    } else if (down && !key.empty()) {
      int wlen = ::MultiByteToWideChar(CP_UTF8, 0, key.c_str(), -1, nullptr, 0);
      if (wlen > 1) {
        std::wstring wstr(static_cast<size_t>(wlen), L'\0');
        ::MultiByteToWideChar(CP_UTF8, 0, key.c_str(), -1, wstr.data(), wlen);
        for (size_t i = 0; i + 1 < wstr.size(); ++i) {
          INPUT down_in{};
          down_in.type = INPUT_KEYBOARD;
          down_in.ki.wScan = wstr[i];
          down_in.ki.dwFlags = KEYEVENTF_UNICODE;
          INPUT up_in = down_in;
          up_in.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
          INPUT pair[2] = {down_in, up_in};
          ::SendInput(2, pair, sizeof(INPUT));
        }
      }
    }
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "injectText") {
    const std::string text = GetStringArg(args, "text");
    if (!text.empty()) {
      int wlen = ::MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, nullptr, 0);
      if (wlen > 1) {
        std::wstring wstr(static_cast<size_t>(wlen), L'\0');
        ::MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, wstr.data(), wlen);
        std::vector<INPUT> inputs;
        for (size_t i = 0; i + 1 < wstr.size(); ++i) {
          INPUT down_in{};
          down_in.type = INPUT_KEYBOARD;
          down_in.ki.wScan = wstr[i];
          down_in.ki.dwFlags = KEYEVENTF_UNICODE;
          INPUT up_in = down_in;
          up_in.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
          inputs.push_back(down_in);
          inputs.push_back(up_in);
        }
        if (!inputs.empty()) {
          ::SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
        }
      }
    }
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "performSystemAction") {
    const std::string action = GetStringArg(args, "action");
    if (action == "winKey") {
      SendKeyCombo({VK_LWIN});
    } else if (action == "altTab") {
      SendKeyCombo({VK_MENU, VK_TAB});
    } else if (action == "showDesktop") {
      SendKeyCombo({VK_LWIN, 'D'});
    } else if (action == "taskManager") {
      SendKeyCombo({VK_CONTROL, VK_SHIFT, VK_ESCAPE});
    } else if (action == "lockScreen") {
      ::LockWorkStation();
    }
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "startAudioStream") {
    result->Success(flutter::EncodableValue(GetAudioEngine().Start()));
    return;
  }

  if (method == "readAudioChunk") {
    auto pcm = GetAudioEngine().PopCaptured();
    if (pcm.empty()) {
      result->Success(flutter::EncodableValue());
    } else {
      result->Success(flutter::EncodableValue(pcm));
    }
    return;
  }

  if (method == "playAudioChunk") {
    const auto* val = LookupMapValue(args, "pcmBytes");
    if (val) {
      if (const auto* bytes = std::get_if<std::vector<uint8_t>>(val)) {
        GetAudioEngine().PlayChunk(*bytes);
      }
    }
    result->Success(flutter::EncodableValue());
    return;
  }

  if (method == "stopAudioStream") {
    GetAudioEngine().Stop();
    result->Success(flutter::EncodableValue());
    return;
  }

  result->Success(flutter::EncodableValue());
}
