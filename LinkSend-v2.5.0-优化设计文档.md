# LinkSend v2.5.0 优化设计文档

- 文档版本：v2.5.0 (Build 7101)
- 基线版本：v2.4.1 (Build 7100, commit `b9b8f96`)
- 生成日期：2026-12-31
- 适用端：Windows x64 桌面端、Android ARM64 移动端
- 设计真源：`DESIGN.md`、`app/lib/ui/linksend_motion.dart`

## 1. 文档概览与升级目标

本次 v2.5.0 优化在零新增外部依赖的前提下，完成两套并行体验升级：

- **方案一（主工作区微交互与文件传输视觉）**：提升分组筛选、大文件传输进度感知以及桌面端文件拖放接收的质感与反馈清晰度。
- **方案三（侧边栏设备拖拽排序与远控液态驾驶舱）**：补齐常用设备自定义排序与本地持久化能力，并将远程桌面悬浮工具栏、缩放复位胶囊与后台传输提示统一升级为高辨识度的棱镜毛玻璃驾驶舱。

升级目标是在保持首屏直达工作区、低开销与高对比度的基础上，引入统一的方向性棱镜高光描边、物理弹性微交互与零常驻 Ticker 的进度表达，使主窗口与远控窗口形成一致的视觉语言。

## 2. 设计原则与工程边界

### 2.1 Atmospheric Glass 与 `BackdropFilter` 白名单

- `enableBlur: true` 仅允许出现在顶层悬浮容器：顶栏、底部输入栏、全局拖拽遮罩、底部弹窗、远控悬浮工具栏、缩放复位胶囊以及后台传输灵动岛。
- 滚动列表中的消息气泡、设备卡片和设置行一律保持 `enableBlur: false`，控制移动端 GPU 合成负载与功耗。

### 2.2 `prismRim` 棱镜描边白名单

- `LinkSendGlassSurface(prismRim: true)` 仅用于顶层浮起容器，通过 1px 方向性渐变描边替代普通单色边框。
- 禁止在已启用 `enableBlur: true` 的弹窗或卡片内部继续嵌套带 1px 边框的玻璃卡片，避免“卡片套卡片”的视觉噪声。

### 2.3 有限事件驱动动效

- 所有动画均为有限时长、事件驱动，严格遵循**零常驻循环 Ticker** 约束。
- 所有自定义动画统一通过 `LinkSendMotion.effectiveDuration(context, ...)` 响应 `MediaQuery.disableAnimationsOf(context)`。
- 切换与退场曲线统一使用 `Curves.easeOut`，入场/位移采用 `springOut` / `snappy` / `fluidLayout`。

### 2.4 无障碍与触控热区

- 文本与界面对比度满足 WCAG AA（正文 >= 4.5:1，大号文本或 UI 元素 >= 3.0:1）。
- 次要标签字号统一不小于 `12px`，百分比、缩放倍率与计数器启用 `FontFeature.tabularFigures()` 防止数字跳动。
- 移动端自定义交互热区（筛选胶囊、排序手柄等）不小于 `48x48dp`，桌面端紧凑控件不小于 `32dp`。
- 自定义交互组件使用 `FocusableActionDetector`，支持桌面端 `Tab` 聚焦、`Space`/`Enter` 激活、`2px` 主题主色焦点环以及准确的 `Semantics` 语义。

### 2.5 兼容性与安全红线

- `app/pubspec.yaml` 零新增外部依赖，仅更新版本号。
- 严禁修改 `peers.json` 结构；设备自定义排序独立存储在偏好设置键 `ls_peer_custom_order` 中。
- 严禁改动 `%APPDATA%\LocalSend\settings.json`。
- Android 端仅执行 `adb install -r` 原地覆盖升级，保留聊天记录与配对凭证。
- `package_windows_setup.nsi` 必须保留 UTF-8 BOM (`EF BB BF`)，避免安装向导中文乱码。

## 3. 架构与组件设计详解

```mermaid
flowchart LR
    subgraph Core["基础原语层 (linksend_motion.dart)"]
        A1["LinkSendGlassSurface(prismRim)"]
        A2["NumberFlowText"]
        A3["SlidingSegmentedPill"]
        A4["LiquidProgressRing"]
        A5["AsyncStateButton"]
        A6["SpringSwitch"]
    end

    subgraph Plan1["方案一：主工作区与传输体验"]
        B1["chat_tab.dart 分组筛选滑动胶囊"]
        B2["chat_bubble.dart 液态圆环进度"]
        B3["chat_drop_zone.dart 棱镜毛玻璃拖放浮层"]
    end

    subgraph Plan3["方案三：排序与远控驾驶舱"]
        C1["persistence_provider.dart ls_peer_custom_order"]
        C2["chat_tab.dart 侧栏设备拖拽排序"]
        C3["remote_session_page.dart 远控灵动工具栏"]
        C4["remote_session_page.dart 后台传输灵动岛"]
    end

    A1 --> B3
    A1 --> C3
    A1 --> C4
    A2 --> A4
    A2 --> C3
    A2 --> C4
    A3 --> B1
    A4 --> B2
    A4 --> C4
    A5 --> C3
    C1 --> C2
```

### 3.1 基础玻璃与动效原语（`app/lib/ui/linksend_motion.dart`）

- **`LinkSendGlassSurface(prismRim: true)` 与 `_PrismRimPainter`**：新增 `prismRim` 参数（默认 `false`）。启用时在 `border == null` 条件下省略普通 `Border.all`，改由 `_PrismRimPainter` 绘制方向性渐变描边：
  - 深色模式：线宽 `1.15px`，顶边白光 `0.36` -> 侧边主题青绿 `0.26` -> 底边 `0.08`，强化暗色背景下的光学边缘辨识度。
  - 浅色模式：线宽 `1px`，白色 95% -> `borderColor` -> `#94A3B8` 35%。
- **`NumberFlowText`**：重构为 `StatefulWidget`，比较新旧数值实现方向感知垂直滚动（增大 `+1` 向上滚入，减小 `-1` 向下滚入），启用 `FontFeature.tabularFigures()` 与 `Curves.easeOut` 退场；在 `MediaQuery.disableAnimationsOf(context)` 为真时直接跳过 `AnimatedSwitcher`，保留原有无动画测试契约。
- **`SlidingSegmentOption<T>` 与 `SlidingSegmentedPill<T>`**：单层毛玻璃轨道内通过 `LayoutBuilder` 与 `AnimatedPositioned` 驱动单枚高亮滑块弹性移位；选项超过 4 项时自动回退为横向滚动；集成 `FocusableActionDetector`（`Space`/`Enter` + `2px` 焦点环）与 `Semantics(button: true, selected: ...)`；高度移动端 `48dp`、桌面端 `36dp`。
- **`LiquidProgressRing`**：基于 `TweenAnimationBuilder` 与 `_LiquidProgressRingPainter` 绘制从 `-pi/2` 开始的 `SweepGradient` 弧线，深色模式下叠加柔和外发光；当 `value == null`（不确定状态）时绘制静态 25% 低饱和弧线，严格保证零常驻 Ticker 且不会阻塞 `pumpAndSettle()`；中心嵌合 `NumberFlowText` 百分比读数。
- **`AsyncButtonState` 与 `AsyncStateButton`**：支持 `idle`、`loading`、`done` 三态切换，固定最小尺寸避免文案或图标切换引发的布局抖动；使用 `AnimatedSwitcher`（`springOut` / `Curves.easeOut`）并配备键盘焦点环与 `liveRegion` 语义播报。
- **`SpringSwitch` 滑块拉伸**：切换瞬态增加 90ms 轻微横向拉伸回弹（`18x18 -> 22x18 -> 18x18`，`springOut` 曲线）；减弱动效模式下禁用拉伸；定时器在 `dispose()` 中及时取消。

### 3.2 方案一：主工作区与文件传输体验

- **分组筛选滑动胶囊（`app/lib/chat/chat_tab.dart`）**：移除原先的隐藏条件，侧栏顶部常驻渲染 `SlidingSegmentedPill<String>`（默认 `全部 | 在线`，存在收藏或分组时自动追加），并在 `_buildPeerList` 中补齐 `__ONLINE__` 在线设备过滤逻辑，消除切换时的视觉跳跃并统一移动端 48dp 命中高度。
- **深色会话工作区光场与玻璃折射（`app/lib/chat/chat_conversation_view.dart`）**：深色模式下叠加一层零 Ticker 静态青蓝径向环境光场（`Stack` + `IgnorePointer` + `RadialGradient`）；顶栏开启 `blurSigma: 20` 与青绿棱镜底边；可连接态「远程」胶囊按钮增加柔和发光投影与增强边框；底部悬浮输入栏开启 `prismRim: true`、`blurSigma: 20` 与青绿双层投影。
- **文件气泡液态进度圆环（`app/lib/chat/chat_bubble.dart`）**：文件卡片增加 `minWidth: 228` 与舒展内边距；`_buildFileBody` 尾部插槽改用 `AnimatedSwitcher`，传输过程中突出青绿描边并展示 `LiquidProgressRing(size: 46)`，移除 `LiquidProgressBar` 下方与右侧圆环重复的第二个百分比读数（清理未使用的 `progressTextColor`）；传输完成后在打开文件/文件夹 `IconButton` 旁显示 `Icons.check_circle_rounded` 完成标识；排队与提示文字提升至不小于 `12px`，确保深色发送气泡内的 WCAG AA 对比度。
- **桌面端拖放毛玻璃浮层（`app/lib/chat/chat_drop_zone.dart`）**：`_isDragging` 覆盖层升级为单次 `TweenAnimationBuilder` 淡入缩放（`0.96 -> 1.0`），包裹 `LinkSendGlassSurface(enableBlur: true, blurSigma: 18, prismRim: true)` 与居中青蓝 `RadialGradient` 光晕；拖拽结束或取消后立即卸载，零常驻动画。

### 3.3 方案三：侧边栏设备拖拽排序与持久化

- **持久化键（`app/lib/provider/persistence_provider.dart`）**：新增 `ls_peer_custom_order` 键及 `getPeerCustomOrder()`、`setPeerCustomOrder(List<String>)` 方法，写入前统一执行 `trim`、转大写与去重，完全独立于 `peers.json`。
- **排序规则与手势隔离（`app/lib/chat/chat_tab.dart`）**：
  - 在 `ensureRef` 中安全读取 `_peerCustomOrder`。
  - `_buildPeerList` 优先按自定义顺序排列，其余设备沿用既有收藏、在线状态、最近时间与别名回退排序。
  - 仅在 `_selectedGroupFilter == '__ALL__' && items.length > 1` 时启用 `ReorderableListView.builder(buildDefaultDragHandles: false)`。
  - 仅通过尾部 6 点 `ReorderableDragStartListener` 手柄触发拖拽（移动端 `48dp` 热区，桌面端 `28x32dp`），完整保留卡片主体的点击、长按与右键菜单交互。
  - 自定义 `proxyDecorator` 叠加 `1.02x` 缩放、主题强调色边框与柔和阴影，提供明确的拖拽浮起反馈。

### 3.4 方案三：远控液态驾驶舱与后台传输灵动岛（`app/lib/remote/widgets/remote_session_page.dart`）

- **统一棱镜胶囊外观**：悬浮工具栏、缩放复位胶囊与后台传输灵动岛统一采用半透液态玻璃 `LinkSendGlassSurface(enableBlur: true, blurSigma: 22, prismRim: true, borderRadius: BorderRadius.circular(999), color: Color(0xA60B1220))`（65% 不透明）并叠加青绿外发光双层投影，还原通透的液态折射质感。
- **驾驶舱交互细节**：
  - 工具栏展开/收起使用 `AnimatedSize` 平滑过渡。
  - 集成 `OnlineStatusDot` 在线指示点、`NumberFlowText` 动态缩放倍率、当前画质档位标签以及 `AsyncStateButton` 快捷剪贴板同步按钮。
  - 将原有的 `11.5px`、`11px`、`9.5px` 等偏小标签全部提升至不小于 `12px`，数字启用 `tabularFigures`。
- **后台传输灵动岛**：监听 `chatProvider` 活跃传输状态，在远控视口右下角通过 `AnimatedSwitcher` 展示后台传输浮岛（`LiquidProgressRing(size: 32)` + `NumberFlowText` + 最大宽度 `180dp` 的截断文件名），并垂直堆叠在缩放复位胶囊上方，避免互相遮挡。

### 3.5 设计系统真源同步（`DESIGN.md`）

- 文档版本更新为 `"2.5.0"`。
- 补充 `prismRim: true` 白名单、`SlidingSegmentedPill<T>` 常驻 `全部 | 在线` 分段、深色会话工作区静态 `IgnorePointer` 径向环境光场、`LiquidProgressRing`、`AsyncStateButton`、`SpringSwitch` 拉伸细节、远控悬浮驾驶舱（`0xA60B1220` + `blurSigma: 22` + `prismRim: true`）与侧边栏拖拽排序的 Do/Don't 规则。

## 4. 变更文件清单

| 文件路径 | 变更说明 |
| --- | --- |
| `DESIGN.md` | 升级至 v2.5.0，同步 `prismRim` 白名单、环境光场、常驻分段与远控半透玻璃规范 |
| `app/lib/ui/linksend_motion.dart` | 新增 `_PrismRimPainter`（深色 `1.15px`、`0.36/0.26/0.08` 棱镜高光）、`SlidingSegmentedPill`、`LiquidProgressRing`、`AsyncStateButton`，升级 `NumberFlowText` 与 `SpringSwitch` |
| `app/lib/chat/chat_tab.dart` | 常驻渲染 `SlidingSegmentedPill<String>`（`全部 \| 在线`），补齐 `__ONLINE__` 过滤，并接入 `ReorderableListView` 侧栏设备拖拽排序 |
| `app/lib/chat/chat_conversation_view.dart` | 深色模式叠加静态径向环境光场，顶栏与底部悬浮输入栏启用 `blurSigma: 20` 与棱镜高光，强化「远程」胶囊投影 |
| `app/lib/chat/chat_bubble.dart` | 文件卡片 `minWidth: 228`，接入 `LiquidProgressRing(size: 46)`，去除重复百分比读数，完成后显示绿色勾选完成标识 |
| `app/lib/chat/chat_drop_zone.dart` | 拖放覆盖层升级为单次缩放淡入棱镜毛玻璃与青蓝光晕 |
| `app/lib/provider/persistence_provider.dart` | 新增 `ls_peer_custom_order` 读写方法（去重、大写、修剪） |
| `app/lib/remote/widgets/remote_session_page.dart` | 远控悬浮工具栏、缩放复位胶囊与后台传输浮岛升级为 `0xA60B1220` + `blurSigma: 22` + `prismRim: true` 与青绿双层投影 |
| `app/test/unit/ui/linksend_motion_test.dart` | 新增 5 组单元/组件测试与 `NumberFlowText` 递减滚动断言 |
| `app/pubspec.yaml` | 版本号升至 `2.5.0+7101`，零新增依赖 |
| `package_windows_setup.nsi` | `DisplayVersion` 更新为 `2.5.0`，保留 UTF-8 BOM |
| `LinkSend-项目交接/04-构建打包与运维脚本/package_windows_setup.nsi` | 同步 `DisplayVersion` 为 `2.5.0`，保留 UTF-8 BOM |

## 5. 验证与构建部署记录

### 5.1 静态分析与自动化测试

- `flutter analyze --no-pub`：通过，0 issues。
- `flutter test --no-pub`：通过，全部 232 项（原有 227 项 + 新增 5 项）。
  - 新增测试覆盖：`prismRim` 深/浅色渲染、`SlidingSegmentedPill` 点击/键盘/语义与移动端 `48dp` 高度、`LiquidProgressRing` 的 `0.0 / 0.5 / 1.0 / null` 状态、`AsyncStateButton` 的 `idle / loading / done` 与语义播报、`PersistenceService.forTest` 下 `ls_peer_custom_order` 往返持久化、`NumberFlowText` 数值减小滚动方向。

### 5.2 发布产物与 SHA-256 校验值

| 产物文件名 | 大小（字节） | SHA-256 |
| --- | ---: | --- |
| `LinkSend-v2.5.0-Windows-x64-Setup.exe` | 18,798,311 | `8cb1d11f18e49e9959cac2e38576056b09b5918e724a00bbfdafde231c5de741` |
| `LinkSend-v2.5.0-Windows-x64-Portable.zip` | 25,552,146 | `a325f45ef60be90b2723a4c6bd4a5898bf5eb3ac3ec8836a958697e532c12d09` |
| `LinkSend-v2.5.0-Android-arm64.apk` | 49,074,318 | `8da689c11af977b8f00ef7b570d29211ea0ea9b76c7872743c0da23705c88a27` |
| `SHA256SUMS.txt` | 311 | `63d6c599cb93aeaf73caad3658df9235032ec5c905f7bfcd6dd0f23a6566ffc8` |

### 5.3 双端原地部署状态

- **Windows 桌面端**：原地覆盖 `D:\Program Files\Linksend\LinkSend.exe`，`ProductVersion` 与 `FileVersion` 均为 `2.5.0+7101`，保留 `Uninstall.exe`，未改动 `%APPDATA%\LocalSend\settings.json`，已重新启动运行。
- **Android 移动端（Samsung S24+ / `R5CX80DX7WD`）**：通过 `adb install -r` 原地覆盖升级（未卸载旧版），核验 `versionCode=7101`、`versionName=2.5.0`，数据保留完整并已启动。

## 6. 人工验收清单

- [ ] **分组筛选滑动胶囊**：Windows 端点击与键盘 `Tab`/`Space`/`Enter` 切换顺滑，Android 端触控热区舒适，分组数量超过 4 项时支持横向滚动。
- [ ] **侧边栏设备拖拽排序**：在“全部设备”视图下拖拽右侧 6 点手柄调整顺序时浮起动画自然；卡片主体点击进会话、长按与右键菜单均不受影响；重启应用后顺序保持不变；切换至单个分组筛选时隐藏拖拽手柄。
- [ ] **文件传输液态圆环**：双端互传较大型文件时，气泡右侧显示圆环进度与数字滚动，完成后平滑切回打开按钮；排队与百分比文字字号清晰、对比度达标。
- [ ] **桌面端文件拖放浮层**：将文件拖入聊天窗口时出现毛玻璃棱镜边框与青蓝光晕，淡入缩放自然，移出或松开后立即消失无残留动画。
- [ ] **远控液态驾驶舱**：连接远控后检查悬浮工具栏与右下角缩放复位胶囊的棱镜毛玻璃质感、展开/收起过渡、`OnlineStatusDot` 在线点、缩放倍率数字滚动、画质标签字号以及快捷剪贴板同步按钮的三态切换。
- [ ] **远控后台传输灵动岛**：远控会话期间从后台发起文件传输，确认右下角在缩放复位胶囊上方稳定显示后台传输浮岛，进度圆环、百分比与截断文件名排版清晰无遮挡。
- [ ] **深/浅色与减动效兼容**：切换深色/浅色主题核验棱镜描边与对比度；开启系统“减少动画”后确认动画降级干净无异常。
