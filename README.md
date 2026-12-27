![Vellum · 在屏幕上，随手写画](docs/vellum.svg)

<p align="center">
  <strong>给 Mac 覆上一张透明的硫酸纸。</strong><br/>
  圈出网页上的一句话，摊开白板画个思路，或把一段讲解连同笔迹一起录下来。<br/>
  <sub>Native screen annotation, dot-grid whiteboard and recording for macOS.</sub>
</p>

<p align="center">
  <a href="https://github.com/KiyoyoyoA/Vellum/releases/download/v1.0.0/Vellum-1.0.0-universal.dmg"><b>↓ 下载 Vellum 1.0.0 · DMG</b></a>
  &nbsp; · &nbsp; <a href="#install">安装指南</a>
  &nbsp; · &nbsp; <a href="https://github.com/KiyoyoyoA/Vellum/releases/tag/v1.0.0">发行说明</a>
  &nbsp; · &nbsp; <a href="LICENSE">MIT + NO CLAUDE</a><br/>
  <sub>macOS 14+　·　Apple Silicon 与 Intel　·　原生 Swift　·　无第三方运行依赖</sub>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/toolbar-dark.png">
  <img src="docs/toolbar-light.png" alt="Vellum 工具栏，随明暗背景切换外观" width="100%">
</picture>

## 一支笔，从圈画到讲解

| 想做什么 | 试试这样用 |
| --- | --- |
| **给人指个位置** | 画一支箭头，切回小手。笔迹留在屏幕上，下面的按钮照样能点。 |
| **画一张草图** | 展开点阵白板。画完停笔 0.42 秒，让略歪的线和圆自己变整齐。 |
| **留下一段讲解** | 选窗口、区域或全屏，勾选需要的声音。看着顶部的红色波形，就知道有没有收到声音。 |

## 收起来，也能换笔

轻点小圆球展开工具栏，长按后滑向需要的笔，松手就能画。桌面空间紧张时，也可以把工具栏竖着放在屏幕一侧。

| 长按小圆球 · 扇形四气泡快捷切笔 | 深色桌面悬浮小圆球 | 竖向贴边展开模式 |
| :---: | :---: | :---: |
| <img src="docs/quick-menu.png" width="240" alt="Quick Switch Menu" /> | <img src="docs/floating-ball-dark.png" width="150" alt="Floating Ball" /> | <img src="docs/toolbar-vertical.png" width="64" alt="Vertical Toolbar" /> |

---

<a id="install"></a>
## 安装

1. 从 [GitHub Releases](https://github.com/KiyoyoyoA/Vellum/releases/tag/v1.0.0) 下载 `Vellum-1.0.0-universal.dmg`。安装现成的应用无需 Xcode。
2. 打开磁盘映像，沿着红色箭头把 **Vellum** 拖进 **应用程序** 文件夹。推出磁盘映像，从应用程序中启动。
3. 按需授予屏幕录制和麦克风权限。只录系统声音时可以关闭麦克风。

> [!IMPORTANT]
> 首发版采用临时签名（ad hoc），未经 Apple Developer ID 签名和公证。macOS 可能拦截首次打开。请核实下载来源和校验值，再参阅 [Apple 的安全提示](https://support.apple.com/zh-cn/102445)。也可以从下方源码自行编译。

<details>
<summary>如何核对下载文件的 SHA-256？</summary>

把同一版本的 DMG 和 `SHA256SUMS.txt` 放在下载文件夹，打开终端执行

```bash
cd ~/Downloads
shasum -a 256 -c SHA256SUMS.txt
```

看到文件名后显示 `OK` 表示校验一致。校验失败请勿安装。

</details>

## 功能手册

### 1. 原生液态玻璃 × 背景明暗实时自适应
- 在 macOS 26+ 上调用系统原生 `NSGlassEffectView`（旧版 macOS 14–15 自动回退 `NSVisualEffectView`），边缘带有纯 GPU 镜面高光描边。
- **事件驱动背景亮度采样**：拖拽工具栏或切换窗口时自动识别底层画面明暗并平滑翻转图标墨色；静置时减少不必要的采样。
- 工具栏左端 `◐` 提供单一「磨砂通透度」无级滑块；右键菜单或菜单栏可随时切换 **横向 / 竖向** 展开形态。

### 2. 三态无感协同：穿透点按 / 屏幕圈画 / 无限点阵白板
- **点按模式（手形图标）**：鼠标与触控事件 100% 穿透到底层应用，已画笔迹依然浮于屏上可见。
- **屏幕圈画模式**：直接在任意软件、网页或文档上即时标注；支持双指滚动穿透底层页面，在随航（Sidecar）连接 iPad 时自动区分 Apple Pencil 书写与手指穿透操作。
- **无限点阵白板**：一键铺开暖白点阵草稿纸，支持双指滚动或手形拖拽无限平移画布。
- **纯 GPU 矢量画布**：基于 `CAShapeLayer` + `CAReplicatorLayer` 场景树构建，零全屏位图缓冲内存开销。

### 3. 三支笔独立记色 + 长按 0.42s 几何图形拟合
- 内置 **水笔、荧光笔、箭头、橡皮擦**，搭配 **朱砂红 / 琥珀黄 / 深海蓝 / 翡翠绿** 四色色盘，三支画笔各自独立持久化上次选色。
- **Hold-to-Snap 规整拟合**：水笔或荧光笔一笔画完停顿 `0.42s`，自动识别并拟合为笔直的线段、正圆/椭圆、圆角矩形、三角形或顺滑二次贝塞尔弧线，并伴随触控板对齐震动反馈。
- 支持完整的矢量撤销栈（含橡皮擦逐笔擦除与清屏撤销），并兼容 Apple Pencil 双击切换画笔/橡皮。

### 4. 流体弹簧收起小圆球 × 长按四气泡盲切
- 点击收起按钮，工具栏通过 `CADisplayLink` 阻尼谐振弹簧零抖动收缩为 `48×48` 液态玻璃悬浮小圆球，实时居中同步当前笔具与墨色。
- **轻点**展开工具栏，**拖拽**自由挪位，**长按 0.55s** 环绕弹出其余 4 种工具的玻璃气泡——滑动松手即可一气呵成完成切笔。

### 5. 一键截屏 & 全屏 / 窗口 / 区域录屏
- **屏幕截屏（相机图标）**：自动隐藏工具栏瞬间截取当前屏幕连同批注（白板模式下输出高分矢量 PNG），保存至 `~/Pictures/Vellum`，并自动将 `[白板附图: <路径>]` 复制到剪贴板。
- **多模式录屏（录制图标）**：macOS 15+ 基于原生 `ScreenCaptureKit` + `SCRecordingOutput`，点击录制图标弹出液态玻璃三选一浮条，支持 **全屏 / 窗口 / 区域** 三种录制方式（macOS 14 自动回退全屏录制）：
  - **全屏与区域录屏**：自动排除 Vellum 工具条与边界提示框，同时保留屏幕上的画笔与箭头批注；区域模式支持拉框、8 控制柄微调与录制范围细虚线提示。
  - **窗口录屏**：悬停高亮镂空目标窗口，单击直录该窗口与叠加批注，屏蔽其他弹出窗口干扰。
  - **独立选声**：在录屏弹窗或菜单中分别勾选「麦克风」和「系统声音」。默认两路都开，也可以只录一路或全部关闭。Vellum 会记住选择，录制期间修改的设置从下一次录屏开始生效。
  - **实时音量**：开启任一路声音后，屏幕顶部居中的玻璃浮条会用红色波形显示混音前的输入电平。左侧是麦克风，右侧是系统声音。麦克风连续 10 秒无信号时会提醒。正式讲解前，建议先录几秒并回放确认。
  - **保存**：macOS 15 及以上录制结束后，Vellum 将临时文件重命名为正式的 `.mp4` 文件，并将 `[录屏: <路径>]` 复制到剪贴板。
- 可通过菜单栏或右键「管理截屏和录屏」一键在访达打开输出目录，或「清空截屏和录屏文件夹」安全移至废纸篓（支持环境变量 `VELLUM_OUTPUT_DIR` 自定义保存路径）。

---

## 从源码构建

### 环境要求
- macOS 14.0（Sonoma）及以上，推荐 Apple Silicon（`arm64`）；macOS 26+ 可获得完整原生 Liquid Glass 材质。
- Xcode Command Line Tools（`xcode-select --install`）。无需付费 Apple Developer 账号，零第三方依赖。

### 编译与安装

```bash
git clone https://github.com/KiyoyoyoA/Vellum.git
cd Vellum

# 仅编译到 build/Vellum.app
./scripts/build.sh

# 编译、安装到 /Applications/Vellum.app 并立即启动
./scripts/build.sh --install --restart
```

> [!TIP]
> 构建脚本优先使用本机可用的 LocalDev 签名身份，否则使用临时签名。如果你希望后续每次重新编译更新都不必重复授予屏幕录制/麦克风权限，可以在钥匙串中创建一个本地自签名代码签名证书，并通过环境变量或参数指定：
> ```bash
> SIGN_IDENTITY="YourLocalCert" ./scripts/build.sh --install --restart
> ```

### 首次运行权限说明
- **屏幕录制权限**：在「系统设置 › 隐私与安全性 › 屏幕录制」中勾选 `Vellum`，用于全屏批注截图、录屏以及工具栏背景明暗自适应。
- **麦克风权限**：首次启用麦克风录屏时按系统提示授权。若未授权，取消勾选「麦克风」即可继续录屏。

---

## 目录结构

```text
Vellum/
├── Sources/
│   ├── main.swift                   # 主控制器、矢量画布与液态玻璃工具栏
│   ├── AudioMeters.swift            # 采集两路音频峰值
│   ├── AudioHUD.swift               # 实时波形与静音提醒
│   └── ScreenRecordingSupport.swift # ScreenCaptureKit 录屏引擎与选窗/选区交互
├── Resources/
│   ├── Info.plist         # 应用清单与系统权限描述
│   └── AppIcon.icns       # macOS 全尺寸超椭圆应用图标
├── scripts/
│   └── build.sh           # 一键编译、打包、签名与安装脚本
├── docs/                  # 图标与实机运行截图
├── LICENSE                # MIT + NO CLAUDE (MITNC-1.0)
└── README.md
```

---

## License

当前主分支采用 [MIT + NO CLAUDE（MITNC-1.0）](LICENSE)。这是带特定主体限制的源码可见许可，不属于 OSI 定义的开源许可。

除第 2 条列出的 Anthropic 及相关主体外，使用者可按条款使用、修改、分发和商用。独立用户为自己的目的使用工具不受一概禁止。再分发时须保留许可声明和第 2 条限制。具体以英文许可全文为准。

[首发版 v1.0.0](https://github.com/KiyoyoyoA/Vellum/blob/v1.0.0/LICENSE) 仍按原 MIT 许可提供。

The current branch uses [MIT + NO CLAUDE](LICENSE) (`LicenseRef-MITNC-1.0`). See Section 2 for exclusions and independent user rights. The v1.0.0 release remains under its original MIT license.
