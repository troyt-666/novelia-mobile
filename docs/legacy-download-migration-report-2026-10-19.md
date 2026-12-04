# 旧 Novelia 下载书单迁移执行报告

日期：2026-10-19  
设备：OPPO PHN110，Android 16（serial `ce086234`）  
旧 APP：`com.example.novelia` 0.7.7（versionCode 4，targetSdk 35，非 debuggable）  
新 APP：`io.github.troyt666.jfzreader`（由 versionCode 8 更新到当前 versionCode 24）

## 结论

旧 APP 的「缓存书籍」列表共 **102 本**，全部通过 ADB + UI/logcat 拿到
`provider/novelId`，并生成、导入了一份 102 本的 `.jfzbackup`。

- 缓存完整 65 本，部分缓存 37 本。
- 来源：Syosetu 55、Kakuyomu 28、Hameln 14、Pixiv 4、Alphapolis 1。
- 导入结果：新增 85 本书、100 条暂停的整书下载意图；2 条意图与旧数据语义重复被去重；
  17 本此前已存在。
- 书架「离线」共 104 项，其中筛选「暂停」为 100 项，均为 `Sakura · 等待获取章节目录`。
- 4 本已有离线正文的书保持原状。

## 为什么没有读数据库

- `run-as com.example.novelia`：`package not debuggable`。
- 设备无 root（`su` 不存在），Shizuku 非 root 模式也只有 shell 权限，读不到
  `/data/data/com.example.novelia`。
- `adb backup -f ... -noapk com.example.novelia` 只生成 47 字节空包；target 31+
  的 Android 12+ 限制生效。

因此采用 UI 回退方案：逐行点开「缓存书籍」，读取旧 APP 自己打印的
`StorageProvider: initForNovel <provider>/<id>`，立即返回。ID 格式与新 APP 的
`NoveliaNovelKey.stableId` 完全一致，所以导入按 ID 合并，不做标题匹配。

## 旧 APP 数据安全

- 没有点击删除、全选、下载或阅读控件。
- 点开详情可能触发旧 APP 对“非手动缓存”书籍的少量自动缓存；日志显示
  `Skipping auto-release for manually cached novel`，手动缓存受保护。
- 提取前后抽查缓存章节数未下降（例如 1221/1221、40/304 等保持不变）。
- 未卸载、未清数据、未重签旧 APP。

## 产物（仓库外）

目录：`~/Documents/novelia-migration-2026-10-19/`

- `cached_books.csv`：102 本全量书单。
- `partial_cache.csv`：37 本部分缓存清单。
- `legacy-novelia-all.jfzbackup`：102 本 + 102 条暂停意图（Sakura）。
- `extraction-state.json`：原始提取数据。
- `migration-report.json`：统计与警告。
- `IMPORT.md`：导入说明和本次结果。
- `verification-*.png`：导入预览、合并结果、离线书架和暂停筛选截图。

## 代码与测试

- `tools/legacy_novelia_migration/extract_cached_books.py`：可重复的 ADB 提取脚本，
  支持指定 serial、断点续跑、`--dry-run`、`--details`。
- `tools/legacy_novelia_migration/build_backup.py`：CSV/候选/`.jfzbackup` 生成器，
  支持 `--scope all|complete|ids|none` 和 `--source sakura|gpt|youdao`。
- `tools/legacy_novelia_migration/README.md`：运行说明和局限。
- `tools/legacy_novelia_migration/tests/`：9 个 Python 用例，覆盖同名不同来源、
  重复 ID、无详情、部分缓存、失败任务和 CLI scope。
- `app/test/legacy_download_migration_test.dart`：使用虚构 fixture 验证真实导入器、
  同签名不同 ID、仅自动缓存、重复导入。
- `app/test/fixtures/legacy_download_migration.jfzbackup`：虚构测试 fixture。

实际备份还用当前仓库的 `SqliteOfflineRepository.previewBackup/mergeBackup` 加载验证：
102 本书、102 条意图、书库 102 项、全部暂停、重复导入 0 新增。

## 已知局限

- 无法区分“手动下载”和“阅读自动缓存”；37 本部分缓存由用户选择全部导入，
  启用整书意图后会继续抓后续章节。
- 只有约 15 本抓到了详情页作者/日文书名/简介；其余字段为空，打开书后由新 APP
  从服务端刷新。
- 没有迁移目录、章节 ID、正文、翻译覆盖率、进度、书签、设置和账号。
- R18 标签保留；目录可能按内容分级隐藏，但书库下载列表使用 `allowRestricted` 仍显示。
