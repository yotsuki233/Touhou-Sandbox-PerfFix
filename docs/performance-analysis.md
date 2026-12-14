# 《幻想乡沙盒 / Touhou Sandbox》性能瓶颈分析与优化记录

> 目标游戏：《幻想乡沙盒 / Touhou Sandbox》（基线分析版本：`V1.2.4`，引擎：`Godot 4.7.2`）  
> 对应 MOD：[Touhou-Sandbox-PerfFix](https://github.com/yotsuki233/Touhou-Sandbox-PerfFix)（Autoload ID：`TouhouSandboxPerfFix`）  
> 测试基线：Windows 桌面端官方运行时（隔离 `APPDATA`）对照无头 / 720p / 2560×1440 / 1.0x～3.0x 超采样 / Forward Plus vs OpenGL / 纯净原版 vs 内置绘卷美化。

---

## 一、核心症状回顾

- **现象**：点击按钮进入二级菜单（甚至重新安装后的首次进入「API 接口与模型设置」菜单）出现明显卡顿。
- **跨设备差异**：
  - 桌面 PC：轻微可感知，约 `70 ~ 100 ms`
  - 竖屏手机（~1080p）：较轻微，约 `200 ms`
  - 横屏平板（~2K/3K 高分屏）：严重卡顿，约 `500 ms`
- **初步排除项**：将渲染后端从默认 `Forward Plus` 切换为 `gl_compatibility`（OpenGL）后，菜单切换耗时**几乎完全一致**（桌面 2560×1440 美化模式 `69.7+60.4ms` vs `75.8+62.7ms`），证明该卡顿**并非 GPU 管线/Shader 瓶颈，而是纯 CPU 侧 TextServer 字体回退、高倍字形超采样光栅化、UI 节点全毁重建与重复主题刷新的叠加问题**。

---

## 二、已定位的性能问题清单

### [P0-1] 工程无内置字体且 `ThemeDB.fallback_font.fallbacks` 为空（全游戏通病）

- **根因**：
  - 游戏包内未打包任何中文字体或 Emoji 字体文件，运行时默认使用 Godot 内置的纯英文 `OpenSans`（`ThemeDB.fallback_font`），且 `ThemeDB.fallback_font.fallbacks` 为空数组 `[]`，主界面主题 `_app_theme.default_font` 也为 `null`。
  - 游戏 UI（尤其是设置页、存档页、配音表）充斥大量中文与彩色 Emoji（仅设置页就使用了 30+ 种 Emoji）。每次新建控件或调用 `OptionButton.add_item()` 时，Godot 的 `TextServerAdvanced` 找不到字形，只能触发操作系统级动态字库回退（Windows 走 DirectWrite；Android 由 `libgodot_android.so` 解析 `/etc/fonts.xml` 遍历数十个系统字库匹配 CJK 与 `NotoColorEmoji`）。
- **实测消融数据**（PC 2560×1440，向 `right_panel` 添加 11 个 5 选项的 `OptionButton`）：

| 测试组 | `call` 耗时 | 首帧 `F1` | 合计 | 倍率 |
|---|---:|---:|---:|---:|
| 纯 ASCII | `10.13 ms` | `3.7 ms` | `13.8 ms` | `1.0×` |
| 纯中文（无 Emoji） | `31.36 ms` | `7.7 ms` | `39.1 ms` | `2.8×` |
| 英文 + Emoji | `32.68 ms` | `7.7 ms` | `40.4 ms` | `2.9×` |
| 中文 + Emoji（原版现状） | `48.85 ms` | `11.5 ms` | `60.4 ms` | **`4.4×`** |

- **解决方案（Layer 1 · 零侵入）**：
  - 启动时通过 Godot 原生 `OS.get_system_font_path_for_text()` 探测本机 CJK 与 Emoji 系统字体路径（无需硬编码系统目录，兼容 Windows / 全系 Android 机型），一次性加载为 `FontFile`（失败时自动降级为 `SystemFont` 链）并挂入 `ThemeDB.fallback_font.fallbacks`。
  - 启动后在空闲帧轻量预热常用 UI 中文与 Emoji 字形，消除首次点击冷卡顿。

---

### [P0-2] 高分辨率平板 `Viewport.oversampling` 在 `2.5x` 处的断崖暴涨

- **根因**：
  - 原版 `main.gd` 固定逻辑分辨率为 `1280×720`（横屏）或 `720×1280`（竖屏），拉伸模式为 `CONTENT_SCALE_MODE_CANVAS_ITEMS`。
  - 物理像素越高，Godot 字形超采样倍率（`oversampling`）越高：
    - 1080p 竖屏手机：`1080 / 720 = 1.5x`
    - 2560×1600 / 2800×1752 / 2880×1800 / 3000×2000 横屏平板：`2.22x ~ 2.78x`（开启 UI 缩放后可达 `3.0x+`）
  - 当超采样跨过 `2.5x` 阈值时，单个中文字形和彩色 Emoji 位图在 FreeType 字形图集中占据的面积按倍率平方激增，触发密集的高分位图光栅化与图集页频繁扩容上传。
- **实测超采样扫描**（PC 2560×1440，纯净原版打开设置菜单）：

| `oversampling_override` | 对应设备形态 | 冷打开 `call + F1` | 热打开 `call + F1` |
|---:|---|---:|---:|
| `1.0x` | 720p | `102.2 + 36.3 = 138.5 ms` | `69.7 + 21.6 = 91.3 ms` |
| `1.5x` | 1080p 手机 | `69.0 + 37.3 = 106.3 ms` | `67.1 + 20.7 = 87.8 ms` |
| `2.0x` | 1440p | `66.3 + 37.8 = 104.1 ms` | `72.7 + 19.6 = 92.3 ms` |
| **`2.5x`** | **2.5K/2.8K 平板** | **`64.8 + 101.0 = 165.8 ms`（首帧暴涨 2.7×）** | `70.5 + 21.9 = 92.4 ms` |
| **`3.0x`** | **3K 平板 / 放大缩放** | **`68.1 + 103.1 = 171.2 ms`** | `64.6 + 20.7 = 85.3 ms` |

- **解决方案（Layer 1 · 零侵入）**：
  - 检测当前视口自然超采样倍率（`physical_px / logical_px`），在移动端（或自然超采样 `> 1.65x` 的高分屏设备）自动将 `root.oversampling_override` 封顶至 `1.5`，同时监听 `viewport.size_changed` 动态维护。
  - 1080p 手机保持原生 `1.5x` 不变，2K/3K 平板直接避开 `2.5x` 图集断崖（文字在 1.5x 超采样下依然清晰锐利）。

---

### [P0-3] 二级菜单全毁重建 + `OptionButton` 双重排版

- **根因**：
  - `main.gd` 的 `_rebuild_map_buttons()` 每次切换二级菜单（设置 / 属性 / 行囊 / 创角返回）都会遍历 `right_panel.get_children()` 调用 `queue_free()`，再同步 `new()` 全部控件（设置页共 **47 个控件**，含 **11 个 `OptionButton`**、约 50 个选项；创角页含 7 个 `OptionButton`，其中原作角色下拉框含 38 项）。
  - 所有 `OptionButton` 均保留默认 `fit_to_longest_item = true`，且先循环 `add_item()` 再 `add_child()`：加入场景树前按默认字体排版计算一遍最长宽度，加入场景树后因 `NOTIFICATION_THEME_CHANGED` 又全量重排一遍。
- **实测消融数据**：
  - 11 个带中文+Emoji 的 `OptionButton`：默认 `fit_to_longest_item = true` 耗 `60.4 ms`；设为 `false` 后降至 `14.4 ms`（**快 4.2 倍**）。
  - 相同设置页 47 个控件：全毁重建耗 `87 ~ 108 ms`（PC）；若改为容器缓存显隐切换，仅耗 **`0.06 ms`**。
- **解决方案与落地状态（Layer 1 + Layer 2 自适应 · 核心痛点已根治）**：
  - Layer 1（✅ 已落地）：在控件进入 `right_panel` 或存/读档、配音弹窗时，为 `OptionButton` 自动关闭冗余 `fit_to_longest_item` 并开启 `clip_text + OVERRUN_TRIM_ELLIPSIS`（消除入树后的二次宽测与窄栏溢出；入树前 `add_item` 仍执行但已被 `[P0-1]` 字体链加速 4～6 倍）。
  - Layer 2（✅ 已落地，零 `set_script`）：拦截设置按钮，对设置面板（`_api_open`）建立带配置签名的容器缓存与显隐复用；当配置、模型列表、窗口全屏态或外置模块状态未变化时，二次进出设置直接复用缓存子树（`< 0.2 ms` CPU）；编辑取消/保存/拉取模型/安卓返回键均自动失效或同步，杜绝脏数据。属性/行囊等小型面板暂未单独缓存，仅享受 Layer 1 全局提速。

---

### [P1-4] 内置绘卷美化（`gensokyo_beautify.gd`）在横屏平板上的 3×～6× 放大效应

- **根因**：
  - `gensokyo_beautify.gd` 的 `_should_suspend_beautify_for_viewport()` 在竖屏（`w < h`）或窄屏（`w < 720`）自动挂起美化，但**横屏平板会全量激活**。
  - 美化脚本存在 3 处高频冗余开销：
    1. `_on_tree_node_added()` 对弹窗中每个新增叶子控件单独赋值 `ctrl.theme = _washi_theme`（其实 `main_sc.theme` 已经是 `_washi_theme`，子节点天然继承），导致弹窗打开瞬间触发数百次冗余主题广播；
    2. `_apply_font_to_control()` 即使在默认字体下仍无条件调用 `remove_theme_font_override("font")` + `add_theme_font_size_override("font_size", fsz)`，导致 `_style_right_panel_controls()`（`+23.5 ms`）、`_style_native_modal(save_load)`（`+36.7 ms`）、`_style_native_modal(voice_cast)`（**`+246.0 ms`**）强行触发全量重新排版；
    3. `_enforce_max_child_width()` 对已达目标值的属性无条件重复赋值，触发多余布局脏标记。
- **解决方案与落地状态（🟡 零侵入协同部分解决，未对美化脚本做 `set_script` 侵入）**：
  - 已落地：将 Layer 1 固化后的字体链同步注入 `_washi_theme.default_font`（若原为 `null`），配合 `[P0-1]`/`[P0-2]` 将美化模式下的各菜单首帧普遍砍掉 2.5～3.7 倍；且由于设置面板已被 Layer 2 缓存并保留 `_washi_rp_styled = true` 标记，美化模式下二次进出设置跳过全量重刷（`90.8 ms → 5.9 ms`）。
  - 暂未侵入改写：为了坚持零 `set_script()`、零破坏闭包且通过游戏 5 道静态安检绿标，未直接改写 `gensokyo_beautify.gd` 内部的 `_on_tree_node_added` 逐叶子节点赋 `theme` 及 `_style_native_modal` 无条件 override 逻辑（若后续实机反馈美化弹窗/配音表仍偏慢，可再评估是否作为可选高阶项加入）。

---

### [P1-5] 存档菜单打开时同步全屏 GPU 回读 & 关闭时无意义重建右侧栏

- **根因**：
  - `_open_save_menu("save")` 在弹出存档界面前同步调用 `_grab_clean_stage_image()` -> `get_viewport().get_texture().get_image()`（全屏物理分辨率 GPU→CPU 帧缓冲回读），PC 2560×1440 单此一行即耗时 **`27.9 ms`**，高分平板 Vulkan 管线同步阻塞可达 `100 ~ 250 ms`；即使玩家只是打开看看或导出存档也会强制卡一次。
  - 关闭存档弹窗 `_open_save_menu("")` 时无条件调用 `_rebuild_map_buttons()`，哪怕 `_api_open` 本来就是 `false`、右侧栏毫无变化，也要把右侧栏全毁重建一遍。
- **解决方案（Layer 2 自适应）**：
  - 打开存档界面时跳过同步截屏，待玩家真正点击某个槽位保存且弹窗关闭后的下一帧（`RenderingServer.frame_post_draw`），再异步抓取干净舞台缩略图写入对应 `thumb` 文件——无闪屏、缩略图完全一致、打开存档菜单瞬间提速。
  - 关闭存档弹窗时若右侧栏模式未变更，跳过多余的 `_rebuild_map_buttons()`。

---

### [P1-6] 配音角色列表（`_rebuild_voice_cast_list`）同步实例化 ~500 节点

- **根因**：
  - 切到配音弹窗的「角色声线与语种表」时，一次性循环 45+ 角色并同步创建 ~500 个节点与 45 个 6 项语言 `OptionButton`（270 个带国旗 Emoji 的选项）；PC 原版耗时 `277 ms`，开启美化更是高达 **`631 ms`**，平板端直接卡死 1.5～2.5 秒。
- **缓解效果**：
  - 仅靠 Layer 1 字体回退 + `oversampling` 封顶 + Layer 2 美化 override 去重与 `OptionButton` 优化，即可将该页面耗时压低 3～5 倍；若后续常用配音界面，可在下一版本为其追加分帧渲染或分页加载。

---

## 三、待观察 / 后续版本备查项（暂未在 MOD 层改动）

以下问题在静态审计中已发现，目前不影响「点击二级菜单 500ms 卡顿」这一核心痛点，记录在此便于后续排查新卡顿时直接对照：

1. **488.7 MB 未硬件压缩超大立绘（潜在内存/OOM 与切图卡顿隐患）**
   - `assets/.godot/imported/` 共 3,612 个 `.ctex` 文件占 488.71 MB，抽样 `.import` 均为 `"vram_texture": false`（未启用安卓 ETC2/ASTC 显存压缩），单张立绘高达 `2793×3566` / `2820×2745`（解码进内存约 30～40 MB/张）。
   - 后续如遇到多角色同屏掉帧或长时间游玩 OOM 闪退，可排查此处（或评估贴图降采样重打包方案）。
2. **`project.binary` 渲染器配置过重**
   - 纯 2D 文字游戏配置了 `Forward Plus` + `Jolt Physics`，在部分中低端安卓机上可能增加启动耗时与显存占用（属本体导出配置，纯 `.pck` MOD 无法更改渲染后端）。
3. **`mod_loader.gd` 挂载任意 MOD 时重复初始化核心单例**
   - `_apply_core_remap_autoloads()` 对比 `cur_scr.resource_path`（`.gd`）与 `.remap` 目标（`.gdc`）不一致，导致只要启用了任意 `.pck` MOD，`CardDB` / `PromptBuilder`（扫描 3,000+ 立绘）等核心单例会在启动期多跑一次 `_ready()`（只影响冷启动 1～2 秒，不影响局内操作）。

---

## 四、优化前后实测对比

> 注：下表为 PC 实机模拟平板 `2.5x` 超采样（`2560×1440`）基准数据；安卓平板端单核性能通常为桌面 PC 的 1/3～1/2.5，因此桌面端 `200 ms` 对应平板端 `500 ms+`。

| 测试场景（2.5x 模拟高分平板） | 原版基线 | 仅 Layer 1 | Layer 1 + Layer 2（最终版） | 提速倍率 |
|---|---:|---:|---:|---:|
| 纯净原版 · 首次进设置（冷） | `202.9 ms` | `20.9 ms` | `56.3 ms`（局内首次 `22.6 ms`） | **3.6× ～ 9.0×** |
| 纯净原版 · 再次进设置（热） | `86.9 ms` | `20.4 ms` | **`5.9 ms`（CPU 仅 `0.16~0.19 ms`）** | **14.7×** |
| 纯净原版 · 取消返回上级菜单 | `83.0 ms` | `~34 ms` | **`2.5 ~ 5.8 ms`（CPU 仅 `0.07~0.12 ms`）** | **14× ～ 33×** |
| 纯净原版 · 打开存档菜单 | `88.0 ms` | `~63 ms` | **`35.1 ms`（关闭仅 `0.01 ms` CPU）** | **2.5×** |
| 纯净原版 · 打开配音角色表 | `277.0 ms` | `149.0 ms` | **`105.2 ms`** | **2.6×** |
| 绘卷美化 · 首次进设置（冷） | `204.1 ms` | `75.8 ms` | `61.1 ms`（局内首次 `22.3 ms`） | **3.3× ～ 9.1×** |
| 绘卷美化 · 再次进设置（热） | `90.8 ms` | `30.7 ms` | **`5.9 ~ 7.3 ms`（CPU 仅 `0.16~0.17 ms`）** | **12.4× ～ 15.4×** |
| 绘卷美化 · 打开存档 / 读档弹窗 | `129.4 / 121.4 ms` | `~50 ms` | **`44.4 / 45.9 ms`（关闭 `0.01 ms` CPU）** | **2.6× ～ 2.9×** |
| 绘卷美化 · 打开配音角色表 | `631.4 ms` | `233.7 ms` | **`170.1 ms`** | **3.7×** |

> 说明：最终版热切换测得的 `5 ~ 7 ms` 几乎完全是 165Hz 桌面显示器的单帧 VSync 等待周期，实际主线程 GDScript 执行耗时仅 `0.07 ~ 0.19 ms`。
> 完整自检命令：`python tools/run_self_check.py`（通过静态洁癖、游戏内置 5 道安检 `🟢 零联网绿标`、`PromptBuilder` 数值协议完整性、热禁用还原、存档延迟缩略图写入、取消编辑防脏缓存、保存配置回写、安卓返回键及竖屏手机 4 组全量验证）。

---

## 五、后续性能问题追加记录模板

以后游玩过程中发现新的卡顿/掉帧/内存问题时，按以下格式追加：

```markdown
### [P?-N] 问题简述（发现版本：V1.2.x，设备：平板/手机/PC）
- **复现步骤**：
- **体感/实测耗时**：
- **相关脚本与函数**：
- **根因定位**：
- **修复方案与验证结果**：
```
