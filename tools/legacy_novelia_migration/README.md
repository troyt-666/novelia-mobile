# 旧 Novelia 缓存书单迁移工具

从旧 Novelia 0.7.7 的「下载管理 → 缓存书籍」读取每本书的
`provider/novelId`，生成可审阅的 CSV 和 JFZ Reader `.jfzbackup`。

- 匹配键始终是 `provider/novelId`，标题只用于展示；标题更新不会影响导入。
- 不迁移阅读进度、书签、账号、设置、正文。
- 导入的整书下载意图会被新 APP 置为**暂停**，不会自动发起大量下载。
- 所有输出放在仓库外；不要把 `extraction-state.json`、CSV、备份或日志提交进 Git。

## 前置条件

- 旧 APP `com.example.novelia` 0.7.7 已安装并登录，手机已解锁。
- `adb` 可用，USB 调试已授权。
- 新 APP 支持备份导入（`1.0.0+19` 起；当前仓库为 `1.0.0+24`）。
- 手动打开旧 APP 的「下载管理」并切到「缓存书籍」标签。

旧 APP 没有 root、不是 debuggable，Android 12+ 的 `adb backup` 也会排除
target 31+ 的应用数据。本工具走的是 UI + logcat：点开一行，读取旧 APP 自己打印的
`StorageProvider: initForNovel <provider>/<id>`，然后立刻返回。

> 打开一行可能触发旧 APP 对“非手动缓存”书籍的少量自动缓存。手动缓存的书受旧 APP
> 保护（`Skipping auto-release for manually cached novel`）。建议先在旧 APP 里记录
> 一两本书的缓存章节数，提取后核对没有下降；如发现异常立即停止。

## 1. 试运行（不点击）

```sh
python3 tools/legacy_novelia_migration/extract_cached_books.py \
  --output ~/novelia-export --dry-run
```

确认输出的书名与旧 APP 当前页面一致。多设备时加 `--serial <serial>`。

## 2. 提取

```sh
python3 tools/legacy_novelia_migration/extract_cached_books.py \
  --output ~/novelia-export
```

- 自动滚到顶部，逐行点开、读日志、返回，直到列表底部。
- `--details` 会额外保存详情页文字（更慢，且更容易触发自动缓存）。
- 中途中断后重跑同一 `--output` 会跳过已处理行；`--reset` 从头开始。
- 漏行时再跑一次即可补齐；`rows_seen` 以行内容去重，不会重复点击同一行。

## 3. 生成 CSV 和备份

```sh
python3 tools/legacy_novelia_migration/build_backup.py \
  --input ~/novelia-export/extraction-state.json \
  --output-dir ~/novelia-export \
  --scope complete \
  --source sakura
```

`--scope`：

| 值 | 含义 |
| --- | --- |
| `complete` | 只为缓存完整（`缓存章节 == 总章节`）的书生成整书下载意图 |
| `all` | 为所有读到 ID 的书生成整书下载意图（部分缓存会被升级为整书） |
| `ids` | 只处理 `--ids-file` 中列出的 ID，一行一个 |
| `none` | 只写元数据，不生成下载意图；这些书不会出现在「下载」书架 |

`--source` 是写入下载意图的翻译源：`sakura`、`gpt`、`youdao`。旧 APP 的
缓存不暴露可靠的翻译来源，必须由用户指定；不要根据缓存存在猜测。

输出：

- `cached_books.csv`：全部 ID、书名、作者、缓存章节、完整度、详情是否可用。
- `candidates.csv`：未纳入本次备份的书（部分缓存、失败任务、无 ID、来源不支持）。
- `legacy-novelia-<scope>.jfzbackup`：可导入的 gzip JSON。
- `migration-report.json`：统计和警告。

## 4. 导入新 APP

```sh
adb push ~/novelia-export/legacy-novelia-complete.jfzbackup /sdcard/Download/
```

在 JFZ Reader 中打开「备份与恢复 → 选择备份文件」，先看预览，再合并。

合并后：

1. 「书库 → 下载」会出现导入的书，状态为暂停。
2. 逐本确认翻译源和范围后，在下载管理中启用。
3. 打开一本书会从服务端刷新目录和元数据；旧标题可能随之更新。
4. 旧缓存只提供“书与 ID”的证据，不包含章节 ID 或正文，因此刷新目录后才会重新下载。

## 验证

```sh
python3 -m unittest discover -s tools/legacy_novelia_migration/tests -v
cd app && flutter test test/legacy_download_migration_test.dart
```

Dart 测试使用虚构书名/ID，覆盖：不同来源同名书、重复条目、无详情、仅自动缓存、
部分缓存、失败任务、以及重复导入。fixture 由
`tools/legacy_novelia_migration/tests/make_fixture.py` 生成。

## 局限

- 读不到旧 APP 的 SQLite 数据库，也无法判断每本书是“手动下载”还是“阅读自动缓存”；
  书单是“缓存书籍”全量，需要用户按完整度/CSV 复核。
- 不生成目录和章节记录；新 APP 打开书时刷新。
- `tags_json` 保留旧详情页标签（包括 R18）。分类目录可能按内容分级隐藏，
  但书库下载列表使用 `allowRestricted`，仍会显示。
- 旧 APP 的翻译覆盖率、章节 ID、文件路径都不在可读 UI 中，未迁移。
