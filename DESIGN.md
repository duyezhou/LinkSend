---
name: LinkSend Design System
version: "2.5.0"
platforms:
  - windows-x64 (Flutter)
  - android-arm64 (Flutter)
  - web-remote-portal (HTML/CSS)
tokens:
  color_schemes:
    dark_obsidian:
      primary: "#2DD4BF"
      onPrimary: "#042F2E"
      primaryContainer: "#134E4A"
      onPrimaryContainer: "#CCFBF1"
      secondary: "#38BDF8"
      onSecondary: "#082F49"
      secondaryContainer: "#172538"
      onSecondaryContainer: "#BAE6FD"
      surface: "#0B0F17"
      surfaceContainerLowest: "#070A10"
      surfaceContainerLow: "#101622"
      surfaceContainer: "#151D2C"
      surfaceContainerHigh: "#1B2538"
      surfaceContainerHighest: "#222F46"
      onSurface: "#E5EDF5"
      onSurfaceVariant: "#94A3B8"
      outline: "#475569"
      outlineVariant: "#1E293B"
      onlineDot: "#10B981"
      onlineText: "#10B981"
      sentBubbleGradient: ["#134E4A", "#0F3A4A"]
      sentBubbleSecondaryText: "#CCFBF1 @ 82%"
      receivedBubble: "#161F30"
      glassFill: "#131B2B @ 78%"
      glassFillStrong: "#111827 @ 88%"
      border: "#FFFFFF @ 11%"
      specularHighlight: "#FFFFFF @ 14%"
    light_frosted_porcelain:
      primary: "#0F766E"
      onPrimary: "#FFFFFF"
      primaryContainer: "#CCFBF1"
      onPrimaryContainer: "#115E59"
      secondary: "#0284C7"
      onSecondary: "#FFFFFF"
      secondaryContainer: "#E0F2FE"
      onSecondaryContainer: "#0C4A6E"
      surface: "#EFF4F9"
      surfaceContainerLowest: "#FFFFFF"
      surfaceContainerLow: "#F7FAFC"
      surfaceContainer: "#EDF2F7"
      surfaceContainerHigh: "#E5ECF4"
      surfaceContainerHighest: "#DCE5EF"
      onSurface: "#0F172A"
      onSurfaceVariant: "#475569"
      outline: "#94A3B8"
      outlineVariant: "#CBD5E1"
      onlineDot: "#10B981"
      onlineText: "#047857"
      sentBubbleGradient: ["#CCFBF1", "#D8F3F8"]
      sentBubbleSecondaryText: "#115E59 @ 72%"
      receivedBubble: "#FFFFFF"
      glassFill: "#FFFFFF @ 80%"
      glassFillStrong: "#FFFFFF @ 92%"
      border: "#CBD5E1 @ 75%"
      specularHighlight: "#FFFFFF @ 90%"
  derivation_rules:
    oled: "Inherits dark_obsidian with surface=#000000, glassFill=#080B10@84%, glassFillStrong=#05070B@94%, receivedBubble=#0E131D."
    custom_and_system: "LinkSendGlassColors.fromColorScheme(scheme) derives canvas, accent, accentSecondary, ambientGlow, and sentBubbleBorder dynamically."
  radii:
    button: 12
    input_popup_snackbar: 14
    card_glass_surface: 16
    dialog: 20
    sheet_top: 24
    pill: 999
  typography:
    body_min_px: 13
    secondary_label_min_px: 12
    badge_numeric_min_px: 11
    tabular_figures: true
    fonts:
      windows_zh_cn: "Microsoft YaHei UI"
      windows_default: "Segoe UI Variable Display"
      linux_zh_cn: "Noto Sans CJK SC"
      android: "System default sans"
  motion:
    policy: "Finite, event-driven only; zero idle looping tickers; honor MediaQuery.disableAnimationsOf(context)."
    curves:
      snappy: "Cubic(0.16, 1.0, 0.3, 1.0)"
      springOut: "Cubic(0.34, 1.15, 0.64, 1.0)"
      fluidLayout: "Cubic(0.22, 1.0, 0.36, 1.0)"
      switchOut: "Curves.easeOut"
    durations_ms:
      fast: 160
      medium: 200
      layout: 300
  accessibility:
    wcag_aa_body_contrast: ">= 4.5:1"
    wcag_aa_large_or_ui_contrast: ">= 3.0:1"
    mobile_min_touch_target_dp: 48
    desktop_compact_min_target_dp: 32
    focus_ring: "2px theme.colorScheme.primary"
---

# LinkSend 设计系统规范（单一真源）

本文档约束 LinkSend 全部端（Windows 桌面端、Android 移动端、远程控制页、文件管理器、终端页及免安装网页远控门户）的视觉色阶、交互动效、性能边界与无障碍标准。所有界面改动以 `app/lib/config/theme.dart` 与 `app/lib/ui/linksend_motion.dart` 为代码真源。

## 一、设计理念与取舍理由

1. **首屏直达工作区**：LinkSend 是高频局域网协作工具，打开即呈现设备列表与活跃会话，禁止营销 Banner、装饰性口号或 KPI 页脚栏占用首屏。
2. **克制的 Atmospheric Glass 层次**：以五级 `surfaceContainer` 色阶和 1px 高光边缘建立纵深；`BackdropFilter` 模糊层仅允许出现在顶栏、悬浮输入栏、全局拖拽遮罩与底部弹窗底板。滚动列表中的消息气泡、设备项和设置项一律使用 `enableBlur: false`，保障移动端帧率与功耗。
3. **无装饰噪声**：圆角描边胶囊仅用于真正可交互的控件（例如「远程」按钮与 `GlassFilterPill`）。静态在线人数、历史条数、来源标签与设置标题前均不得堆砌纯装饰徽章或竖条。
4. **对比度与跨模式一致性**：浅色模式禁用 `#0D9488` 主文本与 `#10B981` 在线文字（对比度低于 4.5:1），统一使用 `#0F766E`（5.47:1）与 `#047857`（5.48:1）。深色模式 `elevatedButtonTheme` 使用 `colorScheme.onPrimary`（`#042F2E`），严禁硬编码纯白前景色落在亮青绿底上。

## 二、组件 Do / Don't 清单

### 表面与层级
- **Do**：毛玻璃底板内的列表条目使用 `ListView.separated` 透明行 + 底部 `1px` 分割线；仅选中态叠加着色底与细边。
- **Do**：`LinkSendGlassSurface(prismRim: true)` 仅用于顶层浮起容器：悬浮顶栏、底部输入栏、全局拖拽遮罩、远控液态灵动胶囊与后台传输浮岛，以 1px 方向性渐变描边替代普通单色边框。
- **Don't**：在 `enableBlur: true` 的弹窗或卡片内部继续嵌套带 1px 边框的 `LinkSendGlassSurface`（杜绝“卡片套卡片”）。

### 色彩与对比度
- **Do**：所有主题变体（深色、浅色、OLED、动态取色、自定义色）均通过 `LinkSendGlassColors.fromColorScheme(colorScheme)` 派生玻璃语义色。
- **Do**：深色发送气泡内的副文本与时间戳使用 `#CCFBF1 @ 82%`（6.28:1），避免低对比度灰字。
- **Don't**：在浅色背景下直接将 `#10B981` 或 `#0D9488` 用于小号文本。

### 排版与信息密度
- **Do**：正文与列表主文本不小于 `13px`，次要标签优先走 `theme.textTheme.labelMedium` / `bodySmall` 且不小于 `12px`，等宽数字使用 `FontFeature.tabularFigures()`。
- **Don't**：在业务代码中散落 `fontSize: 10` 或 `fontSize: 10.5` 的微文字（仅圆形未读角标内 1-2 位数字允许最小 `11px`）。

### 动效、焦点与无障碍
- **Do**：所有自定义动画使用 `LinkSendMotion.effectiveDuration(context, ...)` 响应 `MediaQuery.disableAnimationsOf(context)`；退场统一 `Curves.easeOut`。
- **Do**：`SpringSwitch`、`GlassFilterPill`、`TactilePress` 等自研交互组件使用 `FocusableActionDetector` 支持桌面端 `Tab` 聚焦、`Space`/`Enter` 激活与 `2px` 焦点环，并提供准确的 `Semantics`。
- **Do**：Android 端图标按钮、开关、复制按钮和筛选胶囊的命中区均不小于 `48x48dp`。
- **Do**：被视觉裁剪或隐藏的面板同步包裹 `ExcludeSemantics`、`FocusScope(canRequestFocus: false)` 与 `IgnorePointer`。
- **Do**：互斥筛选栏优先使用 `SlidingSegmentedPill<T>`（单枚发光滑块在玻璃槽内弹性移位，超过 4 项自动横向滚动）；侧栏常驻提供 `全部 | 在线` 默认分段（存在收藏或分组时自动追加）；大文件传输卡片与远控后台传输浮岛使用 `LiquidProgressRing`（`value == null` 时保持静态弧零常驻 Ticker）；异步瞬时动作（如远控快捷同步剪贴板）使用 `AsyncStateButton` 固定最小尺寸防抖动切换 `idle → loading → done`；`SpringSwitch` 切换瞬态保留 `90ms` 轻微横向拉伸回弹（减动效模式下禁用）。
- **Do**：深色会话工作区允许叠加一层静态 `IgnorePointer` 径向环境光场（零 Ticker），为顶栏与底部悬浮输入栏（`blurSigma: 20`、`prismRim: true`）提供克制的玻璃折射层次。
- **Do**：远控悬浮工具栏、缩放复位胶囊与后台传输灵动岛统一采用半透液态玻璃 `0xA60B1220`（65% 不透明）+ `blurSigma: 22` + `prismRim: true` + 柔和青绿外发光双层投影，内含 `OnlineStatusDot`、方向感知 `NumberFlowText` 缩放倍率与画质档位；后台传输浮岛与缩放复位胶囊合并排布于视口右下角，字号统一不小于 `12px`。
- **Do**：侧栏设备拖拽排序通过独立 `ReorderableDragStartListener` 尾部 6 点手柄触发（移动端热区 `48x48dp`），完整保留卡片主体点击进会话与长按/右键菜单；自定义顺序仅持久化至 `ls_peer_custom_order`，严禁改动 `peers.json` 结构。
- **Don't**：使用 `Curves.easeIn` 作为 `AnimatedSwitcher` 退场曲线，或添加无用户交互触发的常驻循环动画。
