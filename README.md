# NoSleepBar

一个极简的 macOS 菜单栏工具：一键让电脑保持唤醒，不休眠、不息屏、不进入屏保；可设置开启时长，到期自动关闭并恢复系统原有设置。

## 功能

- **一键开关**：左键点击菜单栏图标直接切换；右键弹出菜单管理
- **定时关闭**：可选不限时 / 15 分钟 / 30 分钟 / 1 小时 / 2 小时 / 4 小时 / 8 小时，剩余时间在右键菜单中查看
- **状态可视**：开启显示太阳图标，关闭显示月亮图标，一眼可辨；菜单栏不显示倒计时文字，避免宽度变化导致图标跳动
- **开机自启**：可选，登录时自动启动并恢复上次的开启状态与剩余时长
- **无副作用**：通过电源断言实现，不修改 `pmset` 或屏保配置；关闭或崩溃时系统自动恢复原设置
- **无需权限**：不需要管理员权限、不需要辅助功能权限

## 安装与使用

当前版本已安装到 `/Applications/NoSleepBar.app`，可直接在“应用程序”中打开。启动后菜单栏出现月亮图标，无 Dock 图标。

| 操作 | 效果 |
|---|---|
| 左键点击图标 | 开启 / 关闭常亮 |
| 右键点击图标 | 弹出菜单：状态、开关、开启时长、开机自启、退出 |
| 选择开启时长 | 立即保存；已开启时按新时长重新倒计时 |
| 退出 | 释放断言并恢复系统设置（保留偏好，供下次启动恢复） |

## 实现原理

核心使用 IOKit 电源断言，而非修改系统设置：

- 开启时创建 `kIOPMAssertionTypePreventUserIdleDisplaySleep`（阻止显示器关闭与屏保）和 `kIOPMAssertionTypeNoIdleSleep`（阻止系统空闲休眠）两个断言
- 关闭时调用 `IOPMAssertionRelease` 释放，系统策略立即恢复原状
- 断言按进程归属，App 崩溃或强制退出时系统自动回收，不会遗留状态

定时功能记录绝对到期时间戳并持久化到 `UserDefaults`，每秒刷新剩余时间；到期自动释放断言。重启时若未过期则继续倒计时，已过期则保持关闭。

### 已知边界

合盖休眠（MacBook 合上盖子）与用户主动锁屏（`Ctrl+Cmd+Q`）不受影响，这两类属于硬件策略/主动操作，电源断言无法覆盖。

## 工程结构

```
NoSleepBar/
├── Package.swift                        SwiftPM 工程定义
├── Makefile                             构建、打包 DMG 与自动打 Tag 发版入口
├── build.sh                             编译（Universal）、组装与 ad-hoc 签名脚本
├── gen_icon.swift                       App 图标生成脚本（AppKit 绘制）
├── .github/workflows/
│   └── release.yml                      Tag 触发自动打包 DMG 并发布至 GitHub Releases
├── Resources/
│   ├── Info.plist                       App 配置（LSUIElement、图标引用等）
│   └── AppIcon.icns                     App 图标（16~1024 多尺寸）
└── Sources/NoSleepBar/
    ├── main.swift                       入口，启动 NSApplication
    ├── AppDelegate.swift                生命周期与状态恢复
    ├── StatusBarController.swift        菜单栏图标、菜单、定时倒计时与 UI
    ├── PowerAssertionManager.swift      IOKit 电源断言创建与释放
    ├── Preferences.swift                UserDefaults 偏好与时长枚举
    └── LoginItemManager.swift           开机自启（LaunchAgent）
```

## 构建与发版

环境要求：macOS 11+，Xcode 命令行工具（Swift 5.9+）。

```bash
cd /Users/xinbaojian/workspace/apple/NoSleepBar
make build                         # 编译 Universal App Bundle（arm64 + x86_64，含 ad-hoc 签名）
make dmg                           # 本地打包 dist/NoSleepBar-<version>.dmg
make install                       # 编译并安装到 /Applications/NoSleepBar.app
open /Applications/NoSleepBar.app  # 启动
```

发版（推送 `v*.*.*` Tag，自动触发 GitHub Actions 打包 DMG 并发布至 [GitHub Releases](https://github.com/xinbaojian/NoSleepBar/releases)）：

```bash
make release                       # 首次发版使用 Info.plist 版本，后续自动递增 patch
make release VERSION=1.2.0         # 指定版本号（支持 1.2.0 或 v1.2.0）
make release BUMP=minor            # 语义化递增（patch / minor / major）
make release DRY_RUN=1             # 预演检查，不修改文件、不打标签、不推送
```

说明：构建脚本默认产出 `arm64` + `x86_64` Universal 二进制，使用 `swift build --disable-sandbox` 并执行 ad-hoc 签名。

如需重新生成图标：

```bash
swift gen_icon.swift                                    # 生成 /tmp/nosleepbar_icon_1024.png
# 再用 sips 生成各尺寸 iconset，iconutil -c icns 输出 Resources/AppIcon.icns
```

## 验证方式

```bash
# 开启后查看断言（应看到 NoSleepBar 持有的两个断言）
pmset -g assertions | grep -i NoSleepBar

# 关闭或到期后确认断言已释放、系统恢复默认
pmset -g assertions | grep -i "PreventUserIdleDisplaySleep"
```

偏好数据存储在 `com.nosleepbar.app` 域，可用 `defaults read com.nosleepbar.app` 查看。
