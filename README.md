# 🛡️ DisableSogouNetwork

> 一键彻底阻断**搜狗输入法一键彻底阻断**搜狗输入法换**。
>
> 一键彻底禁止搜狗输入法联网的脚本
>
> #禁止搜狗输入法联网

[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)](https://github.com/PowerShell/PowerShell)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011-0078D6?logo=windows&logoColor=white)](https://www.microsoft.com/windows)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Maintenance](https://img.shields.io/badge/Maintained-yes-brightgreen.svg)]()

---

## 📖 简介

`DisableSogouNetwork` 是一个生产级 PowerShell 工具，通过 **Windows Defender 防火墙规则**，
彻底阻断搜狗输入法的云联想、广告推送、数据统计、自动更新、行为上传等联网行为。

工具运行在网络层，**绝不删除或修改任何搜狗程序文件**，因此：

- ✅ 本地打字、词库切换、表情符号等**核心功能永久可用**
- ✅ 即使开启 **VPN / 代理 / Clash**，搜狗依旧无法联网（防火墙工作在更底层）
- ✅ **自动探测**安装目录，拼音版、五笔版统统支持
- ✅ **实时监控**，搜狗更新后新增文件自动补建阻断规则

---

## ✨ 功能特性

| 功能 | 说明 |
|------|------|
| 🔍 **自动进程探测** | 扫描系统进程，自动定位搜狗安装目录，无需手动指定 |
| 🀄 **拼音 / 五笔通杀** | 识别 `SogouPY` / `SogouWB` / 任意 `Sogou*`，全部阻断 |
| 🚫 **出站 + 入站全阻断** | 同时拦截 Outbound / Inbound，覆盖所有网络配置文件 |
| 🔒 **深度模式** | 阻断 `.exe/.com/.scr/.cpl/.bat/.cmd` 组件、关联路径、相关服务，**连手动更新都无法联网** |
| 👁️ **实时监控** | 常驻后台，发现搜狗新进程 / 新文件自动补建规则 |
| ⚙️ **开机自启** | 系统启动时以最高权限自动阻断，一劳永逸 |
| 🖥️ **图形界面** | 简洁 GUI，点点鼠标即可完成所有操作 |
| 📝 **详细日志** | 中文日志 + 文件记录，操作过程一目了然 |
| 🔁 **任意目录运行** | 脚本放在任何位置都能正常运行 |
| 🧩 **全版本兼容** | 同时支持 PowerShell 5.1 与 7+ |

---

## 🚀 快速开始

### 1. 下载

```powershell
git clone https://github.com/你的用户名/DisableSogouNetwork.git
cd DisableSogouNetwork
