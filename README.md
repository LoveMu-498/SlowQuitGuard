# SlowQuitGuard

**给 ⌘Q 留一点反悔的时间。**

macOS 原生菜单栏工具。误触时松手，确实想退出时按住，直到进度环完成。

[下载公开版](https://github.com/LoveMu-498/SlowQuitGuard/releases/latest)　[开始使用](#开始使用)　[应用设置](#按应用设置保护)　[从源码构建](#从源码构建)

<!-- capture-slowquitguard-0416-quick-adjust -->
## 0.4.16 快捷调整演示

[![演示视频封面](docs/media/slowquitguard-0416-quick-adjust-preview.png)](https://github.com/user-attachments/assets/e0465aec-7a06-4b0f-bdc4-63b9ae2e6e7a)

[观看演示](https://github.com/user-attachments/assets/e0465aec-7a06-4b0f-bdc4-63b9ae2e6e7a) · 按住 ⌘Q 时按 E 可取消本次退出并打开快捷调整。演示用原生面板把虚构应用设为明确保护、长按 1.8 秒并保存；未拦截真实键盘或退出应用。

## 只想关掉标签页，却退出了整个 Safari？

本来想按 **Command+W（⌘W）** 关闭当前标签页，却碰到了旁边的 **Command+Q（⌘Q）**，浏览器连同所有窗口和标签页一起从眼前消失。

SlowQuitGuard 为 ⌘Q 加上一段长按时间。**短按会取消退出，按住至圆环完成才发送退出请求。** 默认 1 秒，可调整为 0.5–3 秒，也可以为单个应用设置时长。⌘W 继续按浏览器原来的方式工作。

<p align="center">
  <img src="assets/screenshots/hold-to-quit.png" alt="长按退出浮岛，显示文本编辑的 2.5 秒专属时长、进度和剩余时间" width="520">
</p>

截图来自 0.4.7 的原生演示窗口，使用示例应用和设置。浮岛外观会随系统版本、外观与辅助功能设置变化。

## 当前源码预览：0.4.16

当前分支源码包含新版应用管理界面与「快捷调整」。长按 ⌘Q 时按 E，可取消本次退出并打开快捷调整；可在面板内修改当前 App 的保护规则和长按时长，再保存。

这部分介绍的是源码候选，不是新的 GitHub 下载包；下方开始使用的下载链接仍指向已发布版。

## 开始使用

1. 在 [GitHub Releases](https://github.com/LoveMu-498/SlowQuitGuard/releases/latest) 下载 ZIP，解压后将 **SlowQuitGuard.app** 放入“应用程序”并打开。
2. 按权限引导打开系统设置，允许 SlowQuitGuard 拦截和发送退出快捷键。输入监控是否需要授权，以应用内检查结果为准。
3. 确认菜单栏显示 **防误触保护已开启**，再到没有重要未保存内容的应用中试按 ⌘Q。

| 操作 | 结果 |
| --- | --- |
| 短按 ⌘Q，或提前松开 ⌘ / Q | 取消本次退出 |
| 按住 ⌘Q 至进度环完成 | 向开始长按时的目标应用发送退出请求 |
| 长按期间切换应用或按下其他键 | 取消本次长按 |

公开版目前为 **0.4.7（build 15），Apple 芯片版**，最低系统要求 macOS 14。下载包使用 ad-hoc 签名，尚未经过 Apple 公证，macOS 可能阻止直接打开。请先阅读 [Apple 的安全打开说明](https://support.apple.com/zh-cn/102445)，也可以从源码构建。

<details>
<summary>授权没有生效？</summary>

权限引导会自动检查授权状态，也可以点击“我已授权，重新检查”。拦截与发送退出快捷键会分别检查；输入监控仅在连接需要时自动请求。

如果系统开关已打开，仍未通过检查，请退出并重新打开正在使用的 App。更新构建或移动 App 后，系统可能需要重新授权，核对权限列表中的应用与当前副本一致。

“暂不授权”会关闭引导，工具仍留在菜单栏。再次打开 App 时，若权限仍不齐，会再次显示引导。

</details>

## 按应用设置保护

在菜单栏勾选要保护的应用，在“设置 → 应用保护”中管理已保护与已排除名单。

| 设置 | 用途 |
| --- | --- |
| 应用保护 | 添加应用，移动到已保护或已排除名单 |
| 全局时长 | 在“通用”中调整默认长按时间 |
| 自定义时长 | 在“应用保护 → 自定义时长…”中选择 App，设置 0.5–3 秒并保存 |
| 登录时自动启动 | 在“通用 → 启动”中开启，登录后在菜单栏运行 |

**默认保护（黑名单）** 会保护未被排除的普通应用。**仅保护所选（白名单）** 只保护明确加入的应用，名单为空时需要先添加应用。

应用被排除后，⌘Q 交给它原来的退出功能。若 Chrome 已开启自己的 **Warn Before Quitting**，可在“正在运行的应用”中取消勾选 Chrome，使用浏览器自身的提醒。

专属时长仅在该应用已启用保护时生效。选择“使用全局时长”可恢复跟随全局设置。Finder、SlowQuitGuard 自身和后台助手不进入保护名单。

## 看见进度，也可以听见进度

浮岛显示目标应用、剩余时间和长按进度。专属时长比全局设置更短或更长时，会显示对应文字和颜色，并可播放不同的开场提示音。

**激励模式默认关闭。** 开启后，持续上扬的轻柔提示音会随长按进度渐强。时长差异、退出请求、取消和中断提示可在“声音”中配置，支持独立音量与试听。

<details>
<summary>查看公开版声音设置截图</summary>

<img src="assets/screenshots/sound-settings.png" alt="公开版 0.4.7 的声音设置，包含激励模式、时长差异提示和退出结果提示的音量与试听" width="760">

截图使用示例设置，声音只控制本工具，实际响度也受系统音量与输出设备影响。

</details>

## 保护范围与异常恢复

本工具处理键盘 **⌘Q**。菜单退出、Dock 退出、强制退出及系统组合键仍按原有方式工作。长按完成后，应用自己的保存提示或退出确认可能继续出现。

浮岛不会接管键盘焦点或鼠标点击。macOS 26 及以后使用 Liquid Glass，较早版本使用原生材质，并适配“减少透明度”和“减少动态效果”。

<details>
<summary>安全输入、连接恢复和最近一次处理结果</summary>

- **安全输入期间暂停**表示 macOS 正在限制键盘监听，结束后会自动检查恢复。
- 睡眠、会话切换或监听中断会取消正在进行的长按，恢复后需要重新按键。
- 权限或连接异常时，可从菜单栏选择“修复保护”，重新检查权限并连接监听。
- 监听停用期间，macOS 可能直接把快捷键交给前台应用。

在“设置 → 通用 → ⌘Q 处理结果”查看最近一次处理原因。该记录退出后清除。键盘监听未连接时可能无法观察按键，旧记录不能说明之后的按键结果。

“退出请求已发送”表示已向目标应用发出请求，应用是否关闭取决于自身的保存、确认与退出行为。

</details>

## 隐私

应用在本机运行，无需账号或 API Key，不上传遥测数据。键盘监听用于识别退出快捷键与取消条件，不保存一般键盘输入内容。

保护开关、时长、应用名单和声音设置保存在本机偏好中，名单包含应用名称、标识和本机路径。登录项由 macOS 管理。最近一次处理结果保存在内存中，退出工具后清除。

“复制诊断信息”会主动将报告写入剪贴板，包含保护状态、权限与最近处理原因，不含应用名称、名单或键入内容。系统日志记录保护状态和 ⌘Q 处理结果，不写入目标应用名称、应用标识、进程号或键入内容。分享诊断报告前请自行检查内容。

## 从源码构建

需要 **macOS 14 或更高版本**以及 **Xcode / Swift 6**，工程无第三方包依赖。其他系统版本及 Intel 的实际兼容性仍需实机验证。

在仓库根目录运行：

```bash
./script/test.sh
./script/build_and_run.sh --build-only --release --staged
```

App 与 ZIP 输出到 `dist/versions/<版本号>/`。省略 `--staged` 输出到 `dist/`，日常开发运行 `./script/build_and_run.sh` 可编译并打开应用。

公开源码构建默认使用 ad-hoc 签名，可通过 `SLOWQUITGUARD_SIGNING_IDENTITY` 指定签名身份。构建脚本不执行 Apple 公证。自动化测试覆盖状态机、规则、权限流程和独立 UI，真实跨应用键盘保护及音频听感需要手动验收。

<details>
<summary>调试选项</summary>

```bash
./script/build_and_run.sh --logs
./script/build_and_run.sh --telemetry
./script/build_and_run.sh --debug
```

`--logs` 和 `--telemetry` 查看进程或保护状态日志，`--debug` 使用 LLDB。

</details>

## 来源与许可

SlowQuitGuard 参考 [dteoh/SlowQuitApps](https://github.com/dteoh/SlowQuitApps) 的源码与长按退出设计，以 Swift 重写。感谢原作者 **Douglas Teoh** 和所有上游贡献者公开源码。

参考的上游提交为 [`2c75877`](https://github.com/dteoh/SlowQuitApps/commit/2c75877c633f5918bdca20e3b3046318632e0d80)，上游版权声明为 `Copyright (C) 2020 Douglas Teoh`。本项目沿用 **GNU GPL v2 或更高版本（GPL-2.0-or-later）**。公开仓库提供完整 [LICENSE](https://github.com/LoveMu-498/SlowQuitGuard/blob/main/LICENSE) 与 [NOTICE](https://github.com/LoveMu-498/SlowQuitGuard/blob/main/NOTICE)，再分发时请保留版权、许可和来源说明。
