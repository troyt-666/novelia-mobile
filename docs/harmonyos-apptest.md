# 鸿蒙内部测试分发

JFZ Reader 使用现有国内开发者账号的 AppTest 内部测试。APP ID 为
`6917616114030016453`，包名固定为 `io.github.troyt666.jfzreader.hm`。
“内部测试”群组目前只有账号本人。

## 命令行发布

`app/tool/harmony_apptest.py` 使用华为官方 Connect / Testing API。
2026-09-18 已用第 20 版跑通本机构建、发布签名、API 上传、内部群组绑定和提交，
并实际验证重复执行只查询既有版本，不会再次上传或创建版本。

### 首次配置

在 AGC「用户与访问 → API 密钥 → Connect API → Service Account」创建
开发者级服务账号，角色为 **APP 管理员**。提交测试版本接口要求该角色或管理员，
仅运营角色不能提交。该权限包含应用管理能力，并不限于 AppTest 上传。

将下载的 JSON 凭据保存在仓库外：
`~/development/jfzreader-signing/agc-service-account.json`，权限设为 `600`。
脚本拒绝使用仓库内或对其他用户开放的凭据文件。不要把密钥内容贴进终端命令、
提交到 Git 或写进发布日志。

运行环境使用 Python 3.11+、Node、Java 和现有 HarmonyOS SDK，无额外 Python 依赖。
Node 在内存中生成 Service Account 的 PS256 JWT；每次调用自行认证，无需网页登录。

### 发布步骤

递增 `app/pubspec.yaml` 和 `app/ohos/AppScope/app.json5` 的构建号，然后在 `app` 目录：

```sh
source ~/development/harmony-env.sh
python3 tool/harmony_apptest.py build
python3 tool/harmony_apptest.py groups
```

准备一份 UTF-8 更新说明文件。以第 20 版为例：

```sh
python3 tool/harmony_apptest.py publish \
  --package build/apptest-20/JFZ-Reader-1.0.0-20-AppTest.app \
  --notes-file build/apptest-20/release-notes.txt \
  --group 内部测试
```

命令执行：核验发布包 → 查询现有内部群组 → 上传 APP → 等待包解析 →
创建邀请测试版本 → 继承应用介绍并更新说明、群组和期限 → 回读核对 → 提交。
默认测试期限为当天起 90 个自然日，不生成公开链接，不额外发送通知，
不执行正式上架自检。凭据可通过全局参数 `--credentials /仓库外/凭据.json` 指定。

返回“AGC accepted submission”只说明提交已接受，华为预审和生效仍需等待。
可独立查询版本状态：

```sh
python3 tool/harmony_apptest.py status
python3 tool/harmony_apptest.py status --version-id 测试版本ID
```

实测版本列表的 `state` 可能在提交后仍返回 `7`（准备提交），而版本详情已经
返回 `releaseState: 12`（预审中）。命令会额外读取详情，以详情中的状态显示
中文结果，不能仅用版本列表判断是否提交成功。

`build/apptest-<构建号>/publication.json` 保存包哈希、群组、测试期限和各阶段结果。
相同输入重跑会复用已确认的上传、软件包和测试版本；已提交的版本只查询状态。
网络中断导致某次修改结果不确定时，脚本停止并保留 `pending`，不会盲目重发。
此时先在 AGC 对照包名、版本号、版本 ID 核实结果，再修正本地状态；不要直接
删除状态文件后重发。包名、构建号、签名 Profile 或群组不匹配时拒绝发布。

签名密码由 Java 进程从本机文件读取，不放入进程参数；API JWT、上传临时凭据和
完整应用联系信息不输出到日志。上传过程中不跟随重定向。

离线回归验证：

```sh
python3 -m unittest discover -s tool -p 'test_harmony_apptest.py' -v
```

覆盖重复提交、网络结果不确定、输入变化、API 业务错误、内部群组选择、
错误包、更新说明继承和提交前远端信息核对。

官方文档：[Testing API 指南](https://developer.huawei.com/consumer/cn/doc/doccenter-submission/agc-help-test-api-guide-0000002236015562)、
[服务端授权](https://developer.huawei.com/consumer/cn/doc/doccenter-submission/agc-help-connect-api-obtain-server-auth-0000002271134661)、
[提交测试版本](https://developer.huawei.com/consumer/cn/doc/doccenter-submission/agc-help-test-api-submit-test-version-0000002236201334)。

## 网页发布（备用）

1. 递增 `app/pubspec.yaml` 和 `app/ohos/AppScope/app.json5` 的构建版本号。
2. 在 `app` 目录生成未签名 APP：

   ```sh
   source ~/development/harmony-env.sh
   python3 tool/flutter_harmony.py build app --release --no-codesign
   ```

3. 用发布证书和发布 Profile 签名整个
   `build/harmony/app/build/ohos/app/ohos-default-unsigned.app`。
   工具为 `$DEVECO_SDK_HOME/default/openharmony/toolchains/lib/hap-sign-tool.jar`，
   使用 `sign-app -mode localSign`、`-signAlg SHA256withECDSA`、
   `-compatibleVersion 18`，并传入 `-appCertFile`、`-profileFile`、
   `-keystoreFile`、`-keyAlias`、密码、输入与输出路径。
   完成后用同一工具的 `verify-app` 验证输出 APP。
4. AGC → JFZ Reader → 软件包管理，上传签名 APP，使用场景选择“仅测试”。
5. 应用测试 → 测试版本列表 → 创建测试版本，选择“邀请测试”和新包；
   填写测试时间、简短更新说明，软件包加密选择“加密（推荐）”。
6. 选择“内部测试”群组并发送测试通知，点击“保存”并确认。
   以列表实际状态为准，等到“测试中”后再在手机安装。

不要拆出 HAP 签名后重新压成 APP：这种包缺少外层 APP 签名，AGC 会报 991。
2026-09-15 已确认直接签名原始 APP 的 `1.0.0（18）` 包上传成功。

## 本机签名材料

材料在仓库外的 `~/development/jfzreader-signing/harmony-release/`：
`jfzreader-release.p12`、`jfzreader-release.cer`、`jfzreader-release.p7b`
及 `keystore-password.txt`。别名为 `jfzreader-release`。
密码由本机脚本读取，不写入命令历史、日志或仓库。
华为证书“JFZ Reader Release”和 Profile“JFZ Reader AppTest”有效期至 2029-09-15。
绑定设备的调试签名配置与这套发布材料分别保存。

## 手机安装和后续更新

首次在手机打开华为测试邀请邮件，点“前往 AppTest 查看”，按提示安装 AppTest、
使用受邀华为账号接受邀请并安装 JFZ Reader。后续新版通过 AppTest 更新，无需 USB。
本地调试安装与 AppTest 发布包的 app-identifier 不同，手机已出现覆盖安装失败。
第 19 版提供“设置 → 备份与恢复”。原安装已经同签名升级并导出完整备份，
且在独立测试安装中验证恢复、重复导入和进度冲突合并。
等手机 AppTest 中出现可安装的 `1.0.0（19）` 后，再卸载原安装、安装 AppTest 版，
导入 Download 中的完整备份并重新登录。不要先安装不含恢复功能的第 18 版。
迁移验证详情见[阅读数据备份](reader-backups.md)。

测试期限和已安装测试包的使用期限都有限制：测试时间最长 90 天，
安装后的测试包最多使用 90 天。到期前发布并在手机更新新版；仅延长后台时间
不能替代更新已安装的旧包。

隐私政策使用[项目公开文档](https://github.com/troyt-666/novelia-mobile/blob/main/docs/privacy-harmonyos.md)。
应用分类为“阅读与工具书”，主标签“小说”。

2026-09-15 23:31，`1.0.0（18）` 已提交内部测试发布。列表显示内部组、邀请量 1、
“自检中”，状态仍为“准备提交”；页面提示自动预审通常需要 30–40 分钟。
当时尚未确认“测试中”，也未验证手机安装。

2026-09-16 再次查看时，第 18 版已显示“应用上架审核通过”，下载次数为 2，
安装设备量为 0；列表状态仍显示“准备提交”，因此最终可安装性以手机 AppTest 为准。

2026-09-16 约 01:34，`1.0.0（19）` 已提交到同一个内部测试组，邀请成员 1 人，
开启测试通知，测试截止时间为 2026-12-14 23:59:59。测试版本 ID 为
`2040288235124484416`。更新内容为备份恢复、记录合并、可选离线正文和启动章节修复。
发布包签名与本地校验通过，AGC 已解析并接受该包；提交后进入自动预审，
页面提示通常需 30–40 分钟。此时尚未确认第 19 版可在手机安装，也未卸载原安装。

华为说明：[发布测试版](https://developer.huawei.com/consumer/cn/doc/doccenter-submission/agc-help-apptest-release-testapp-0000002292711385)、
[邀请测试用户](https://developer.huawei.com/consumer/cn/doc/doccenter-submission/agc-help-apptest-invite-testuser-0000002258071224)。

2026-09-18 再次查看，第 19 版显示“应用上架审核通过”“上架自检通过”，
下载次数 2，安装设备量 1；列表状态仍为“准备提交”。
第 20 版包含文库小说详情分页评论，已构建并完成发布签名校验：
`JFZ-Reader-1.0.0-20-AppTest.app`，13,450,690 字节，SHA-256：
`37e39437cf9629d913006e27bad23aeaf9e1b1e5afbf0f5964c2c2b363015d5b`。

2026-09-18 约 06:53，通过命令行上传并提交第 20 版，测试版本 ID 为
`2041901103724947776`，软件包 ID 为 `2041900584864353856`。
已回读确认构建号、更新说明和唯一绑定的“内部测试”群组（1 人），软件包加密开启。
测试结束时间为 2026-12-16 23:59:59（北京时间）。
提交接口返回成功，版本详情先显示“预审中”，随后进入“正在审核”，
尚未验证手机实际更新安装。相同接口确认第 19 版为“正在测试”。
用同一条发布命令再次执行，脚本报告已提交，只查询原版本，没有产生重复版本。
服务账号凭据已保存在上述仓库外路径；下载目录中的原文件也限制为仅当前用户可读写。

2026-09-18 约 11:13，使用同一命令行流程提交 `1.0.0（21）`，修复文库 R18
男性向和女性向筛选、请求登录状态及凭据过期刷新，并补充访问权限提示。
发布源码标签为 `v1.0.0+21`，提交 `9142848`；修复提交为 `c6145ed`。
测试版本 ID 为 `2042032117323458880`，软件包 ID 为 `2042031592750191616`。
发布签名包 `JFZ-Reader-1.0.0-21-AppTest.app` 为 13,450,055 字节，SHA-256：
`dbaa98a527f4c5af882f8518a4b0df69abb02112aefce535b35bd6b9de5c2707`。
签名、发布 Profile、包名和构建号校验通过；只绑定原有“内部测试”群组，成员 1 人，
未创建公开邀请链接或额外发送通知，测试截止时间为 2026-12-16 23:59:59（北京时间）。
AGC 已接受提交，详情回读为“预审中”（`releaseState: 12`）；这不代表已可在手机更新。

同版未签名 HAP 已附在
[GitHub Release](https://github.com/troyt-666/novelia-mobile/releases/tag/v1.0.0%2B21)，
从本次新建的未签名 APP 内提取，避免误用旧的独立 HAP 输出。
HAP 为 28,359,640 字节，SHA-256：
`66857f17a3033799cfbf34ae1daaa0d9d2643934f28d108035a23d47dec2c968`，
与 GitHub 附件摘要一致；签名工具确认无 HAP 签名块。
本次通过 390 项 Flutter 回归、静态检查、macOS 原生虚构数据流程和 10 项发布工具测试。
未启动 Android 模拟器，也未执行鸿蒙真机更新安装。

## 2026-09-25 · 第 22 版离线修复

`1.0.0（22）` 的源码标签为 `v1.0.0+22`，提交 `66d36e1`；离线修复提交为
`d6e463f` 和 `c7a0eeb`。本版移除本机数据的联网验证限制，修复离线续读与下载
列表回退，持久保存网文和文库插图，并补齐文库下载管理、容量统计、备份及本机
收藏/阅读历史列表快照。详细验证见[离线复查](offline-audit-2026-09-24.md)。

2026-09-25 约 03:54（北京时间），AppTest 接受第 22 版提交。测试版本 ID 为
`2046884154167037504`，软件包 ID 为 `2046883607481454144`。详情回读为“预审中”
（`releaseState: 12`），尚未验证手机实际更新。沿用“内部测试”群组（1 人），
未创建公开邀请链接或额外发送通知，测试截止为 2026-12-23 23:59:59（北京时间）。

随后回读确认“应用上架审核通过”，状态已变为“正在测试”（`releaseState: 0`）。
本次只验证后台发布状态，未在用户手机执行更新安装。

签名 APP `JFZ-Reader-1.0.0-22-AppTest.app` 为 13,567,337 字节，SHA-256：
`974276f9a9a86e706f09c920adbee09262f6cfef18b749c4987ee73d2f4468f1`。
包名、版本、发布证书及 AppTest Profile 校验通过。

从同次新建的未签名 APP 提取的 `JFZ-Reader-v1.0.0+22-harmony-unsigned.hap`
为 28,589,124 字节，SHA-256：
`fcafc3964e6539b04ad8531b147990a58ab3b0921797aaca954e502c5afada72`。
签名工具确认没有 HAP 签名块，GitHub 附件摘要与本地相同。

发布前通过 418 项 Flutter 回归、静态检查、macOS 原生断网图片与备份恢复流程、
7 项版本/产物检查及 10 项 AppTest 发布工具测试。鸿蒙 release 构建和发布签名已
完成，没有操作用户设备的安装或数据。

AppTest 提交成功后，推送 `v1.0.0+22` 启动
[GitHub 发布流程](https://github.com/troyt-666/novelia-mobile/actions/runs/36051286292)。
全部检查、Android 签名 APK、iOS 未签名 IPA、macOS DMG、附件上传及更新源部署
均成功。[第 22 版 Release](https://github.com/troyt-666/novelia-mobile/releases/tag/v1.0.0%2B22)
包含上述三个平台与鸿蒙未签名 HAP 共四个附件。

已回读公开的 `latest.json`、AltStore 源和 Sparkle appcast，均为 `1.0.0（22）`；
下载地址、文件大小和 SHA-256 与 GitHub 附件一致，macOS 更新包含 Sparkle 签名。
Android APK 为 66,114,880 字节，SHA-256：
`5406ae1f20bd1afd7a450e4c9c3a0f454d83cd172c571577ca55ebf5c95512a3`；
iOS IPA 为 10,468,081 字节，SHA-256：
`d6e1750bad6f1d3e32751602afe689af9e192ef50cb0e59effb219be37335433`；
macOS DMG 为 28,275,934 字节，SHA-256：
`be3551c6cf628a4fe42d37b0a41de4af52a415ee4d9fa1ffcd7c73ad074ab07f`。


## 2026-09-25 · 第 23 版书架与阅读响应优化

`1.0.0（23）` 的源码标签为 `v1.0.0+23`，发布提交 `203cecd`，性能修复提交
`b79d3a0`。书架不再逐本恢复完整目录，打开下载书籍只读取目标书的本地内容，
未变化的目录不再反复重写。实测范围与残余短尖峰见
[真实文章的 Mac 原生测试](reader-real-content-macos-2026-09-25.md)。

2026-09-25 约 14:06（北京时间），AppTest 接受第 23 版提交。测试版本 ID 为
`2047192342204539264`，软件包 ID 为 `2047191796492058304`。沿用原有“内部测试”
群组（1 人），软件包加密开启；未创建公开邀请链接或额外发送通知。测试截止
时间为 2026-12-23 23:59:59（北京时间）。提交后详情先为“预审中”，随后进入
“正在审核”。再次回读确认“应用上架审核通过”，状态为 **“正在测试”**
（`releaseState: 0`）；未在用户手机执行安装或更新。

签名 APP `JFZ-Reader-1.0.0-23-AppTest.app` 为 13,571,197 字节，SHA-256：
`66bc4bbf46432b65c40d00f939f4bab6256958cce7aa3792d2a42c4af649e7e6`。
包名、构建号、release 模式、发布签名和 AppTest Profile 校验通过。

从同次未签名 APP 提取的 `JFZ-Reader-v1.0.0+23-harmony-unsigned.hap`
为 28,621,892 字节，SHA-256：
`9a56bc4afd2d47d790125c27c58ebee07f4a2776481708e1e0f4c2e6ada2c250`。
签名工具确认不含 HAP 签名块，GitHub 附件摘要与本地一致。

发布前完整通过 **421 项 Flutter 回归**与 **10 项 AppTest 工具测试**。
鸿蒙测试版提交成功后，推送标签启动
[GitHub 发布流程](https://github.com/troyt-666/novelia-mobile/actions/runs/36101408074)，
[第 23 版 Release](https://github.com/troyt-666/novelia-mobile/releases/tag/v1.0.0%2B23)
使用本次更新说明。


该流程全部成功：云端静态检查与回归、Android 签名 APK、iOS 未签名 IPA、
macOS DMG、附件上传和更新源部署均完成。Release 现含上述三个平台及鸿蒙
未签名 HAP，共四个附件。

已回读公开的 `latest.json`、AltStore 源和 Sparkle appcast，全部为 **1.0.0（23）**。
下载地址、大小和 SHA-256 与 GitHub 附件一致；Sparkle 更新签名与大小字段存在且
对应本版 macOS DMG。验证没有涉及用户设备安装。

`JFZ-Reader-v1.0.0+23-android.apk` 为 66,114,880 字节，SHA-256：
`f42e934aaa426a15011df75f8ea3406510e1631f7498b663c6e27746825d4269`。

`JFZ-Reader-v1.0.0+23-ios-unsigned.ipa` 为 10,479,829 字节，SHA-256：
`ff78892a024cf505e089f6dae7274c81bd34c195db45c50ca496e7e50ca1247a`。

`JFZ-Reader-v1.0.0+23-macos.dmg` 为 28,299,109 字节，SHA-256：
`8cb3bdcaf3d1665c70445e30ab817e9341937b828bd41d476a43893bf2ddd101`。

## 2026-10-08 · 第 24 版评论服务迁移修复

`1.0.0（24）` 的源码标签为 `v1.0.0+24`，发布提交 `82e25bb`，评论修复提交
`93a69fd`。适配网站迁移到独立服务后的评论 API，恢复网络小说和文库小说的
评论、回复、分页及时间解析，详见[评论服务迁移修复](comment-service-migration-2026-10-08.md)。

约 04:01（北京时间），AppTest 接受第 24 版提交。测试版本 ID 为
`2056310307449507392`，软件包 ID 为 `2056309785879404928`。沿用原有“内部测试”
群组（1 人），软件包加密开启，未创建公开邀请链接或额外发送通知。
测试截止时间为 2027-01-05 23:59:59（北京时间）。提交后详情从“预审中”进入
“正在审核”，随后确认“应用上架审核通过”，状态为 **“正在测试”**（`releaseState: 0`）。

签名 APP `JFZ-Reader-1.0.0-24-AppTest.app` 为 13,569,960 字节，SHA-256：
`45abc5224d547f0845ad7552ffa0767e56d5655dbdd23762a6e42693dd6db790`。
包名、构建号、release 模式、发布签名和 AppTest Profile 校验通过。

从同次未签名 APP 提取的 `JFZ-Reader-v1.0.0+24-harmony-unsigned.hap`
为 28,621,892 字节，SHA-256：
`bd7823d345018270cf7762d3501aa91f75f2f2ffce710c2526838a2509f24848`。
签名工具确认不含 HAP 签名块，GitHub 附件摘要与本地一致。

发布前通过 **424 项完整 Flutter 回归**、**10 项 AppTest 工具测试**和静态检查。
修复后的 Dart 网关匿名读取真实文库及网络小说的前两页均成功。
本次没有执行用户手机更新安装或各平台原生 UI 验证。

鸿蒙提交成功后，推送标签启动
[GitHub 发布流程](https://github.com/troyt-666/novelia-mobile/actions/runs/37678974316)，
[第 24 版 Release](https://github.com/troyt-666/novelia-mobile/releases/tag/v1.0.0%2B24)
全部流程成功：云端检查、Android 签名 APK、iOS 未签名 IPA、macOS DMG、
Release 附件上传及更新源部署均完成，共四个附件。

已回读公开 `latest.json`、AltStore 源和 Sparkle appcast，全部为 **1.0.0（24）**。
下载地址（规范化 URL 编码后）、大小和 SHA-256 与 GitHub 附件一致；
Sparkle 签名和文件大小对应本版 DMG。

`JFZ-Reader-v1.0.0+24-android.apk` 为 66,114,880 字节，SHA-256：
`53ace55659b2213a5e3ccb9a427f396995bc94f26372fccbe5bd35032b6951dc`。

`JFZ-Reader-v1.0.0+24-ios-unsigned.ipa` 为 10,477,419 字节，SHA-256：
`ad19c98f3ec3b804ce517a2d025dbbd944b2eb3a7325a5fa014d406f3aa73b20`。

`JFZ-Reader-v1.0.0+24-macos.dmg` 为 28,296,260 字节，SHA-256：
`d1fbcc943914aee2177c2c11a38c665595e6ed9f7c1a7094df94c125b67c9003`。

## 2026-11-15 · 第 25 版阅读与大书库性能修复

`1.0.0（25）` 的应用源码标签为 `v1.0.0+25`，发布提交为 `9b54596`，
修复提交为 `5c38829`。本版合并重复的前台恢复同步，在阅读和目录打开期间延后
书架刷新，将书架及章节缓存读取、解码和校验移到后台，并暂停被覆盖的下载管理页
轮询。密集翻页的进度落盘使用 500ms 静默窗口、最长 2 秒间隔；退出、切后台和
明确的章节／书签跳转立即保存。数据库迁移至版本 11，增加章节复合索引；同时
减少目录、书签和下载恢复的重复计算，并防止过期的异步结果覆盖新状态。

发布包从该提交的干净源码快照构建，所有受 Git 管理的文件与同提交的独立检出
逐字节一致；未包含工作区中原有的旧书单迁移工具、测试和个人迁移材料。
独立检出的 **451 项 Flutter 回归**、静态检查和 **10 项 AppTest 工具测试**通过。
原工作区另有两项既存迁移测试，总数为 453。本轮没有操作用户手机或采集鸿蒙
真机帧率；此前 Mac 调试测试的耗时不代表鸿蒙发布版的实际表现。

2026-11-15 20:47 UTC 左右，AppTest 接受第 25 版提交。测试版本 ID 为
`2084599670381749568`，软件包 ID 为 `2084599136144882496`。沿用原有“内部测试”
群组（1 人），软件包加密开启，未创建公开邀请链接或额外发送通知。测试期限为
2026-11-15 08:00:00 UTC 至 2027-02-13 07:59:59 UTC。
随后审核意见回读显示“应用上架审核通过”；`releaseState` 仍返回 `7`，因此只确认
提交和审核结果，不据此宣称已经完成手机更新或确认 AppTest 端可安装。

签名 APP `JFZ-Reader-1.0.0-25-AppTest.app` 为 13,575,661 字节，SHA-256：
`d7451122fb1078b343c2998148bc23fa5640da8695444a1106fb29f4e934051a`。
包名、构建号、release 模式、发布签名和 AppTest Profile 校验通过。

从同次未签名 APP 提取的 `JFZ-Reader-v1.0.0+25-harmony-unsigned.hap`
为 28,621,968 字节，SHA-256：
`764accc9667e2d83501c5fdc6f009cb8c4d3f78b43589e0c9313ac3a6ae1a75b`。
签名工具确认不含 HAP 签名块，GitHub 上传后的附件摘要与本地一致；包内 Dart AOT
也确认包含新章节索引和进度合并实现。

[第 25 版 GitHub Release](https://github.com/troyt-666/novelia-mobile/releases/tag/v1.0.0%2B25)
已创建。初次发布任务因 GitHub 停用 `macos-14` 而取消 Apple 构建；按照
[官方迁移公告](https://github.com/actions/runner-images/issues/13518)，在主分支提交
`ef76cb3` 中将两个 Apple 任务切换到 `macos-15`。随后通过 `workflow_dispatch`
启动[修正后的发布流程](https://github.com/troyt-666/novelia-mobile/actions/runs/43760478171)，
其应用检出仍指向同一个 `v1.0.0+25` 标签。

修正后的发布流程全部成功：云端检查、Android 签名 APK、iOS 未签名 IPA、
macOS DMG、Release 附件上传及 GitHub Pages 更新源部署均完成，共四个附件。
2026-11-15 21:03 UTC 回读 `latest.json`、AltStore 源和 Sparkle appcast，全部为
**1.0.0（25）**；下载地址、大小和 SHA-256 与 GitHub 附件一致。

另下载 Android、iOS、macOS 产物核对文件哈希；Android APK 发布签名校验通过，
证书不是 Android Debug；iOS 主应用无签名且包名／版本号正确；macOS DMG 的
Ed25519 更新签名通过仓库内固定公钥验证。

| 安装包 | 字节数 | SHA-256 |
| --- | ---: | --- |
| `JFZ-Reader-v1.0.0+25-android.apk` | 66,131,268 | `c608a49893e5f821a59cba680878ec33ade01f2022c1bab2e357c36fb56dbe0b` |
| `JFZ-Reader-v1.0.0+25-ios-unsigned.ipa` | 10,475,028 | `68ba271c468b71dec0040153268591087d4f91ffe2e259641ffab403439ec2bc` |
| `JFZ-Reader-v1.0.0+25-macos.dmg` | 28,302,845 | `2b07c3dd5eb3e53bf9661b41fcc8e215ea50cfd07c2f52bdfc7a2220a27e681d` |

## 2026-12-10 · 第 26 版全仓审计修复、架构重构与四端云端发布

`1.0.0（26）` 的应用源码标签为 `v1.0.0+26`，发布提交为 `38bac1f`（审计修复提交 `a9406a3`，架构重构提交 `cce593c`，新增鸿蒙云端发布流程提交 `de5501c`）。本版修复文库 EPUB WebView 清洗/CSP/ZIP 炸弹与根重建 GitHub 更新请求风暴、适配上游登录直接返回 JWT 及 404 错误映射与论坛评论 `authorBlocked`/匿名回退、收口 iPhone Duo 阅读器布局与多项 SQLite/分页性能瓶颈，并将 HTTP 传输层、SQLite 仓储、应用入口、阅读器与发现页拆解为模块化结构。

发布前本地通过 **462 项 Flutter 回归**、`flutter analyze`、**10 项旧书单迁移工具测试**及 **10 项 AppTest 发布工具测试**；云端 `CI`（[#48686761783](https://github.com/troyt-666/novelia-mobile/actions/runs/48686761783)）全部通过。本轮未在手机真机执行更新安装或采集鸿蒙真机帧率。

首次通过 GitHub Actions `macos-15`（Apple Silicon）云端完成鸿蒙发布构建与签名：工具链使用私有仓库 `troyt-666/harmonyos-toolchain` 托管的官方 `Command Line Tools 26.0.0.821 (mac-arm64)`（校验固定 SHA-256）与固定版本的 `CPF-Flutter/flutter_flutter`（`3.44.9+ohos-0.0.1-canary1`，提交 `39285df7`）。

2026-12-11 04:52 UTC，云端任务 [#48714787035](https://github.com/troyt-666/novelia-mobile/actions/runs/48714787035) 完成第 26 版 AppTest 提交，AGC 已接受提交。测试版本 ID 为 `2102963162918687360`，软件包 ID 为 `2102962748932532992`。沿用原有“内部测试”群组（1 人），软件包加密开启，未创建公开邀请链接或额外发送通知；测试期限为 2026-12-11 00:00:00 UTC 至 2027-03-10 23:59:59 UTC。当前回读 `releaseState` 为 `7`、`reviewState` 为 `1`，等待华为后台预审与生效，尚未验证手机端实际更新安装。

签名 APP `JFZ-Reader-1.0.0-26-AppTest.app` 为 13,616,092 字节，SHA-256：
`cf1add47f371f95326c894eb76b244ce88c3d984481d0740e57e79b3ea0cb0df`。
包名、构建号、release 模式、发布签名和 AppTest Profile 校验通过。

从同次未签名 APP 提取的 `JFZ-Reader-v1.0.0+26-harmony-unsigned.hap` 为 28,704,260 字节，SHA-256：
`2250a7cb038ef0c3879c71cdbcdbb77ac0f2a2f79cf698b6a31a085b6a5bfe9d`。
签名工具确认不含 HAP 签名块，并已由同一流程附加上传至 [第 26 版 GitHub Release](https://github.com/troyt-666/novelia-mobile/releases/tag/v1.0.0%2B26)。

Android、iOS 与 macOS 主产物由 [发布流程 #48686762023](https://github.com/troyt-666/novelia-mobile/actions/runs/48686762023) 构建上传并部署 GitHub Pages 更新源；已回读公开 `latest.json`、`appcast.xml` 与 `altstore-source.json`，全部为 **1.0.0（26）**，下载地址（含 `%2B` 编码）、大小和 SHA-256 与 Release 附件一致。

| 安装包 | 字节数 | SHA-256 |
| --- | ---: | --- |
| `JFZ-Reader-v1.0.0+26-android.apk` | 66,491,804 | `d96a8abe3586cf4ca3a76f44795550804bc461ad014aedcad29aa78830b374a7` |
| `JFZ-Reader-v1.0.0+26-ios-unsigned.ipa` | 10,657,666 | `d6b0a571dd96162a99403fd43a79dbc942e54ef430f5c6ef44a0a6f5e4e3f41b` |
| `JFZ-Reader-v1.0.0+26-macos.dmg` | 28,379,641 | `a647573cbc4c49706a2c83d33fb35f07fed252440bd6f97e1d7024eaa12b40a7` |
| `JFZ-Reader-v1.0.0+26-harmony-unsigned.hap` | 28,704,260 | `2250a7cb038ef0c3879c71cdbcdbb77ac0f2a2f79cf698b6a31a085b6a5bfe9d` |
