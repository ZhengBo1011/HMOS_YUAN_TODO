# Todo Hub · Atomic Service (HMOS_YUAN_TODO)

![Platform](https://img.shields.io/badge/HarmonyOS-6.1%2B-blue)
![API](https://img.shields.io/badge/API-24%2B-green)
![Type](https://img.shields.io/badge/Type-AtomicService-9cf)
![Language](https://img.shields.io/badge/ArkTS-TypeScript-%23117bb8)
![Version](https://img.shields.io/badge/Version-1.1.1-brightgreen)
![Status](https://img.shields.io/badge/Status-Stable-green)
![License](https://img.shields.io/badge/License-MIT-yellow)

> [简体中文](./README.md) ｜ English

The **HarmonyOS atomic service** edition of Todo Hub: install-free and instantly available, it syncs **Microsoft To Do** to HarmonyOS devices and projects tasks with due dates into the **system calendar** as all-day events. It shares the same data model and Microsoft cloud fields as the full App ([harmonyos-todo-sync](https://github.com/ZhengBo1011/harmonyos-todo-sync)), so both entries stay consistent in the cloud.

- Target: API 26 (HarmonyOS 26.0.0)
- Min compatible: API 24 (HarmonyOS 6.1.1), `compatibleSdkVersion: "6.1.1(24)"`
- Package type: `atomicService`, single `entry` module
- Device types: phone / tablet

> **Status: v1.1.1 (Stable)**. The **1.x line stays free forever** — no payment entry at all. The one-time buyout (¥5 list / ¥3 launch price) will only take effect after **2.0** ships, and 2.0 is not coming any time soon.

---

## 1. Key Features

| Feature | Description |
|---|---|
| **Microsoft To Do two-way sync** | OAuth + PKCE device-code login; lists, tasks, steps, recurrence, notes and priority sync both ways; offline editing supported; conflicts resolved by latest modification time |
| **System calendar sync** | Tasks with due dates are projected as all-day calendar events (**off by default**, enable manually); edits made in Calendar flow back to Microsoft To Do; a projection-owner mechanism prevents duplicate events when the full App is co-installed |
| **My Day / Today** | Local My Day flag + due today + overdue aggregation with an overview and progress |
| **Trash** | Deleted tasks are kept for 30 days and can be restored; auto-cleaned on launch when expired; permanent deletes are pushed upstream on the next sync |
| **Widget** | A single 2*2 / 2*4 My Day widget with **no task-count limit**, solid / translucent (60%) styles, and tap-to-complete |
| **Basic statistics** | Total / active / completed, completion rate, per-list distribution |
| **Import & export** | Full JSON backup (same schema as the full App, mutually importable) + AES-256-GCM encrypted handoff package for local preferences (never contains Microsoft tokens) |
| **In-app guides** | Usage guide (chaptered, with full-App differences), changelog, calendar projection owner handover |
| **Support the developer** | Multi-tier voluntary tips via IAP Kit; adds no features |

## 2. Capability Boundary vs. the Full App

The atomic service is intentionally lightweight. The following are **full-App only**:

- Local tasks / local lists (usable without signing in)
- Smart views, advanced Today (multi-dimension sort, attribute distribution, motivation), weekly review
- Software reminders, persistent reminders, multiple reminder times (the atomic service relies on calendar reminders)
- Local multi-device sync over the distributed soft bus
- Multi-source widgets, four styles, per-widget editing, lock-screen widgets
- Deep experience (immersive light effects, complex motion, grip adaptation)

See the in-app "Mine → Tools → Upgrade" page and the usage guide for the full comparison.

## 3. Project Structure

```
HMOS_YUAN_TODO/
├── AppScope/                     # App-level config (bundleName / version / icon)
├── EntryCard/                    # Widget snapshots (must match form_config 1:1 for AGC packaging)
├── entry/src/main/
│   ├── ets/
│   │   ├── core/                 # Data & sync kernel (StoreService / SyncEngine / CalendarBridge
│   │   │                         #   / GraphService / MsAuthService / EntitlementService /
│   │   │                         #   / WidgetService / TransferService / HuaweiAccountService)
│   │   ├── model/                # Domain models (TodoModels / HandoffModels)
│   │   ├── pages/                # Root page Index (four tabs + NavPathStack routing)
│   │   ├── util/                 # Utilities (TimeUtil / RecurUtil / CryptoUtil / HttpUtil ...)
│   │   ├── view/                 # Pages & components (Today / Lists / Stats / Mine / Trash /
│   │   │                         #   Guide / Changelog / Activation / Export ...)
│   │   ├── widget/pages/         # MyDayCard widget
│   │   ├── entryability/         # EntryAbility (immersive window, widget routing, avoid areas)
│   │   └── entryformability/     # EntryFormAbility (widget lifecycle & tap-to-complete)
│   ├── module.json5              # Permission declarations (INTERNET / READ_CALENDAR / WRITE_CALENDAR)
│   └── resources/                # Resources (light/dark palettes, form_config widget declaration)
├── build-profile.json5           # Build config (signing configs NOT committed, see below)
└── oh-package.json5
```

## 4. Build

```bash
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
cd HMOS_YUAN_TODO
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  /Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js \
  --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap --no-daemon
```

> **Signing**: for security reasons `signingConfigs` in `build-profile.json5` is an empty array (the default of a newly created HarmonyOS project) and contains no certificate paths or passwords. For a signed local build, create `build-profile.local.json5` (git-ignored) with your own certificates and copy it over `build-profile.json5`:
>
> ```bash
> cp build-profile.local.json5 build-profile.json5   # revert anytime
> ```

> **Atomic-service API set limits**: relational database, `createCalendar` / `updateEvent`, HDS and other App-only APIs are unavailable; local storage uses sandbox JSON documents + preferences. Prefer `@since ≤ 20` APIs and trust the build result.

## 5. Changelog

### v1.1.1 (2026-09-30, versionCode 7, **Stable**)

This release focuses on **recurring tasks in the Microsoft To Do account** — how recurrence is mapped, round-tripped and advanced.

**Recurring tasks, much better**

- Completing one occurrence now **advances the task to the next occurrence**, which stays in the open list with a toast showing the next date and the remaining count; the finished occurrence is kept in the completed records and can be un-ticked to revert.
- The remaining count **stays in step with the Microsoft cloud**: completion only reports status, the occurrence is advanced by Microsoft, so multiple devices never double-advance or roll back.
- End conditions are narrowed to **"never ends"** and **"ends after N times"**: Microsoft To Do itself has no "repeat until a date", so that option is gone; existing end dates in old data are preserved as-is.

**Fixes**

- Fixed monthly / yearly recurring tasks failing the whole sync with HTTP 400 — they are now sent as the Microsoft-required "absolute monthly / absolute yearly" patterns, interoperable with Microsoft To Do and the full App.
- Fixed monthly / yearly recurring tasks synced down from Microsoft showing as "does not repeat"; the rule now comes back intact.
- Fixed "ends after N times" reverting to "never ends" after reopening: the end condition chosen when creating a task or switching frequency is now saved correctly.
- Multi-day recurrence such as "every Monday and Wednesday" no longer degrades to a single day after syncing, and the original interval and end condition survive editing.
- A task rejected by Microsoft no longer aborts the whole sync: it stays local and is logged in the cloud-sync log while everything else keeps pushing and pulling.

### v1.1.0 (2026-09-26, versionCode 6, **Stable**)

- Title bar layout: the "Sync" button now sits next to the title instead of being pushed to the far right by the system capsule; long titles shrink automatically and neither ever leaves the screen.
- The Support page adds Alipay / WeChat donation QR codes: tap to zoom (pinch supported) or save to the gallery.
- **List trash**: a deleted list keeps its tasks for 30 days — restore everything as it was, or delete permanently.
- Fixed the risk of a deleted list being wiped by sync; tasks orphaned by that deletion no longer show up separately in the task trash.
- Today uses a fuller date rule: tasks whose start date or reminder falls on today are no longer missed.
- Today adds "Include tomorrow" and "Include undated" toggles (off by default); the header counters stay unchanged.
- The "Huawei account" entry is hidden from the profile page.
- Creating a task can now pick the destination list: a "+ New task" button exists on every list page and on the My Day page.
- Create and edit share one form (title, notes, due date & time, priority, reminder, recurrence); the old "quick add" now asks for the full set before adding.
- Microsoft built-in lists ("Tasks", "Flagged Emails", …) no longer offer delete — deleting them would just get them rebuilt in the cloud.
- Fixed new tasks landing at the bottom of the list and looking like nothing was created (now ordered by due time).
- Fixed the due date / due time rows in the dialog not responding, and the soft keyboard covering the bottom "Create" button.

### v1.0.0 (2026-09-14, versionCode 5, **Public Beta**)

- **Trash**: deleted tasks are kept for 30 days, restorable or permanently deletable; expired items are auto-cleaned.
- **Widget no longer limits the number of tasks**; all My Day items are rendered and scrollable in the widget.
- **Fixed** the defect where the large widget (2*4) showed no My Day tasks after being added to the home screen; newly added widgets now apply the selected style immediately.
- Added a **changelog** entry and a **feedback e-mail** in the footer (tap to copy).
- Microsoft/system-calendar sync is now **off by default**; enable it manually under "Mine → System Calendar".
- Title-bar naming aligned with the full App: "My Day" on the Today page, "Profile" on the Mine page, "Overview" on the Stats page.
- Usage guide and upgrade page content updated.
- The **1.0 major version stays free**; the buyout (¥5 / ¥3 launch) starts with 2.0, which is not imminent.

### v1.0.0-preview (2026-09-11, versionCode 3)

- First usable version: Microsoft To Do list/task two-way sync, calendar projection and flow-back.
- My Day lightweight workbench and basic statistics; JSON backup and encrypted handoff package.
- A single My Day widget (2*2 / 2*4, solid & translucent styles).
- Usage guide and calendar projection owner handover.

## 6. Roadmap

- **Current (v1.1.1, this release)**: recurrence mapping and round-trip fixes, occurrence advancement on completion, end conditions narrowed to "never / after N times", single-task sync failures no longer abort the whole sync.
- **2.0 (later, not imminent)**: buyout mode enabled (¥5 list / ¥3 launch); further capabilities TBD.

## 7. License

[MIT](./LICENSE)
