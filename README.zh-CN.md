<p align="center">
  <img src="./Resources/AppIcon.png" width="128" height="128" alt="Facet App Icon" />
</p>

<h1 align="center">Facet</h1>

<p align="center">
  集启动器、笔记、终端、剪贴板历史、输入映射、窗口与鼠标控制、菜单栏收纳、系统监控与防休眠于一体的轻量级 macOS 原生常驻工具
</p>

<p align="center">
  <a href="README.md">日本語</a> · <a href="README.en.md">English</a> · <a href="README.zh-CN.md"><b>简体中文</b></a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-black?logo=apple" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-brightgreen" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/License-GPLv3-blue" alt="GPLv3 License" />
</p>

---

## 理念

在 macOS 上想要一套顺手的日常体验，往往需要同时运行 **5～8 个常驻应用**：启动器、剪贴板历史、输入法切换、滚轮修正、菜单栏收纳、系统监控、防休眠工具……  
Facet 将它们整合进一个 **零外部 Swift 依赖、无需屏幕录制权限** 的原生应用（Swift / AppKit + SwiftUI），从而统一权限管理、减少快捷键冲突并降低待机能耗。

---

## 主要功能

### 1. 快速启动器与剪贴板历史
- **低功耗应用启动器**（`⌥ Space` / `⌘ Space` / `⌃ Space`）：
  - 基于 `kqueue` 的应用索引，待机时 CPU 占用接近于零
  - 类 Alfred 的使用频率与最近使用排序（frecency / query-latch）
  - 可选索引系统设置面板中的各个项目
  - 打开时自动切换至英文输入（关闭后恢复原输入源）
  - 可自定义窗口大小、宽度与显示条数；按 `⌘ ,` 直接打开启动器设置
- 在开头输入空格、`'` 或 `f` 加空格即可进入**文件搜索**。应用搜索结合了本地索引与 Spotlight。
- 输入 `cb`、`clip` 或使用 `⌥ ⇧ V`、`⌘ ⇧ V` 打开**剪贴板历史**。默认操作为复制，可在设置中启用自动粘贴。熄屏时暂停监控，并跳过带有保密标记的内容。
- **快捷键冲突提示**会检查 macOS 已启用的快捷键及正在运行的 Raycast 的快捷键设置。
- 输入 `k`、`n` 或 `m` 加空格即可开始**快速笔记**，前缀可自定义。搜索 `note` 或 `keep` 打开笔记板，使用标签、颜色和悬浮便签整理内容。按 `⌘ +` 或 `⌘ -` 可在 75% 至 140% 之间以 5% 为单位缩放。
- 输入 `t` 加空格打开**快速终端**，运行本地 Shell，并使用 Tab 补全命令和路径。

### 2. 按键映射、英数/假名切换与重压手势
- **免 Fn 的顶排功能键映射**（`hidutil` 联动）：
  - `F4`：启动或切至指定 `.app`
  - `F6`：切换浅色 / 深色外观
  - `F7` / `F9`：降低 / 提高键盘背光（带原生 HUD）
  - 可通过内置按键录制器添加或修改自定义映射
- **左右 Command 单击切换英数／假名**：与其他按键或鼠标操作组合时自动取消；支持左右互换与单击判定时长（ms）调整
- **三指重压（Force Touch）**：触控板 Stage 2 重压触发屏保、锁屏、外观切换或防休眠开关（带触觉反馈）

### 3. 窗口操作与外接鼠标控制
- **修饰键＋悬停移动操作窗口（无需点击）**：
  - 按住 `Ctrl` 移动鼠标拖动窗口
  - 按住 `Option` 移动鼠标按九宫格区域调整窗口大小
- **仅作用于外接鼠标的滚动控制**（不影响触控板体验）：
  - 三种模式：**按行（默认）** / **按像素** / **倍率（系统默认）**，支持方向反转
  - 外接鼠标横向滚动切换桌面空间（Spaces），可调冷却时间

### 4. 菜单栏模式与图标收纳
- **三种显示模式**（记忆 `⌘ + 拖动` 位置）：
  - **隐藏**：不占菜单栏空间，随时通过启动器唤起设置窗口
  - **单图标**：带边框的三条仪表指示条图标（防休眠开启时变为绿色）
  - **扩展模式**：显示 CPU / GPU / 内存状态条（防休眠开启时显示绿色下划线）
- **选择性图标收纳**：无需屏幕录制权限，兼容刘海屏 Mac；区分第三方与系统自带图标，支持单独收纳与恢复

### 5. 系统监控与防休眠
- **简洁点击弹窗**：显示 CPU / GPU / 内存条、声音控制区、剩余时间与耗电斜率摘要，以及过去 24 小时电量柱状图
- **详细监控面板**：性能（内存压力与按应用功耗）与电池（电量曲线、耗电速率与休眠诊断）
- **电池诊断**显示熄屏期间各进程的估算能耗占比。展开详情并获取日志，即可比较过去七天内使用电池且持续至少 30 分钟的各段休眠记录，包括电量变化及短暂唤醒原因。
- **防休眠（Anti-Sleep）**：阻止空闲休眠与合盖休眠（允许熄屏），并附带异常退出后自动恢复系统设置的守护进程

### 6. 声音（macOS 14.2 及以上）
- **按应用调节音量（0–150%）、静音与输出设备**：使用 Core Audio 进程 Tap，无需虚拟声卡驱动
- **10 段均衡器**：支持全局与单个应用，含内置与自定义预设
- 听写的开始和结束提示音不做处理，由 macOS 直接播放
- 需要**系统音频录制**权限，处理音频时 macOS 会显示录音指示。音频不会保存或发送。仅在需要处理的声音播放时启用
- 浏览器按整个应用调节，不区分标签页

---

## 与常见常驻应用的对应关系

| 领域 | 可替代 / 整合的常见应用 |
| :--- | :--- |
| 启动器 / 剪贴板 | Alfred / Raycast / Maccy |
| 按键映射 / 输入法切换 | ⌘英かな / Karabiner-Elements（基础功能） |
| 手势 / 窗口操作 | BetterTouchTool（基础功能） |
| 鼠标滚动 | LinearMouse / Mos |
| 菜单栏整理 | Ice / Bartender |
| 系统监控 | Stats / iStat Menus |
| 防休眠 | Amphetamine / KeepingYouAwake |

---

## 运行环境与权限

- **系统**：macOS 14.0 及以上（已在 Apple Silicon 验证）
- **工具链**：Swift 5.9+ / Command Line Tools（零外部 Swift 包依赖）
- **所需权限**：**辅助功能**（**无需**屏幕录制权限）；仅在使用声音功能时需要**系统音频录制**

> 若同时运行 `MenuDrawer`、`BetterTouchTool` 或 `LinearMouse`，可能与图标收纳或输入拦截发生冲突，可在设置页顶部的提示中一键退出。

---

## 构建、测试与安装

合并前请在本地运行全部测试。GitHub Actions 在 main 的代码或构建相关文件变更时运行全部测试。手动运行时可选择测试范围和运行器（默认 arm64，排队时也可选择 Intel）。

```sh
./scripts/verify.sh

# 可指定一个或多个测试名称，省略名称则运行整组
./scripts/verify.sh core input launcher    # input / power / launcher / terminal
./scripts/verify.sh app terminal notes     # input / terminal / launcher / notes

# 发布构建（生成 build/Facet.app）
./scripts/build.sh

# 安装到 /Applications/Facet.app、清理本地构建产物并启动
./scripts/install.sh
```

`build.sh` 会自动将 git 提交数与短哈希写入 `CFBundleVersion`，并在检测到本地签名证书（`MenuDrawer Local Signing`）时进行签名（否则回退至 ad-hoc 签名）。

---

## 目录结构

```text
Sources/
├── Facet/          # AppKit / SwiftUI 主应用（UI, Input, Launcher, Notes, Drawer, Power）
├── FacetCore/      # 配置模型、英数/假名状态机、滚动/缩放/启动器逻辑
├── MonitorCore/    # CPU / GPU / 内存 / 电池采样、Powerlog 解析与休眠诊断
├── AntiSleepCore/  # 防休眠会话与崩溃恢复开关
├── CMetrics/       # IOKit / Mach 底层指标采集
├── CMultitouch/    # 触控板多点触控 / Force Touch 桥接
├── CTerminal/      # 伪终端（PTY）接口
└── FacetTests/     # 单元测试可执行目标
```

---

## 许可证

[GNU General Public License v3.0](LICENSE)（第三方组件声明见 [THIRD_PARTY.md](THIRD_PARTY.md)）。

Facet 的菜单栏图标移动功能使用了来自 Ice 的代码，因此采用 GPLv3 发布。
