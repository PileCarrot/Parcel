# Parcel Mobile v0.1

SwiftUI 原生 iPhone 工程，最低系统为 iOS 18.0。打开 `ParcelMobile.xcodeproj`，选择 ParcelMobile 方案和一台 iPhone 模拟器，点击运行。需要 Xcode 16.3 或更新版本（已在 Xcode 27.3、iOS 18.4 模拟器上编译通过）。

## 验证流程

- 新建预计 120 分钟、每段 30 分钟的任务。添加固定事件和前置任务，预览重排，检查原计划与新计划，再应用和撤销。
- 开始专注，切后台、终止进程后重新打开。检查计时恢复和到期通知，修正时长后确认，检查历史只出现一条记录。测试暂停时切后台及恢复计时。
- 在任务页进入 Branch。点选节点编辑，长按后拖动，双指缩放，拖动空白区域平移，使用「适配全图」。关闭再打开检查节点位置。
- 导出备份，修改几项数据，导入并确认恢复，比较任务、事件、计划、历史和设置。
- 核心逻辑可在 Mac 上运行以下检查。

```sh
xcrun swiftc Core/*.swift Tests/CoreChecks.swift -o /tmp/parcel-mobile-core-checks
/tmp/parcel-mobile-core-checks
```

## 真机与续签

先用模拟器验证，再连接 iPhone。首次安装时在 Xcode 的 Signing & Capabilities 里选择自己的 Personal Team，启用自动签名，并确认最终的 Bundle Identifier。工程默认标识为 `com.pilecarrot.parcel.mobile`。如果需要改成唯一标识，在第一次真机安装前确定。

Apple 的免费 Personal Team 配置描述文件从签发起有效 7 天。续签前从应用「设置 → 导出备份」保存一份到 iCloud Drive 或 Mac。使用同一 Personal Team 和同一 Bundle Identifier，选中同一部 iPhone，直接点击运行覆盖安装。保留手机上的原应用。安装后检查测试任务、专注记录和 Branch 坐标，以验证原数据仍可读取。

本地状态保存在应用容器的 Application Support 下，使用带版本的 JSON 和原子写入。导入会先验证文件，在用户确认后恢复，并保留导入前的本地副本。

## AI 助手（开发分支）

本地模拟器接入方式见 [AI 网关说明](../backend/README.md)。
