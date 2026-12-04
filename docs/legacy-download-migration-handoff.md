# 旧 Novelia 下载书单迁移交接

交接对象：DeepSeek（dsh）。日期：2026 年 10 月 19 日。

## 目标

用户在旧 Novelia Android APP 下载了很多书，希望批量提取“下载过哪些书”，并导入当前 JFZ Reader。**不迁移阅读进度，正文可以重新下载。** 优先解决网络小说书单；如果发现文库下载，单独整理，不擅自套用网络小说的转换方式。

## 项目与当前进度

- 项目：`/Users/tianqitang/Documents/github/novelia-mobile`
- Flutter 应用：`app/`
- 参考 APK：`Novelia_v0.7.7.apk`
- 旧包名：`com.example.novelia`，版本 0.7.7，target SDK 35。
- 新 APP Android 包名：`io.github.troyt666.jfzreader`，不要修改。
- 开始修改前阅读根目录 `AGENTS.md`、`app/AGENTS.md` 和 `CONTEXT.md`。
- 相关审计：`docs/apk-audit-v0.7.7.md`。
- 已检查 APK 字符串、数据库建表 SQL 和新 APP 的备份实现。尚未读取手机数据、确认真实存储位置或实现转换脚本。
- 最近一次 ADB 设备列表为空。不能据此假定后续也未连接。
- 本机 ADB：`/Users/tianqitang/Library/Android/sdk/platform-tools/adb`。

## 旧 APP 的已确认结构

以下是静态证据，不等于设备运行验证。

数据库文件名：`novelia.db`。

| 表 | 已确认字段和用途 |
| --- | --- |
| `cached_novel_details` | `provider_id`、`novel_id`、`json_data`、`update_time`、`total_chapters`；联合主键为来源和小说 ID，保存小说详情 JSON |
| `cached_chapters` | `id`、`provider`、`novel_id`、`chapter_id`、`file_path`、`timestamp`、`size`；保存章节文件索引 |
| `download_tasks` | 至少包含 `id`、`provider`、`novel_id`、`chapter_ids`、`status`、`progress`；需要实查其余列及状态含义 |
| `file_downloads` | 至少包含 `id`、`novel_id`、`title`、`filename`、`save_path`、`url`、`progress`、`status`；用于文件下载记录 |

网络小说采用数据库索引和独立章节文件。实际章节文件目录、文件格式、详情 JSON 的字段以及任务状态数值含义尚未确认。不要把猜测写成事实。

APK 包含 `/storage/emulated/0/Download`、`custom_download_path`、`setCustomDownloadPath` 和应用目录相关接口。这说明有公共下载路径及自定义路径机制，但不能证明网络小说章节存放在公共 Download 目录，也不能证明用户未修改目录。

APK 未声明 `android:debuggable=true`。虽然使用 Android Debug 证书签名，但这不等于可用 `run-as`。不要假定普通 ADB 能读私有数据。Android 12 及以上对 target 31 以上应用的 `adb backup` 有限制，不应把它当作可靠导出方案：
https://developer.android.com/about/versions/12/behavior-changes-12#adb-backup-restrictions

## 建议执行流程

1. 确认连接设备和旧 APP 的实际版本；多设备时必须显式选定 serial。先检查旧 APP 存储设置和可读取目录，再尝试只读获取数据库。
2. 若数据库可读取，导出一致快照。SQLite 可能使用 WAL，不要在写入中只复制主 `.db` 文件然后忽略 `-wal`；选择安全的备份方式或停止写入后取得一致副本。只查询副本，不修改旧 APP 数据。
3. 若权限不允许读取，明确说明障碍。不要卸载旧 APP、清除数据、重签覆盖安装或为此解锁设备。可检查系统备份是否确实包含应用数据，或使用旧 APP 自带导出。最后可通过 ADB 自动滚动下载列表获取书名，再匹配 ID；该方式需要处理滚动重复、漏项和重名。
4. 从下载任务中恢复主动下载证据，并与已缓存章节及小说详情关联。下载任务可能已被清理，缓存可能仅来自阅读，不能把任一表直接等同于完整下载书单。
5. 生成可审阅的 CSV 或 JSON：保留来源、小说 ID、书名、证据来源、任务状态、缓存章节数和待确认项。按 `(provider, novel_id)` 去重，不按书名去重。无法确定是否主动下载的条目单独列为候选，由用户筛选。
6. 将确认后的网络小说清单转为 `.jfzbackup`。不迁移进度、书签、账号、设置和正文。没有可靠翻译来源时应由用户选择，不从缓存存在情况猜测。
7. 使用项目真实导入器验证，然后验证导入后能显示书单、刷新目录并重新下载。只通过 JSON 解码不代表迁移完成。

如果拿不到数据库，先完成可用的书单导出，不要捏造小说 ID 或声称已完成可导入转换。书名匹配时把重名、来源不明和服务端已删除的条目单独列出。重新下载会访问内容服务；已下架的书可能无法恢复正文。

## 新 APP 导入契约

以交接时的代码为依据，执行前再次检查当前版本：

- `app/lib/core/backup/reader_backup.dart`：文件编解码和顶层校验。
- `app/lib/core/backup/backup_files.dart`：文件选择、保存和扩展名。
- `app/lib/core/database/backup_repository.dart`：数据库暂存校验、预览及合并，是关键验证入口。
- `app/lib/core/database/app_database.dart`：各表完整列、类型和约束。
- `app/lib/gateway/novelia/novelia_domain_adapter.dart`：服务端 ID 与应用稳定 ID 的转换。
- `app/lib/core/offline/offline_models.dart`：下载意图模型。
- `app/lib/core/backup/wenku_backup_entry.dart`：文库备份契约。
- `app/test/reader_backup_test.dart`、`app/test/support/backup_fixture.dart`：现有验证用例与示例。

当前文件为 gzip 压缩的 UTF-8 JSON，扩展名 `.jfzbackup`。顶层包含：

```json
{
  "format": "jfz-reader-backup",
  "version": 3,
  "createdAt": "合法的 UTC ISO 8601 时间",
  "includesContent": false,
  "tables": {
    "cached_novels": [],
    "cached_toc_sections": [],
    "cached_toc_chapters": [],
    "reading_progress": [],
    "bookmarks": [],
    "app_settings": [],
    "recent_searches": [],
    "download_intents": [],
    "cached_chapter_payloads": [],
    "offline_chapter_copies": []
  },
  "wenku": []
}
```

上面是结构示意，时间占位符必须替换，空表文件不包含任何书。

当前要求十个表名全部存在。每一条非空记录必须提供目标表的**全部列且不能有额外列**；可空列也必须提供键。字段值只能是字符串、数值或 null。时间戳列 `_us` 使用微秒。不要只拼出书名和 ID 就声称符合备份格式。

书单迁移主要填写 `cached_novels` 和 `download_intents`，必要时填目录表；进度、书签、设置、搜索记录和正文表保持空。ID 编码、枚举值与完整列结构应复用当前模型或依照真实导出样本实现，不能直接假定旧 ID 等于新 ID。

当前 `download_intents` 列为：`id`、`novel_id`、`intent_kind`、`chapter_id`、`translation_source`、`created_at_us`、`enabled`。`intent_kind` 为 `novel` 时 `chapter_id` 必须为 null。整书下载意图会继续获取未来章节；如果旧记录只是部分章节下载，要由用户决定是否升级为整书下载。

导入下载意图不等于正文已存在，也不保证自动重新下载已经触发。需检查现有调度和目录刷新流程，验证缺目录或禁用意图时的行为。对下载触发方式向用户说明，不默默发起大量任务。

当前备份压缩文件和解压内容均限 128 MiB，表记录总数限 250000。纯书单通常无需接近这些上限。

文库 `wenku` 记录不是网络小说下载意图，不能假设无 EPUB 内容的文库记录可以自动重新下载。若用户也需要文库书，保留卷 ID 和版本信息，并另行验证导入及下载流程。

## 交付与验收

- 可重复运行的提取及转换脚本，支持指定设备和输入数据库副本；不会修改旧 APP。
- 可审阅书单、单独的待确认清单，以及通过真实导入校验的 `.jfzbackup`。
- 简短运行说明，说明下载清单的覆盖范围、无法恢复的条目及下一步操作。
- 用虚构书名和 ID 编写测试，覆盖不同来源同名书、重复条目、无详情、仅自动缓存、失败下载任务和再次导入。
- 先用测试数据验证新 APP 的导入到下载流程，再用实际书单验证迁移结果。
- 数据库、CSV、备份和日志置于仓库外，不提交 Git。

