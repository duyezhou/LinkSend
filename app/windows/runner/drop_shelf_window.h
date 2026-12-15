#pragma once

#include <windows.h>
#include <ole2.h>

#include <functional>
#include <string>
#include <vector>

namespace linksend {

struct ShelfDeviceItem {
  std::string fingerprint;
  std::string alias;
  std::string device_type;  // "mobile", "tablet", "desktop", "quick_share"
  bool online = false;
  double progress = -1.0;   // < 0: idle, 0.0~1.0: sending
};

enum class ShelfEdge {
  kRight = 0,
  kLeft = 1,
};

struct ShelfDropPayload {
  std::string target_fingerprint;  // "__quick_share__" for quick share slot
  std::vector<std::string> file_paths;
  std::string url_or_text;
};

using ShelfDropCallback = std::function<void(const ShelfDropPayload&)>;

class DropShelfWindow : public IDropTarget {
 public:
  explicit DropShelfWindow(ShelfDropCallback on_drop);
  ~DropShelfWindow();

  DropShelfWindow(const DropShelfWindow&) = delete;
  DropShelfWindow& operator=(const DropShelfWindow&) = delete;

  bool Create(HINSTANCE instance);
  void Destroy();

  void SetEnabled(bool enabled);
  void SetEdge(ShelfEdge edge);
  void UpdateDevices(const std::vector<ShelfDeviceItem>& devices);
  void UpdateProgress(const std::string& fingerprint, double progress);

  // IUnknown
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  // IDropTarget
  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data_obj,
                                      DWORD key_state,
                                      POINTL pt,
                                      DWORD* effect) override;
  HRESULT STDMETHODCALLTYPE DragOver(DWORD key_state,
                                     POINTL pt,
                                     DWORD* effect) override;
  HRESULT STDMETHODCALLTYPE DragLeave() override;
  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data_obj,
                                 DWORD key_state,
                                 POINTL pt,
                                 DWORD* effect) override;

 private:
  static LRESULT CALLBACK WndProc(HWND hwnd,
                                  UINT msg,
                                  WPARAM wparam,
                                  LPARAM lparam);
  LRESULT HandleMessage(UINT msg, WPARAM wparam, LPARAM lparam);

  void SetExpanded(bool expanded);
  void RepositionWindow();
  void RenderLayered();
  int HitTestSlot(POINT screen_pt) const;
  bool CanAcceptDataObject(IDataObject* data_obj) const;
  bool ExtractPayload(IDataObject* data_obj,
                      ShelfDropPayload* out_payload) const;
  std::string SaveDibToTempPng(HGLOBAL dib_handle) const;
  float GetDpiScale() const;
  static std::string WideToUtf8(const std::wstring& wstr);
  static std::wstring Utf8ToWide(const std::string& str);

  static constexpr UINT_PTR kTimerHoverExpand = 1001;
  static constexpr UINT_PTR kTimerAutoCollapse = 1002;

  LONG ref_count_ = 1;
  HWND hwnd_ = nullptr;
  HINSTANCE instance_ = nullptr;
  ULONG_PTR gdiplus_token_ = 0;
  bool ole_initialized_ = false;
  bool drag_drop_registered_ = false;

  bool enabled_ = false;
  bool expanded_ = false;
  bool is_dragging_ = false;
  bool tracking_mouse_ = false;
  ShelfEdge edge_ = ShelfEdge::kRight;
  int hovered_slot_ = -1;

  std::vector<ShelfDeviceItem> devices_;
  ShelfDropCallback on_drop_;
};

}  // namespace linksend
