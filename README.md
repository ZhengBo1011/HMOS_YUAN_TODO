# 待办中枢 · 元服务（HMOS_YUAN_TODO）

![Platform](https://img.shields.io/badge/HarmonyOS-6.1%2B-blue)
![API](https://img.shields.io/badge/API-24%2B-green)
![Type](https://img.shields.io/badge/Type-AtomicService-9cf)
![Language](https://img.shields.io/badge/ArkTS-TypeScript-%23117bb8)
![Version](https://img.shields.io/badge/Version-1.0.0-brightgreen)
![Status](https://img.shields.io/badge/Status-Preview-orange)
![License](https://img.shields.io/badge/License-MIT-yellow)

> 简体中文 ｜ [English](./README_EN.md)

「待办中枢」的**鸿蒙元服务**（原子化服务）版本：免安装、即点即用，把**微软待办（Microsoft To Do）**同步到鸿蒙设备，并将带截止日期的任务以全天日程**投影进系统日历**。与完整 App（[harmonyos-todo-sync](https://github.com/ZhengBo1011/harmonyos-todo-sync)）共享同一套数据口径与微软云端字段，两个入口的云端数据天然互通。

- 编译目标：API 26（HarmonyOS 26.0.0）
- 最低兼容：API 24（HarmonyOS 6.1.1），`compatibleSdkVersion: "6.1.1(24)"`
- 包类型：`atomicService`（bundleType），仅 `entry` 一个模块
- 设备形态：phone / tablet

> **当前状态：v1.0.0（预览版）**。元服务 **1.0 大版本持续免费**，无任何付费入口；一次性买断（原价 5 元 / 首发 3 元）将在 **2.0 大版本上线后**启用，2.0 不在近期上线。

---

## 一、核心功能

| 能力 | 说明 |
|---|---|
| **微软待办双向同步** | OAuth + PKCE 设备代码流登录；清单、任务、步骤、重复规则、备注、优先级双向同步；离线照常编辑，联网自动补齐，冲突按最近修改时间裁决 |
| **系统日历双向同步** | 带截止日期的任务投影成系统日历全天日程（默认**关闭**，需手动开启）；日历里改标题/日期会回流微软待办；投影所有者机制保证与完整 App 共装不产生重复日程 |
| **我的一天 / 今日事** | 本地「我的一天」标记 + 今日截止 + 已逾期三类聚合，顶部概览与完成进度 |
| **回收站** | 删除即移入回收站，保留 30 天可恢复；到期启动时自动清理；彻底删除随下次同步推送上游 |
| **桌面卡片** | 唯一一张 2*2 / 2*4「我的一天」卡片，**不限待办条数**，标准 / 半透明（60%）两档外观，卡上直接勾选完成 |
| **基础统计** | 全部 / 待完成 / 已完成、完成率、按清单分布 |
| **数据导入导出** | JSON 全量备份（与完整 App 同 schema，可互相导入）+ AES-256-GCM 加密交接包（本地偏好迁移，不含微软令牌） |
| **应用内指南** | 使用指南（按能力分章并标注与完整 App 的差异）、更新日志、日历投影所有者交接引导 |
| **支持开发** | 多档位自愿打赏（IAP Kit），不增加、不解锁任何功能 |

## 二、与完整 App 的能力边界

元服务刻意保持轻量，以下能力**仅在完整 App** 中提供：

- 本地待办 / 本地清单模式（不登录也能记待办）
- 智能视图、进阶今日事（多维排序、属性分布、完成激励）、每周回顾
- 软件提醒、持续提醒、多提醒时刻（元服务借力系统日历提醒）
- 本地多设备同步（分布式软总线）、可信设备管理
- 多数据源卡片、四档外观、逐卡编辑、锁屏卡片
- 深度体验（沉浸光感、复杂动效、握姿适配）

更多对照见应用内「我的 → 工具 → 升级完整 App」与「使用指南」。

## 三、项目结构

```
HMOS_YUAN_TODO/
├── AppScope/                     # 应用级配置（bundleName / 版本 / 图标）
├── EntryCard/                    # 卡片快照（AGC 打包要求：尺寸与 form_config 1:1）
├── entry/
│   └── src/main/
│       ├── ets/
│       │   ├── core/             # 数据与同步内核（StoreService / SyncEngine / CalendarBridge
│       │   │                     #   / GraphService / MsAuthService / EntitlementService /
│       │   │                     #   / WidgetService / TransferService / HuaweiAccountService）
│       │   ├── model/            # 领域模型（TodoModels / HandoffModels）
│       │   ├── pages/            # 根页 Index（四页签 + NavPathStack 路由）
│       │   ├── util/             # 工具（TimeUtil / RecurUtil / CryptoUtil / HttpUtil 等）
│       │   ├── view/             # 页面与组件（今日事 / 清单 / 统计 / 我的 / 回收站 /
│       │   │                     #   使用指南 / 更新日志 / 激活 / 导入导出等）
│       │   ├── widget/pages/     # 桌面卡片 MyDayCard
│       │   ├── entryability/     # EntryAbility（沉浸式、卡片路由、避让区采集）
│       │   └── entryformability/ # EntryFormAbility（卡片生命周期与勾选完成）
│       ├── module.json5          # 权限与能力声明（INTERNET / READ_CALENDAR / WRITE_CALENDAR）
│       └── resources/            # 资源（浅 / 深色双套配色，form_config 卡片声明）
├── build-profile.json5           # 构建配置（签名配置不入库，见下）
└── oh-package.json5
```

## 四、构建

```bash
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
cd HMOS_YUAN_TODO
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  /Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js \
  --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap --no-daemon
```

> **签名说明**：出于安全考虑，本仓库的 `build-profile.json5` 中 `signingConfigs` 为空数组（HarmonyOS 新建工程的默认状态），不包含任何证书路径与密码。本地需要签名构建时，请新建 `build-profile.local.json5`（已加入 `.gitignore`，不会入库）填入你自己的证书信息，再覆盖回 `build-profile.json5`：
>
> ```bash
> cp build-profile.local.json5 build-profile.json5   # 用完可随时改回
> ```

> **元服务 API 集限制**：本工程不能用关系型数据库、`createCalendar` / `updateEvent`、HDS 等 App-only 能力，本地存储走沙箱 JSON 文档 + preferences。改造时优先使用 `@since ≤ 20` 的接口，并以构建结果为准。

## 五、更新日志

### v1.0.0（2026-09-14，versionCode 5）

- **新增回收站**：删除的任务保留 30 天，可随时恢复或彻底删除；超过保留期自动清理。
- **桌面卡片不再限制待办条数**，我的一天有多少条就显示多少条，可在卡片内滚动查看。
- **修复**把大卡片（2*4）添加到桌面后不显示我的一天待办的缺陷，并让新建卡片立即采用所选外观（标准 / 半透明）。
- 新增**更新日志**入口与**反馈邮箱**（页脚，点击复制）。
- 微软与系统日历双向同步改为**默认关闭**，需要时在「我的 → 系统日历」手动打开。
- 顶栏命名与完整 App 对齐：今日事页顶栏为「我的一天」，我的页顶栏为「个人中心」，统计页顶栏为「数据概览」。
- 使用指南与「升级完整 App」页内容同步更新。
- 元服务 **1.0 大版本持续免费**；买断（原价 5 元 / 首发 3 元）将在 2.0 上线后启用，2.0 不在近期上线。

### v1.0.0-preview（2026-09-11，versionCode 3）

- 元服务首个可用版本：微软待办清单与任务的双向同步、系统日历投影与回流。
- 「我的一天」轻量工作台与基础统计；JSON 全量备份与加密交接包导入导出。
- 唯一一张「我的一天」桌面卡片（2*2 / 2*4，标准与半透明两档外观）。
- 使用指南与日历投影所有者交接引导。

## 六、路线图

- **当前（v1.0.0，本版本）**：回收站、卡片不限条数与外观修复、更新日志入口、日历同步默认关闭、命名对齐、免费与买断口径明确。
- **2.0（远期，不在近期上线）**：买断模式启用（原价 5 元 / 首发 3 元）；能力扩充方向待定。

## 七、许可

[MIT](./LICENSE)
