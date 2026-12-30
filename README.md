# FontForge-iOS（全局字体）

> 基于 [lara-f2](https://github.com/Ping-2o/lara-f2) 精简与深度二次开发的 iOS 免越狱全局字体工具。移除了上游全部非字体定制模块，专注于字体格式自动转换、系统适配、无损大小微调与一键备份还原。

![Platform](https://img.shields.io/badge/Platform-iOS%2016%2B-blue)
![License](https://img.shields.io/badge/License-AGPL--3.0-green)
![Version](https://img.shields.io/badge/Version-2.0.5-orange)

> **免费与反倒卖声明**
> 本项目完全免费且以 AGPL-3.0 协议开源，严禁任何形式的倒卖、二次打包收费或商业牟利。如你是付费购买获得本 App，请立即申请退款谨防受骗。
> 作者公众号：**「白衣的美化」**

---

## 主要功能

- **一键导入与多系统自动转换**
  - 导入中文 `.ttf` / `.ttc` 自动转换为对应系统所需的 `PingFangUI.ttc`（iOS 18+）或 `PingFang.ttc`（iOS 17），自动适配系统行高与全角中文标点间距。
  - 自动从主字体衍生并适配英文 `SFUI.ttf`（兼容 PostScript CFF / CFF2 轮廓提取）、锁屏时间 `ADTNumeric.ttc`、日文符号 `CJKSymbolsFallback.ttc`，以及 iOS 26+ 状态栏电池字体（`SFUIRounded.ttf` / `SFProRoundedStatusBar.ttf`）。
  - 支持动态/可变字体（Variable Font `wght` 轴），完整保留全部系统字重实例。
  - 应用 `SFUI.ttf` 时自动联动适配拨号键盘（`PhonePadTwo.ttf`），并在应用或还原完成后自动清理系统键盘缓存与 App 临时目录。
- **字体大小微调（70% ~ 120%）**
  - 支持字体包**整体大小**调节与**单文件独立微调**，内置原生 CoreText 实时预览。
  - 应用时保持系统原版 `UPM` 与行高不变，无损等比缩放轮廓坐标与步宽；各字体包缩放配置独立持久化保存，不改动原始字体文件。
- **原机备份与安全还原**
  - 首次替换系统字体前自动备份原机字体，支持随时一键还原；重启设备后系统字体也会自动恢复原状。

---

## 支持系统与设备

| iOS 版本 | 支持状态 | 说明 |
|---|---|---|
| iOS 16.7.2 | 部分测试 | A12 等部分机型已测，其余 16.x 未完整验证 |
| iOS 17.0 – 18.7.1 | 支持 | 完整支持中文、英文、锁屏（iOS 18 及以下不生成电池字体） |
| iOS 18.7.2+ | 不支持 | — |
| iOS 26.0 – 26.0.1 | 支持 | 完整支持中文、英文、锁屏、日文符号与电池字体 |
| iOS 26.1+ | 不支持 | — |
| iOS 27.0 – 27.2.1 | 支持 | 首次使用需联网拉取经 Ed25519 签名校验的设备配置；替换字体需 ≤ 系统原文件大小 |
| iOS 27.3+ | 不支持 | — |

> **硬件限制**：A19 / A19 Pro / M5 等带 MIE 硬件防护的机型暂不支持。

---

## 安全说明与使用须知

- **数据与系统安全**：字体替换仅作用于系统 VFS 内存页缓存，**不会修改 iOS 只读系统分区（SSV）**；如遇到异常、卡顿或显示错乱，直接**重启设备**即可自动还原系统原版字体，不会导致永久性系统损坏。
- **稳定性与重启风险**：本工具涉及底层内存读写，个别情况下可能触发系统重启（Kernel Panic）。**使用前请务必通过 iCloud 或电脑备份重要数据**，且建议不要在短时间内频繁反复更换字体。
- **隐私与联网说明**：本 App 为纯本地离线字体处理工具，不收集、不上传任何用户隐私或个人文件（仅在 iOS 27 首次激活时联网获取公开的已签名偏移配置文件）。

---

## 本地编译

### 环境要求
- macOS + Xcode 16 / 26+（Deployment Target：iOS 16.0+）

### Xcode 真机编译
1. 使用 Xcode 打开 `Font.xcodeproj`。
2. 在 Target `Font` → **Signing & Capabilities** 中选择你自己的 Apple Development Team，并按需修改 Bundle Identifier。
3. 连接真机直接编译运行。

---

## 开源协议

本项目遵循 **[GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE)** 协议开源。

如果你基于本项目进行二次开发、修改或分发，请严格遵守 AGPL-3.0 及下列上游组件的开源协议，保留原有版权与许可声明，并公开修改后的完整源代码。

---

## 致谢与上游开源组件

衷心感谢以下开源项目与贡献者的无私分享，没有这些社区成果就没有本项目：

| 项目 / 组件 | 作者 / 维护者 | 协议 | 用途与说明 |
|---|---|---|---|
| **[lara-f2](https://github.com/Ping-2o/lara-f2)** | Ping-2o & lara contributors | AGPL-3.0 | 上游基础框架与远程配置更新机制 |
| **[Terminus](https://github.com/Revealer-team/Terminus)** | 0xjohnny & Terminus contributors (`ecc521`, `forcequitOS`, `htrowii`, `weezerOSINT`, `Zword`, `Alfie CG`, `opa334`, `wh1te4ever`, `Siguza` 等) | GPL-3.0 | 底层传输与模板机制，详见 [NOTICE_Terminus.txt](Font/kexploit/f2/NOTICE_Terminus.txt) 与 [LICENSE_Terminus_GPL-3.0.txt](Font/kexploit/f2/LICENSE_Terminus_GPL-3.0.txt) |
| **Cyanide Font Patcher** | Cyanide contributors | AGPL-3.0 | 设备端字体表与轮廓适配（`font_patcher.{h,m}`），详见 [LICENSE_Cyanide_AGPL-3.0.txt](Font/licenses/LICENSE_Cyanide_AGPL-3.0.txt) |
| **Facet (`SystemFontPorter`)** | Facet contributors | GPL-3.0 | 系统字体 UPM 与行框度量适配（`FontMetricsPorter.swift`） |
| **ChOma** | Lars Fröder (opa334) | MIT | Mach-O / 缓存解析支持，详见 [LICENSE_ChOma.md](Font/licenses/LICENSE_ChOma.md) |
| **XPF** | Lars Fröder (opa334) | MIT | 内核解析支持，详见 [LICENSE_XPF.md](Font/licenses/LICENSE_XPF.md) |
| **libgrabkernel2** | Alfie CG | MIT | 内核文件获取支持，详见 [LICENSE_libgrabkernel2.md](Font/licenses/LICENSE_libgrabkernel2.md) |
| **RootHideManagerApp** | RootHide | MIT | 相关工具参考，详见 [LICENSE_RootHideManagerApp.md](Font/licenses/LICENSE_RootHideManagerApp.md) |

---

## 免责声明

本工具仅供学习、研究与个人美化使用。使用前请做好重要数据备份，因不当操作导致的任何问题需由使用者自行承担。
