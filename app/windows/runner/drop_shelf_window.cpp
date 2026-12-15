#include "drop_shelf_window.h"

#include <shellapi.h>
#include <shlobj.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <filesystem>
#include <memory>

using std::max;
using std::min;
#include <gdiplus.h>

namespace linksend {

namespace {
constexpr wchar_t kShelfClassName[] = L"LinkSendDropShelfWindowClass";
constexpr int kCollapsedWidthDip = 8;
constexpr int kCollapsedHeightDip = 88;
constexpr int kExpandedWidthDip = 156;
constexpr int kSlotHeightDip = 52;
constexpr int kSlotPaddingDip = 8;

std::atomic<uint64_t> g_drop_png_seq{0};

CLIPFORMAT GetUrlClipboardFormat() {
  static const CLIPFORMAT cf = static_cast<CLIPFORMAT>(
      ::RegisterClipboardFormatW(L"UniformResourceLocatorW"));
  return cf;
}

void AddRoundedRectPath(Gdiplus::GraphicsPath& path,
                        Gdiplus::RectF rect,
                        float radius) {
  const float max_r = (std::min)(rect.Width, rect.Height) * 0.5f;
  const float r = (std::min)(radius, max_r);
  const float d = r * 2.0f;
  if (d <= 0.0f) {
    path.AddRectangle(rect);
    return;
  }
  path.AddArc(rect.X, rect.Y, d, d, 180.0f, 90.0f);
  path.AddArc(rect.X + rect.Width - d, rect.Y, d, d, 270.0f, 90.0f);
  path.AddArc(rect.X + rect.Width - d, rect.Y + rect.Height - d, d, d, 0.0f,
              90.0f);
  path.AddArc(rect.X, rect.Y + rect.Height - d, d, d, 90.0f, 90.0f);
  path.CloseFigure();
}

bool GetEncoderClsid(const WCHAR* format, CLSID* clsid) {
  UINT num = 0;
  UINT size = 0;
  Gdiplus::GetImageEncodersSize(&num, &size);
  if (size == 0) return false;
  std::vector<BYTE> buf(size);
  auto* info = reinterpret_cast<Gdiplus::ImageCodecInfo*>(buf.data());
  if (Gdiplus::GetImageEncoders(num, size, info) != Gdiplus::Ok) {
    return false;
  }
  for (UINT i = 0; i < num; ++i) {
    if (wcscmp(info[i].MimeType, format) == 0) {
      *clsid = info[i].Clsid;
      return true;
    }
  }
  return false;
}

ShelfDeviceItem MakeQuickShareSlot() {
  return ShelfDeviceItem{
      "__quick_share__",
      "\xE6\x89\xAB\xE7\xA0\x81\xE5\xBF\xAB\xE4\xBC\xA0",  // "扫码快传" UTF-8
      "quick_share",
      true,
      -1.0,
  };
}

}  // namespace

DropShelfWindow::DropShelfWindow(ShelfDropCallback on_drop)
    : on_drop_(std::move(on_drop)) {
  devices_.push_back(MakeQuickShareSlot());
}

DropShelfWindow::~DropShelfWindow() {
  Destroy();
}

bool DropShelfWindow::Create(HINSTANCE instance) {
  if (hwnd_) return true;
  instance_ = instance;

  Gdiplus::GdiplusStartupInput gdiplus_input;
  if (Gdiplus::GdiplusStartup(&gdiplus_token_, &gdiplus_input, nullptr) !=
      Gdiplus::Ok) {
    gdiplus_token_ = 0;
  }

  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = DropShelfWindow::WndProc;
  wc.hInstance = instance_;
  wc.hCursor = ::LoadCursor(nullptr, IDC_ARROW);
  wc.lpszClassName = kShelfClassName;
  ::RegisterClassExW(&wc);

  const DWORD ex_style = WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED |
                         WS_EX_NOACTIVATE;
  hwnd_ = ::CreateWindowExW(ex_style, kShelfClassName, L"LinkSendShelf",
                            WS_POPUP, 0, 0, 10, 88, nullptr, nullptr, instance_,
                            this);
  if (!hwnd_) return false;

  const HRESULT ole_hr = ::OleInitialize(nullptr);
  if (SUCCEEDED(ole_hr)) {
    ole_initialized_ = true;
    if (SUCCEEDED(::RegisterDragDrop(hwnd_, this))) {
      drag_drop_registered_ = true;
    }
  }

  RepositionWindow();
  RenderLayered();
  return true;
}

void DropShelfWindow::Destroy() {
  if (hwnd_) {
    if (drag_drop_registered_) {
      ::RevokeDragDrop(hwnd_);
      drag_drop_registered_ = false;
    }
    ::KillTimer(hwnd_, kTimerHoverExpand);
    ::KillTimer(hwnd_, kTimerAutoCollapse);
    ::DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  if (ole_initialized_) {
    ::OleUninitialize();
    ole_initialized_ = false;
  }
  if (gdiplus_token_) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_token_ = 0;
  }
}

void DropShelfWindow::SetEnabled(bool enabled) {
  enabled_ = enabled;
  if (!hwnd_) return;
  if (enabled_) {
    RepositionWindow();
    RenderLayered();
    ::ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  } else {
    expanded_ = false;
    hovered_slot_ = -1;
    ::ShowWindow(hwnd_, SW_HIDE);
  }
}

void DropShelfWindow::SetEdge(ShelfEdge edge) {
  if (edge_ == edge) return;
  edge_ = edge;
  RepositionWindow();
  RenderLayered();
}

void DropShelfWindow::UpdateDevices(
    const std::vector<ShelfDeviceItem>& devices) {
  // Preserve in-flight progress for matching fingerprints.
  std::vector<ShelfDeviceItem> next;
  next.reserve(devices.size() + 1);
  for (auto item : devices) {
    if (item.fingerprint == "__quick_share__") continue;
    for (const auto& existing : devices_) {
      if (existing.fingerprint == item.fingerprint && existing.progress >= 0.0) {
        item.progress = existing.progress;
        break;
      }
    }
    next.push_back(std::move(item));
    if (next.size() >= 4) break;
  }
  next.push_back(MakeQuickShareSlot());
  devices_ = std::move(next);

  if (expanded_) {
    RepositionWindow();
  }
  RenderLayered();
}

void DropShelfWindow::UpdateProgress(const std::string& fingerprint,
                                     double progress) {
  bool any_active = false;
  for (auto& d : devices_) {
    if (d.fingerprint == fingerprint) {
      d.progress = progress;
    }
    if (d.progress >= 0.0 && d.progress < 1.0) {
      any_active = true;
    }
  }
  RenderLayered();
  if (!any_active && !is_dragging_ && expanded_ && hwnd_) {
    ::SetTimer(hwnd_, kTimerAutoCollapse, 1500, nullptr);
  }
}

// IUnknown
HRESULT STDMETHODCALLTYPE DropShelfWindow::QueryInterface(REFIID riid,
                                                          void** ppv) {
  if (!ppv) return E_POINTER;
  if (riid == IID_IUnknown || riid == IID_IDropTarget) {
    *ppv = static_cast<IDropTarget*>(this);
    AddRef();
    return S_OK;
  }
  *ppv = nullptr;
  return E_NOINTERFACE;
}

ULONG STDMETHODCALLTYPE DropShelfWindow::AddRef() {
  return ::InterlockedIncrement(&ref_count_);
}

ULONG STDMETHODCALLTYPE DropShelfWindow::Release() {
  return ::InterlockedDecrement(&ref_count_);
}

// IDropTarget
HRESULT STDMETHODCALLTYPE DropShelfWindow::DragEnter(IDataObject* data_obj,
                                                     DWORD /*key_state*/,
                                                     POINTL pt,
                                                     DWORD* effect) {
  if (!effect) return E_INVALIDARG;
  if (!CanAcceptDataObject(data_obj)) {
    *effect = DROPEFFECT_NONE;
    return S_OK;
  }
  is_dragging_ = true;
  if (hwnd_) {
    ::KillTimer(hwnd_, kTimerAutoCollapse);
  }
  SetExpanded(true);
  hovered_slot_ = HitTestSlot(POINT{pt.x, pt.y});
  RenderLayered();
  *effect = DROPEFFECT_COPY;
  return S_OK;
}

HRESULT STDMETHODCALLTYPE DropShelfWindow::DragOver(DWORD /*key_state*/,
                                                    POINTL pt,
                                                    DWORD* effect) {
  if (!effect) return E_INVALIDARG;
  const int slot = HitTestSlot(POINT{pt.x, pt.y});
  if (slot != hovered_slot_) {
    hovered_slot_ = slot;
    RenderLayered();
  }
  *effect = (hovered_slot_ >= 0) ? DROPEFFECT_COPY : DROPEFFECT_NONE;
  return S_OK;
}

HRESULT STDMETHODCALLTYPE DropShelfWindow::DragLeave() {
  is_dragging_ = false;
  hovered_slot_ = -1;
  if (hwnd_) {
    ::SetTimer(hwnd_, kTimerAutoCollapse, 350, nullptr);
  }
  RenderLayered();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE DropShelfWindow::Drop(IDataObject* data_obj,
                                                DWORD /*key_state*/,
                                                POINTL pt,
                                                DWORD* effect) {
  if (!effect) return E_INVALIDARG;
  is_dragging_ = false;
  const int slot = HitTestSlot(POINT{pt.x, pt.y});
  hovered_slot_ = -1;
  *effect = DROPEFFECT_NONE;

  if (slot >= 0 && slot < static_cast<int>(devices_.size())) {
    ShelfDropPayload payload;
    payload.target_fingerprint = devices_[slot].fingerprint;
    if (ExtractPayload(data_obj, &payload)) {
      *effect = DROPEFFECT_COPY;
      if (payload.target_fingerprint != "__quick_share__") {
        devices_[slot].progress = 0.05;
      }
      if (on_drop_) {
        on_drop_(payload);
      }
    }
  }
  if (hwnd_) {
    ::SetTimer(hwnd_, kTimerAutoCollapse, 1500, nullptr);
  }
  RenderLayered();
  return S_OK;
}

LRESULT CALLBACK DropShelfWindow::WndProc(HWND hwnd,
                                          UINT msg,
                                          WPARAM wparam,
                                          LPARAM lparam) {
  DropShelfWindow* self = nullptr;
  if (msg == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    self = reinterpret_cast<DropShelfWindow*>(cs->lpCreateParams);
    if (self) {
      self->hwnd_ = hwnd;
    }
    ::SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
  } else {
    self = reinterpret_cast<DropShelfWindow*>(
        ::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }
  return self ? self->HandleMessage(msg, wparam, lparam)
              : ::DefWindowProcW(hwnd, msg, wparam, lparam);
}

LRESULT DropShelfWindow::HandleMessage(UINT msg,
                                       WPARAM wparam,
                                       LPARAM lparam) {
  switch (msg) {
    case WM_MOUSEMOVE: {
      if (!tracking_mouse_) {
        TRACKMOUSEEVENT tme = {sizeof(tme), TME_LEAVE, hwnd_, 0};
        ::TrackMouseEvent(&tme);
        tracking_mouse_ = true;
      }
      if (!expanded_) {
        ::SetTimer(hwnd_, kTimerHoverExpand, 250, nullptr);
      } else {
        ::KillTimer(hwnd_, kTimerAutoCollapse);
        POINT pt = {};
        ::GetCursorPos(&pt);
        const int slot = HitTestSlot(pt);
        if (slot != hovered_slot_) {
          hovered_slot_ = slot;
          RenderLayered();
        }
      }
      return 0;
    }
    case WM_MOUSELEAVE:
      tracking_mouse_ = false;
      hovered_slot_ = -1;
      ::KillTimer(hwnd_, kTimerHoverExpand);
      if (!is_dragging_) {
        ::SetTimer(hwnd_, kTimerAutoCollapse, 400, nullptr);
      }
      RenderLayered();
      return 0;
    case WM_TIMER:
      if (wparam == kTimerHoverExpand) {
        ::KillTimer(hwnd_, kTimerHoverExpand);
        SetExpanded(true);
      } else if (wparam == kTimerAutoCollapse) {
        ::KillTimer(hwnd_, kTimerAutoCollapse);
        if (!is_dragging_ && !tracking_mouse_) {
          for (auto& d : devices_) {
            if (d.progress >= 1.0) {
              d.progress = -1.0;
            }
          }
          SetExpanded(false);
        }
      }
      return 0;
    case WM_DISPLAYCHANGE:
    case WM_DPICHANGED:
      RepositionWindow();
      RenderLayered();
      return 0;
    case WM_NCDESTROY: {
      HWND old_hwnd = hwnd_;
      hwnd_ = nullptr;
      return ::DefWindowProcW(old_hwnd, msg, wparam, lparam);
    }
    default:
      return ::DefWindowProcW(hwnd_, msg, wparam, lparam);
  }
}

void DropShelfWindow::SetExpanded(bool expanded) {
  if (expanded_ == expanded) return;
  expanded_ = expanded;
  RepositionWindow();
  RenderLayered();
}

float DropShelfWindow::GetDpiScale() const {
  UINT dpi = hwnd_ ? ::GetDpiForWindow(hwnd_) : 96;
  if (dpi == 0) dpi = 96;
  return static_cast<float>(dpi) / 96.0f;
}

void DropShelfWindow::RepositionWindow() {
  if (!hwnd_) return;
  const float scale = GetDpiScale();
  POINT cursor = {};
  ::GetCursorPos(&cursor);
  HMONITOR mon = ::MonitorFromPoint(cursor, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO mi = {sizeof(mi)};
  ::GetMonitorInfoW(mon, &mi);
  const RECT work = mi.rcWork;

  const int slot_count =
      (std::max)(1, static_cast<int>(devices_.size()));
  const int width = static_cast<int>(
      (expanded_ ? kExpandedWidthDip : kCollapsedWidthDip) * scale);
  const int height = static_cast<int>(
      (expanded_
           ? (slot_count * kSlotHeightDip + kSlotPaddingDip * (slot_count + 1))
           : kCollapsedHeightDip) *
      scale);

  const int x = (edge_ == ShelfEdge::kRight) ? (work.right - width) : work.left;
  const int y = work.top + ((work.bottom - work.top) - height) / 2;
  ::SetWindowPos(hwnd_, HWND_TOPMOST, x, y, width, height,
                 SWP_NOACTIVATE | SWP_NOOWNERZORDER);
}

int DropShelfWindow::HitTestSlot(POINT screen_pt) const {
  if (!expanded_ || !hwnd_ || devices_.empty()) return -1;
  RECT rc = {};
  ::GetWindowRect(hwnd_, &rc);
  if (!::PtInRect(&rc, screen_pt)) return -1;
  const float scale = GetDpiScale();
  const int rel_y = screen_pt.y - rc.top;
  const int pad_px = static_cast<int>(kSlotPaddingDip * scale);
  const int step = static_cast<int>((kSlotHeightDip + kSlotPaddingDip) * scale);
  if (rel_y < pad_px) return -1;
  const int idx = (rel_y - pad_px) / (std::max)(1, step);
  if (idx < 0 || idx >= static_cast<int>(devices_.size())) return -1;
  return idx;
}

void DropShelfWindow::RenderLayered() {
  if (!hwnd_ || !enabled_ || !gdiplus_token_) return;
  RECT rc = {};
  ::GetWindowRect(hwnd_, &rc);
  const int w = rc.right - rc.left;
  const int h = rc.bottom - rc.top;
  if (w <= 0 || h <= 0) return;

  HDC screen_dc = ::GetDC(nullptr);
  HDC mem_dc = ::CreateCompatibleDC(screen_dc);

  BITMAPINFO bmi = {};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = w;
  bmi.bmiHeader.biHeight = -h;
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  void* bits = nullptr;
  HBITMAP bmp =
      ::CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!bmp) {
    ::DeleteDC(mem_dc);
    ::ReleaseDC(nullptr, screen_dc);
    return;
  }
  HGDIOBJ old_bmp = ::SelectObject(mem_dc, bmp);

  {
    Gdiplus::Bitmap canvas(w, h, w * 4, PixelFormat32bppPARGB,
                           static_cast<BYTE*>(bits));
    Gdiplus::Graphics g(&canvas);
    g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAlias);
    g.Clear(Gdiplus::Color(0, 0, 0, 0));

    const float scale = GetDpiScale();
    if (!expanded_) {
      Gdiplus::GraphicsPath pill;
      AddRoundedRectPath(pill, Gdiplus::RectF(1, 1, w - 2.0f, h - 2.0f),
                         4.0f * scale);
      Gdiplus::SolidBrush fill(Gdiplus::Color(185, 37, 99, 235));
      g.FillPath(&fill, &pill);
    } else {
      Gdiplus::GraphicsPath bg;
      AddRoundedRectPath(bg, Gdiplus::RectF(1, 1, w - 2.0f, h - 2.0f),
                         12.0f * scale);
      Gdiplus::SolidBrush bg_brush(Gdiplus::Color(238, 24, 24, 27));
      Gdiplus::Pen border_pen(Gdiplus::Color(90, 255, 255, 255), 1.0f);
      g.FillPath(&bg_brush, &bg);
      g.DrawPath(&border_pen, &bg);

      Gdiplus::FontFamily yahei(L"Microsoft YaHei UI");
      const Gdiplus::FontFamily* family =
          yahei.IsAvailable() ? &yahei : Gdiplus::FontFamily::GenericSansSerif();
      Gdiplus::Font font(family, 11.5f * scale, Gdiplus::FontStyleRegular,
                         Gdiplus::UnitPixel);
      Gdiplus::StringFormat fmt;
      fmt.SetAlignment(Gdiplus::StringAlignmentNear);
      fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
      fmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
      fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);

      for (size_t i = 0; i < devices_.size(); ++i) {
        const auto& dev = devices_[i];
        const float pad = kSlotPaddingDip * scale;
        const float sh = kSlotHeightDip * scale;
        const float y = pad + static_cast<float>(i) * (sh + pad);
        Gdiplus::RectF card(pad, y, w - pad * 2.0f, sh);

        Gdiplus::GraphicsPath card_path;
        AddRoundedRectPath(card_path, card, 8.0f * scale);
        const bool hot = (static_cast<int>(i) == hovered_slot_);
        const bool is_quick = (dev.fingerprint == "__quick_share__");
        Gdiplus::Color card_color =
            hot ? Gdiplus::Color(235, 37, 99, 235)
                : (is_quick ? Gdiplus::Color(215, 30, 58, 138)
                            : Gdiplus::Color(210, 39, 39, 42));
        Gdiplus::SolidBrush card_brush(card_color);
        g.FillPath(&card_brush, &card_path);

        // Online status dot
        Gdiplus::Color dot_color =
            is_quick
                ? Gdiplus::Color(255, 56, 189, 248)
                : (dev.online ? Gdiplus::Color(255, 34, 197, 94)
                              : Gdiplus::Color(255, 113, 113, 122));
        Gdiplus::SolidBrush dot_brush(dot_color);
        g.FillEllipse(&dot_brush, card.X + 10.0f * scale,
                      card.Y + (sh - 8.0f * scale) / 2.0f, 8.0f * scale,
                      8.0f * scale);

        // Device label
        Gdiplus::SolidBrush text_brush(Gdiplus::Color(255, 250, 250, 250));
        Gdiplus::RectF text_rc(card.X + 24.0f * scale, card.Y,
                               card.Width - 30.0f * scale, sh);
        std::wstring label = Utf8ToWide(dev.alias);
        g.DrawString(label.c_str(), -1, &font, text_rc, &fmt, &text_brush);

        // Sending progress bar
        if (dev.progress >= 0.0 && dev.progress <= 1.0) {
          const float track_w = card.Width - 16.0f * scale;
          const float bar_w = track_w * static_cast<float>(dev.progress);
          Gdiplus::SolidBrush track_brush(Gdiplus::Color(90, 255, 255, 255));
          g.FillRectangle(&track_brush, card.X + 8.0f * scale,
                          card.Y + sh - 5.0f * scale, track_w, 3.0f * scale);
          Gdiplus::SolidBrush bar_brush(Gdiplus::Color(255, 56, 189, 248));
          g.FillRectangle(&bar_brush, card.X + 8.0f * scale,
                          card.Y + sh - 5.0f * scale, bar_w, 3.0f * scale);
        }
      }
    }
  }

  POINT src_pt = {0, 0};
  POINT dst_pt = {rc.left, rc.top};
  SIZE sz = {w, h};
  BLENDFUNCTION bf = {AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
  ::UpdateLayeredWindow(hwnd_, screen_dc, &dst_pt, &sz, mem_dc, &src_pt, 0, &bf,
                        ULW_ALPHA);

  ::SelectObject(mem_dc, old_bmp);
  ::DeleteObject(bmp);
  ::DeleteDC(mem_dc);
  ::ReleaseDC(nullptr, screen_dc);
}

bool DropShelfWindow::CanAcceptDataObject(IDataObject* data_obj) const {
  if (!data_obj) return false;
  FORMATETC fmt_drop = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  if (data_obj->QueryGetData(&fmt_drop) == S_OK) return true;
  FORMATETC fmt_url = {GetUrlClipboardFormat(), nullptr, DVASPECT_CONTENT, -1,
                       TYMED_HGLOBAL};
  if (fmt_url.cfFormat != 0 && data_obj->QueryGetData(&fmt_url) == S_OK) {
    return true;
  }
  FORMATETC fmt_text = {CF_UNICODETEXT, nullptr, DVASPECT_CONTENT, -1,
                        TYMED_HGLOBAL};
  if (data_obj->QueryGetData(&fmt_text) == S_OK) return true;
  FORMATETC fmt_dib = {CF_DIB, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  if (data_obj->QueryGetData(&fmt_dib) == S_OK) return true;
  return false;
}

bool DropShelfWindow::ExtractPayload(IDataObject* data_obj,
                                     ShelfDropPayload* out_payload) const {
  if (!data_obj || !out_payload) return false;

  // 1. Prefer CF_HDROP local files and directories
  FORMATETC fmt_drop = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM med = {};
  if (SUCCEEDED(data_obj->GetData(&fmt_drop, &med))) {
    auto hdrop = reinterpret_cast<HDROP>(med.hGlobal);
    const UINT count = ::DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < count; ++i) {
      const UINT len = ::DragQueryFileW(hdrop, i, nullptr, 0);
      if (len > 0) {
        std::wstring path(len + 1, L'\0');
        ::DragQueryFileW(hdrop, i, path.data(), len + 1);
        path.resize(len);
        out_payload->file_paths.push_back(WideToUtf8(path));
      }
    }
    ::ReleaseStgMedium(&med);
    if (!out_payload->file_paths.empty()) return true;
  }

  // 2. CF_DIB bitmap (screenshots / dragged canvas)
  FORMATETC fmt_dib = {CF_DIB, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  med = {};
  if (SUCCEEDED(data_obj->GetData(&fmt_dib, &med))) {
    std::string png_path = SaveDibToTempPng(med.hGlobal);
    ::ReleaseStgMedium(&med);
    if (!png_path.empty()) {
      out_payload->file_paths.push_back(std::move(png_path));
      return true;
    }
  }

  // 3. Browser URL (UniformResourceLocatorW)
  const CLIPFORMAT cf_url = GetUrlClipboardFormat();
  if (cf_url != 0) {
    FORMATETC fmt_url = {cf_url, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    med = {};
    if (SUCCEEDED(data_obj->GetData(&fmt_url, &med))) {
      auto* ptr = static_cast<const wchar_t*>(::GlobalLock(med.hGlobal));
      if (ptr) {
        out_payload->url_or_text = WideToUtf8(std::wstring(ptr));
        ::GlobalUnlock(med.hGlobal);
      }
      ::ReleaseStgMedium(&med);
      if (!out_payload->url_or_text.empty()) return true;
    }
  }

  // 4. Plain text or URL (CF_UNICODETEXT)
  FORMATETC fmt_text = {CF_UNICODETEXT, nullptr, DVASPECT_CONTENT, -1,
                        TYMED_HGLOBAL};
  med = {};
  if (SUCCEEDED(data_obj->GetData(&fmt_text, &med))) {
    auto* ptr = static_cast<const wchar_t*>(::GlobalLock(med.hGlobal));
    if (ptr) {
      out_payload->url_or_text = WideToUtf8(std::wstring(ptr));
      ::GlobalUnlock(med.hGlobal);
    }
    ::ReleaseStgMedium(&med);
    if (!out_payload->url_or_text.empty()) return true;
  }
  return false;
}

std::string DropShelfWindow::SaveDibToTempPng(HGLOBAL dib_handle) const {
  if (!dib_handle) return "";
  auto* bmi = static_cast<BITMAPINFO*>(::GlobalLock(dib_handle));
  if (!bmi) return "";

  size_t color_table_bytes = 0;
  if (bmi->bmiHeader.biClrUsed > 0) {
    color_table_bytes =
        static_cast<size_t>(bmi->bmiHeader.biClrUsed) * sizeof(RGBQUAD);
  } else if (bmi->bmiHeader.biBitCount <= 8) {
    color_table_bytes = (size_t{1} << bmi->bmiHeader.biBitCount) * sizeof(RGBQUAD);
  } else if (bmi->bmiHeader.biCompression == BI_BITFIELDS &&
             bmi->bmiHeader.biSize == sizeof(BITMAPINFOHEADER)) {
    color_table_bytes = 3 * sizeof(DWORD);
  }

  void* bits = reinterpret_cast<BYTE*>(bmi) + bmi->bmiHeader.biSize +
               color_table_bytes;
  auto bmp = std::unique_ptr<Gdiplus::Bitmap>(
      Gdiplus::Bitmap::FromBITMAPINFO(bmi, bits));
  ::GlobalUnlock(dib_handle);
  if (!bmp || bmp->GetLastStatus() != Gdiplus::Ok) return "";

  CLSID png_clsid = {};
  if (!GetEncoderClsid(L"image/png", &png_clsid)) return "";

  wchar_t temp_dir[MAX_PATH] = {};
  ::GetTempPathW(MAX_PATH, temp_dir);
  std::filesystem::path drop_dir = std::filesystem::path(temp_dir) / L"LinkSendDrop";
  std::error_code ec;
  std::filesystem::create_directories(drop_dir, ec);

  const uint64_t seq = ++g_drop_png_seq;
  std::filesystem::path out_path =
      drop_dir / (L"linksend_drop_" + std::to_wstring(::GetTickCount64()) +
                  L"_" + std::to_wstring(seq) + L".png");
  if (bmp->Save(out_path.c_str(), &png_clsid, nullptr) != Gdiplus::Ok) {
    return "";
  }
  return WideToUtf8(out_path.wstring());
}

std::string DropShelfWindow::WideToUtf8(const std::wstring& wstr) {
  if (wstr.empty()) return {};
  const int len = ::WideCharToMultiByte(
      CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()), nullptr, 0,
      nullptr, nullptr);
  if (len <= 0) return {};
  std::string out(len, '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()),
                        out.data(), len, nullptr, nullptr);
  return out;
}

std::wstring DropShelfWindow::Utf8ToWide(const std::string& str) {
  if (str.empty()) return {};
  const int len = ::MultiByteToWideChar(
      CP_UTF8, 0, str.data(), static_cast<int>(str.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(len, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, str.data(), static_cast<int>(str.size()),
                        out.data(), len);
  return out;
}

}  // namespace linksend
