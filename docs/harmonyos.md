# 鸿蒙开发指南

本仓库是 [caolib/kira](https://github.com/caolib/kira) 的鸿蒙 Flutter 移植分支，仓库托管在
[HelloZeroNick/kira](https://github.com/HelloZeroNick/kira) 的 `ohos` 分支（当前为默认分支）。

面向构建、修改和调试鸿蒙版本的开发者。用户使用说明见 [README](../README.md)，通用开发规范见
[development.md](development.md)。

> [!WARNING]
> 本分支只做一件事：把 kira 客户端适配到鸿蒙。
>
> - 产品功能、界面与行为以 [上游仓库](https://github.com/caolib/kira) 为准，鸿蒙侧不新增产品功能、不改变上游行为；
> - 除鸿蒙平台相关内容（`ohos/` 平台目录与鸿蒙构建产物）之外，其余代码应尽量与上游保持一致，以便后续继续同步上游；
> - 目前仅保证 HarmonyOS 目标可编译、可运行到主要流程（漫画、轻小说）。

## 环境

| 项 | 说明 |
| --- | --- |
| 鸿蒙 Flutter SDK | [CPF-Flutter/flutter_flutter](https://gitcode.com/CPF-Flutter/flutter_flutter) 的 `oh-3.47.9-dev` 分支（本机 `flutter --version` 为 `3.47.7+ohos-0.0.1-canary`） |
| DevEco Studio | 用于打开 `ohos/` 工程、配置签名、安装调试 |
| HarmonyOS SDK | 本机为 API 26；SDK 路径配置到 `DEVECO_SDK_HOME` |
| Java | 17（CI 与本地一致） |

Android / Windows 主目标仍使用 `.flutter-version` 指向的官方 Flutter，两套 SDK 并存、互不影响。

## 安装依赖

```sh
export PUB_HOSTED_URL=https://pub.flutter-io.cn
flutter pub get --enforce-lockfile
```

本地依赖源使用镜像 `https://pub.flutter-io.cn`，`pubspec.lock` 里的 hosted 依赖也钉在该镜像 URL，
本地需设置 `PUB_HOSTED_URL=https://pub.flutter-io.cn` 后再跑 `--enforce-lockfile`。
GitHub Actions 不设置镜像源，而是临时把锁文件中的 `pub.flutter-io.cn` 替换为 `pub.dev`、以
`PUB_HOSTED_URL=https://pub.dev` 安装依赖后再恢复原锁文件。

鸿蒙相关的插件依赖主要固定在 `pubspec_overrides.yaml`（`pubspec.yaml` 保持上游声明样式）：

- **CPF-Flutter 的 git fork**：`shared_preferences`、`path_provider`、`sqflite`、
  `package_info_plus`、`share_plus`、`flutter_inappwebview`、
  `flutter_inappwebview_platform_interface`、`flutter_foreground_task`、
  `cryptography_flutter`、`flex_color_picker`、`battery_plus`、`audioplayers`、
  `native_flutter_proxy` 等（含其带入的 `*_ohos` 平台实现）；
- **其他 git fork**：`url_launcher`、`file_picker`（gitcode `hellozeronick`）、
  `flutter_displaymode`（gitcode `oh-flutter`）、`connectivity_plus_ohos`
  （GitHub `HelloZeroNick/connectivity_plus_ohos`）；
- **hosted 版本固定**：`wakelock_plus`（1.3.3）；`material_ui`、`cupertino_ui` 为本地 path 包。

`permission_handler_ohos`、`wakelock_plus_ohos` 直接取自 pub 镜像（hosted），不在
`pubspec_overrides.yaml` 中。`connectivity_plus_ohos`、`permission_handler_ohos`、
`wakelock_plus_ohos` 作为平台实现插件需保留为 `pubspec.yaml` 的直接依赖，否则不会进入
Flutter 插件注册。依赖来源、分支与版本以 `pubspec_overrides.yaml` 和 `pubspec.lock` 为准，
不要手工把已覆盖的依赖改回官方 pub 版本。

## 构建 HAP

首次构建前先用 DevEco Studio 打开 `ohos/` 工程，`File` → `Project Structure` →
`Signing Configs` 勾选 `Automatically generate signature`。未配置签名时 `flutter build hap`
会提示「请通过DevEco Studio打开ohos工程后配置调试签名」。

```sh
flutter build hap --release --target-platform ohos-arm64
```

- `--target-platform` 可选 `ohos-arm64`（默认）、`ohos-arm`、`ohos-x64`。
- 无签名材料的环境（如 CI）加 `--no-codesign`，产物为 unsigned。
- 产物在 `build/ohos/hap/`：`entry-default-signed.hap` 或 `entry-default-unsigned.hap`；
  Hvigor 的原始输出在 `ohos/entry/build/default/outputs/default/` 下同名。

`ohos/build-profile.json5` 的 `signingConfigs` 入库时为空数组，**签名材料不入库**；
`ohos/local.properties` 由 flutter 自动生成（含 `hwsdk.dir`、`flutter.sdk`、
`flutter.versionName`、`flutter.versionCode`），不要手写。

## 运行与调试

```sh
flutter devices                       # 列出设备，ohos 设备 ID 形如 192.168.1.199:46992
flutter run -d <设备ID>
```

```sh
hdc list targets                      # 查看设备
hdc install <hap 路径>                 # 安装已签名的 HAP
hdc hilog                             # 查看设备日志（-x 非阻塞扫一遍）
```

`.vscode/tasks.json` 里已提供对应的 `ohos:` 任务（devices / build release / build debug /
run / install / hilog / clean），`.vscode/launch.json` 里有 `Debug - OHOS` 与 `Profile - OHOS`
调试配置，需要先填设备 ID。

## 应用图标

应用内「我的 → 外观 → 应用图标」通过 `io.github.caolib.kira/app_icon` 通道切换，鸿蒙由
`KiraAppIconChannel` 调用 `bundleManager.setAlternateIcon` 实现。备选图标在
`ohos/AppScope/app.json5` 的 `alternateIcons` 中声明，顺序必须与
`ThemeSettings.appLogoPaths` 一致（下标 0 为默认图标）。鸿蒙桌面图标须为不透明方形 PNG，
透明圆角会导致显示不符合规范，需将边角补为纯白背景。

## 通知中心

应用内「检查更新」指向 `HelloZeroNick/kira` 的 Release；「通知中心」仍走上游
`cdn.caolib.qzz.io` 的公告源，不随本仓库改动 —— 那是上游统一维护的内容，与谁发安装包无关。

## 常见问题

| 现象 | 处理 |
| --- | --- |
| `flutter pub get --enforce-lockfile` 报 `Unable to satisfy pubspec.yaml using pubspec.lock` | 本地检查 `PUB_HOSTED_URL` 是否为 `https://pub.flutter-io.cn`（须与锁文件 hosted URL 一致） |
| `Parse ohos module.json5 error: Can not found module.json5 at <pub 缓存>/<插件>/ohos/...` | 本机 pub 缓存里该插件的 `ohos/` 源码不完整：git 依赖可 `git -C <该缓存目录> checkout -- .` 恢复；hosted 依赖（如 `pub.flutter-io.cn/<pkg>-<ver>`）删掉对应版本缓存目录后重新 `pub get` 下载 |
| `请通过DevEco Studio打开ohos工程后配置调试签名` | 见上文「构建 HAP」的签名步骤 |
| `hdc install` 报 `error: failed to install bundle. code:9568320 error: no signature file` | 装的是 unsigned HAP，先签名 |
| CI 报 `ld.lld: error while loading shared libraries: libxml2.so.2` | runner 镜像必须是 `ubuntu-24.04`；Ubuntu 25.10+ 把 libxml2 的 soname 换成 `.so.16`，SDK 自带的 `ld.lld` 仍要 `.so.2` |

## 同步上游

上游代码在本地合并，不使用 GitHub 网页端自动合并（网页端没有本地 `merge.ours` 驱动配置）：

```bash
bash scripts/merge_upstream.sh            # 合并 upstream/main
bash scripts/merge_upstream.sh <ref>      # 合并指定的上游 ref
```

Windows / PowerShell 入口（内部调用 Git Bash 执行上面的脚本）：

```powershell
pwsh ./scripts/merge_upstream.ps1          # 合并 upstream/main
pwsh ./scripts/merge_upstream.ps1 <ref>    # 合并指定的上游 ref
```

脚本会把以下路径整体固定为当前分支版本，因此上游其它平台 CI、问题模板改动
以及上游删除的 `docs/persistence-and-cache.md` 都不会进入合并结果：

- `.github/workflows/`、`.github/actions/setup-flutter/action.yml`
- `.github/ISSUE_TEMPLATE/`、`.github/CONTRIBUTING.md`
- `docs/persistence-and-cache.md`

其余冲突仍按常规解决后再 `git commit`；`pubspec.yaml`、`pubspec.lock` 等依赖文件不锁定，须人工合并。

`.gitattributes` 中 `merge=ours` 仅覆盖双方都修改的共享 CI 文件
(`.github/actions/setup-flutter/action.yml`、`.github/workflows/flutter-tests.yml`)，
且要求本地已配置 `merge.ours.driver true`（脚本会自动配置）；
对「我方删除 / 上游修改」等增删类变化无效，这部分完全依赖上面的脚本清理。

## 发布

CI 只构建鸿蒙（`.github/workflows/ohos.yml`），不再有 Android / Windows 的 Actions 构建：

- 推 `v*` tag：构建 arm64 HAP，并创建/更新对应 GitHub Release，上传
  `kira-<pubspec 版本>-ohos-arm64-unsigned.hap`。资产名必须带 `+<build>` 构建号 ——
  `lib/utils/app_update.dart` 的 `_parseVersionFromName` 依赖它比较新旧版本。
- 手动 dispatch：`tag_name` 留空只产出 Actions artifact；填了版本号才创建 Release。

CI 以 `--no-codesign` 构建，产物未签名，安装或分发前需用 DevEco Studio 完成签名。

> [!NOTE]
> 项目里的 [`/release` skill](../.claude/skills/release/SKILL.md) 沿用上游多平台发布流程
> （Android / Windows / iOS、`release.yml`、`release.json` 等），不适用于本鸿蒙分支，
> **不要依赖它指导发布**。本分支发布以 `.github/workflows/ohos.yml`、本文和
> `docs/CHANGELOG_OHOS.md`（Release 正文）为准；发布前的人工确认仍须经用户明确批准。

[`release.json` 发布清单](release-manifest.md) 协议与脚本仍在仓库中，但当前没有工作流会生成它。

## 提 issue 注意事项

- 请先查看[是否已存在类似 issue](https://github.com/HelloZeroNick/kira/issues?q=is%3Aissue)，
  并确保问题属于**鸿蒙版特有问题**（即上游 / Android 版本没有该问题）。
- 与鸿蒙无关的功能问题请提到 [上游仓库](https://github.com/caolib/kira)。
