# Touhou-Sandbox-PerfFix — 《幻想乡沙盒 / Touhou Sandbox》性能优化 MOD

针对《幻想乡沙盒 / Touhou Sandbox》（Godot 4.7.2，基线分析版本 `V1.2.4`）在**高分辨率安卓平板（~500ms）与手机（~200ms）上点击进入二级菜单/设置菜单卡顿**的零侵入性能优化 MOD。

默认静默生效，无侵入式浮窗，**零 `.remap` 文件、零 `set_script()` 劫持、通过游戏内置 5 道静态安检（`🟢 零联网绿标`）**，兼容纯净原版、内置绘卷美化与外部框架，并在游戏未来版本接口变化时自动安全降级至引擎层优化。

## 核心优化内容

详细诊断数据、消融实验与各项解决状态见 [docs/performance-analysis.md](docs/performance-analysis.md)。

- **Layer 1（引擎级通用修复，跨版本高度复用）**：
  1. **系统 CJK + Emoji 字体回退链固化**：启动时通过 Godot 原生 `OS.get_system_font_path_for_text()` 自动探测本机中文字体与 Emoji 字体，一次性挂入 `ThemeDB.fallback_font.fallbacks`，消除全游戏控件创建时的重复系统字库扫描。
  2. **高分屏超采样封顶**：检测到高分平板自然超采样 `> 1.65x` 时自动将 `Viewport.oversampling_override` 封顶至 `1.5x`（1080p 手机保持原生不变），直接绕过 Godot `2.5x+` 字形图集光栅化 2.7 倍断崖。
  3. **空闲帧字形预热 & 窄栏 `OptionButton` 约束**：分帧预热高频 UI 中文字形与 Emoji，自动关闭受限容器内 `OptionButton` 的冗余 `fit_to_longest_item`。
- **Layer 2（零 `set_script` 自适应菜单优化，支持未来版本自动降级）**：
  1. **设置面板容器缓存**：拦截设置菜单入口按钮，复用已构建的设置面板并在状态变更（保存/取消编辑/拉取模型/切全屏/安卓返回键）时自动失效或同步，二次进出设置耗时压至 `< 0.2 ms` CPU（单帧瞬开）。
  2. **存档菜单延迟截屏与快速关闭**：打开存档界面时跳过同步全屏 GPU→CPU 回读（`vp_tex.get_image()`），延后至真正点击槽位保存并关闭弹窗后的下一帧写入干净缩略图；关闭存/读档弹窗时跳过无意义的右侧栏全毁重建。

## 目录结构

```text
Touhou-Sandbox-PerfFix/
├── .gitignore
├── README.md
├── docs/
│   └── performance-analysis.md          # 性能瓶颈分析、基准数据与后续追踪模板
├── src/                                 # 仅源码（打包进 .pck 的全部内容）
│   ├── mod_meta.json
│   └── mods/
│       └── autoloads/
│           └── TouhouSandboxPerfFix.gd
├── tools/
│   ├── build_pck.py                     # 零依赖 Python PCK v2 打包脚本（无需安装 Godot）
│   └── run_self_check.py                # 自动化回归自检与性能基准（隔离临时 APPDATA）
└── dist/                                # (.gitignore 忽略) 构建产物 .pck
```

## 安装方法

1. 运行下方构建命令生成 `dist/TouhouSandboxPerfFix_v1.0.0.pck`（或直接从 Releases 获取）。
2. 将 `.pck` 导入游戏：
   - **Android 手机 / 平板**：在游戏内置启动器中点「➕ 导入 `.pck` MOD」，或直接复制到 `/storage/emulated/0/Android/data/<包名>/files/mods/`。
   - **Windows PC**：复制到游戏同目录 `mods/` 或用户数据目录 `mods/`。
3. 在内置启动器勾选启用即可，默认静默生效（若启用了 `ModManagerUI`，支持在 `F12` 抽屉查看状态与热禁用）。

## 本地构建与自检（无需安装 Godot）

```bash
# 1. 打包 .pck 到 dist/
python tools/build_pck.py

# 2. 运行全套自动化自检（静态规范 + 内置安检 + 无头验证 + 2.5x 原版/美化/竖屏手机实机回归）
python tools/run_self_check.py --exe ../Touhou_TH09_Sandbox-V1.2.4.exe
```
