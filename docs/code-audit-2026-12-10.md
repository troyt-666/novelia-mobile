# 全仓库代码审计与整治清单（2026-12-10）

基于当前仓库状态（HEAD `e563256` + 工作区未暂存改动；80 个 Dart 源文件 / 32,432 LOC、Android/iOS/macOS/HarmonyOS 原生层、`tools/legacy_novelia_migration/`、`.github/`）的源码实查记录。

**基线验证（2026-12-10）**：
- `flutter analyze`：1 处 lint（`app/lib/features/reader/reader_body.dart:404:5` `curly_braces_in_flow_control_structures`）
- `flutter test`：459/459 通过
- `python3 -m unittest discover -s tools/legacy_novelia_migration/tests`：9/9 通过

---

## 一、Batch 1：安全漏洞与 P0 严重功能/崩溃 Bug

### 1.1 文库 EPUB WebView 安全（XSS / CSP 绕过 / ZIP 炸弹）
- [x] **HTML5 清洗与 DOM 注入 CSP + nonce**（`app/lib/features/wenku/wenku_epub_document.dart:242-326, 388-405`）
  - 原实现用 `XmlDocument.parse` 仅按大小写敏感删 `script`，再 `toXmlString()` 交给 HTML5 `loadHtmlString`，且 CSP 用 `script-src 'unsafe-inline'` 并靠 `html.replaceFirst('</head>', ...)` 插入。
  - 可被 `<SCRIPT>`、XML CDATA 变异 XSS（`<style><![CDATA[</style><script>...</script>]]></style>`）、`<!-- </head> -->` 注释提前命中、`</HEAD>` 大写跳过、未过滤 `<meta http-equiv="refresh">` / `<iframe>` / `<base>` / `<object>` / `<embed>` / `<form>` / `<svg><foreignObject|animate|set>` / `javascript:` URI、未校验 CSS `mediaTypes[path]` 突破引号绕过。
  - 修复：大小写无关的白名单元素/属性清洗，剥离注释/CDATA/PI/危险标签与协议，校验 `mimeType` 白名单，通过 DOM 将带随机 `nonce` 的 CSP 插为 `<head>` 首个子节点并给 `_readerScript` 加上对应 `nonce`，移除 `script-src 'unsafe-inline'`。
- [x] **WebView `onNavigationRequest` fail-closed 且禁止 `data:` 顶级导航**（`app/lib/features/wenku/wenku_reader_screen.dart:114-121`）
  - 原实现 `uri == null || uri.scheme == 'about' || uri.scheme == 'data'` 放行非法 URL 与 `data:` 顶级导航（可跳出 CSP 并保留 `ReaderBridge`）。
  - 修复：仅允许 `uri != null && uri.scheme == 'about'`（如 `about:blank`），其余一律 `NavigationDecision.prevent`。
- [x] **SVG 清洗加固**（`app/lib/gateway/novelia/novelia_illustration_loader.dart:68-92`）
  - 原实现大小写敏感，放行 `data:` URI，未禁止 `<foreignObject>` / `<animate>` / `<set>` / `<use>` 外部或脚本引用。
- [x] **真实解压字节上限防护 ZIP 炸弹**（`app/lib/features/wenku/wenku_epub_document.dart:89-109`、`app/lib/features/wenku/wenku_epub_images.dart:16, 116`）
  - 原实现轻信 ZIP 中心目录的 `file.size`（且 `archive 4.2.0` 中 `verify: true` 已注释，或启用时会先全量解压）。
  - 修复：校验实际解压输出长度并限制总展开字节与条目数，`WenkuEpubImages` 复用同一校验入口。

### 1.2 线上高频请求风暴与下载/同步死锁
- [x] **根组件重建触发 GitHub 更新请求风暴**（`app/lib/main.dart:1183-1185`、`app/lib/features/shell/settings_screen.dart:523-531`）
  - `_NoveliaReaderAppState.build` 每次分配新闭包 `onCheckForUpdate: () => widget.updateChecker!.check(widget.appVersion)`，导致常驻 `IndexedStack` 的 `_UpdateTileState.didUpdateWidget` 每次根 `setState` 都重新发起 GitHub 更新检查。
  - 修复：改为稳定方法 tear-off `_checkForUpdate`，并在 `_UpdateTileState.didUpdateWidget` 中只响应版本变化或非空切换，避免因回调引用变化重复触发。
- [x] **下载管理恢复/重试锁死 UI**（`app/lib/main.dart:980-987`、`app/lib/features/shell/download_management_screen.dart:164-196`）
  - `_manageDownload` 在 `resume`/`retry` 里 `await _synchronizeIntent(...)`，把整本书下载完成前的数分钟都占在 `_busyGroups` 里，导致无法暂停/删除/打开。
  - 修复：改为 `unawaited(_synchronizeIntent(intentId, retryFailures: true))`（与 `_downloadNovel` 第 953 行一致）。
- [x] **单图失败永久阻塞后续插图修复**
  - 文库：`app/lib/features/wenku/wenku_epub_images.dart:129-132` 把 `break;` 改为 `continue;`；
  - 网文：`app/lib/gateway/novelia/novelia_download_coordinator.dart:277` 改为记录失败继续修复其余章节（避免单张 404 永久阻断全书）。
- [x] **下载任务卡死在 `fetching`/`storing` 与异常静默吞没**（`app/lib/gateway/novelia/novelia_download_coordinator.dart:504-628`、`app/lib/main.dart:805`）
  - 把 `downloadedCopy` 与非 `NoveliaGatewayException` 异常纳入兜底失败流转，禁止任务停留在中间态。
- [x] **备份恢复后的下载意图被 `removed` 墓碑永久锁死**（`app/lib/core/database/sqlite_offline_repository.dart:193-206, 262-305`、`app/lib/core/database/backup_repository.dart:514-532`）
  - `removeIntent` 删除 `download_intents` 后遗留 `download_tasks(state='removed')`，恢复同一 `intentId` 时 `mergeBackup` 和 `reconcileIntent` 命中墓碑行跳过任务重建。
  - 修复：`removeIntent` 删除或清理关联任务（或 `mergeBackup`/`reconcileIntent` 将 `removed` 墓碑替换为新任务）。
- [x] **远端阅读历史队头阻塞 & 切号串号**（`app/lib/core/account/remote_history_sync.dart:59-111`）
  - 区分永久性 4xx 错误（移除/跳过条目）与瞬态网络/5xx 错误（停止本轮重试）；跨 `await` 校验账号 epoch/owner；先写库再更新 `_lastChapterByNovel`。
- [x] **异步 `retry()` 被当同步函数调用**（`app/lib/features/shell/novelia_shell.dart:137, 281-287`、`app/lib/main.dart:1172`）
  - `onLoginRequested` 改为 `Future<void> Function()?` 并 `await` 后再判断 `isSignedIn`。
- [x] **账号控制器并发竞争与泄漏**（`app/lib/core/account/account_session_controller.dart:40-169`、`app/lib/main.dart:128-133, 284-293`）
  - 序列化 `login`/`restore`/`logout`、`logout` 无论本地存储报错都清理内存态、合并 `_refresh` 时保留 `reportUnavailable: true`、在应用退出时 `dispose()` `AccountSessionController`；并发 401 传失败时的旧 token 避免二次刷新打爆轮转 cookie。
- [x] **评论请求误带主站 Bearer Token**（`app/lib/gateway/novelia/http_novelia_gateway.dart:338-364`、`app/lib/gateway/novelia/http_novelia_wenku_gateway.dart:201-211, 368`）
  - 结合上游评论接口核查一起修复，确保发往 `forum.novelia.cc` 或非主站域名时不泄露主站 Bearer Token。
- [x] **离线承诺修复**（`app/lib/gateway/novelia/novelia_content_coordinator.dart:307-314`、`app/lib/main.dart:1095-1121`）
  - 详情接口触发 `NoveliaRestrictedContentException` 时保留 `cachedData: _cachedDetails(outline.id)`；冷启动恢复阅读不阻塞等待在线目录超时。

### 1.3 文库 & 网文 & 列表页崩溃/状态 Bug
- [x] **文库跨 spine `onPageFinished` 进度串章 & 页 0 闪烁**（`app/lib/features/wenku/wenku_reader_screen.dart:122-124, 185-274`、`wenku_epub_document.dart:576, 659, 744-751`）
  - 将 `spineGeneration` 与初始 `fraction`/`fragment` 直接注入 HTML 脚本；`ReaderBridge` 回调带 `spineGeneration` 过滤；`applyPendingLocation` 将 `Math.floor` 改为 `Math.round`；`_showFailure` 恢复 `_controlsVisible = true`；补全 `dispose()` 及 `runJavaScript` 的 `try/catch`。
- [x] **文库插图下载大小写不一致 & 非严格 UTF-8/XML 崩溃**（`app/lib/features/wenku/wenku_epub_images.dart:21, 29, 140-166`、`wenku_epub_document.dart:338`）
  - 回写时统一小写匹配；使用 `utf8.decode(..., allowMalformed: true)`；对非 XML HTML 容错；保护 `Uri.decodeComponent` 处理字面 `%`。
- [x] **`WenkuDownloadsScreen` `setState` after dispose & `WenkuCatalogScreen._loadMore` 串查询**（`wenku_download_tile.dart:92`、`wenku_downloads_screen.dart:48-52`、`wenku_catalog_screen.dart:97-103`）
- [x] **网文阅读器越界与手势/对话框 Bug**（`app/lib/features/reader/reader_screen.dart`、`reader_controls.dart`、`reader_body.dart`、`reader_volume_keys.dart`）
  - `_items.elementAtOrNull(_windowEnd - 1)` 下界保护、`_verticalCenterId` clamp 到 `_windowEnd - 1`；
  - `_readerPointers` 在 `inactive`/`paused` 清空，修复顶层 `Listener` 与“重试”按钮冲突；
  - `ReaderBottomChrome` / `showReaderProgress` 的 `Slider.value` 做 `[0, max]` clamp；
  - `ReaderVolumeKeys` 订阅加 `onError` 且不在 `didChangeAppLifecycleState`/流回调里调 `ModalRoute.of(context)`；
  - `_IllustrationBlockViewState` 限制 `_aspectByUrl` 容量、解析尺寸后立刻取消 `ImageStreamListener`、跳过 `synchronousCall` 的 `setState`；
  - `RankingsScreen` `_genre` 不在 `_genres` 时回退；`DiscoverScreen` 排序下拉同步更新；`BackupScreen._merge` 加 `mounted` 检查；`ReaderProgressWriter.dispose()` 捕获异常防中断释放链；`passesIntegrityCheck` 改用 `rows.length == 1 && rows.first.values.first == 'ok'`；`_transaction` 防止重复 `ROLLBACK` 掩盖原始异常。

### 1.4 原生安全与稳定性、更新器、迁移脚本
- [x] **iOS `AppDelegate.swift` 备份选择器永久 `BUSY` 死锁 + 非流式 128 MB 拷贝 + 大小写 URL 校验**（`app/ios/Runner/AppDelegate.swift:41, 65-95, 183-185`）
- [x] **macOS 备份非流式拷贝 + `checkForUpdates` 返回值 + 凭证存储审查**（`app/macos/Runner/MainFlutterWindow.swift:112-190`；注：若保留 `UserDefaults` 以避开 ad-hoc 签名 Keychain 弹窗，需明确文档说明或改用应用内加密存储，并与 `release_configuration_test.dart` 协调）
- [x] **Android `ensureInstallPermission` 缺 `ActivityNotFoundException` 捕获**（`app/android/app/src/main/kotlin/io/github/troyt666/jfzreader/MainActivity.kt:99-112`）
- [x] **HarmonyOS `EntryAbility.ets` 音量键监听清理异常 + `external_links` URL 正则 + `AccountSessionStore.ets` `clear()` 删密钥**
- [x] **更新器流式长度校验与重定向前 HTTPS 检查**（`app/lib/core/platform/app_update.dart:217-245, 291-298`、`app/lib/core/platform/app_update_installer.dart:202-238`）
- [x] **迁移脚本修复**（`tools/legacy_novelia_migration/build_backup.py:267-272, 493-540, 615-645`、`extract_cached_books.py:30, 58-98, 128-137`）
  - `--scope none` 不生成意图；`0/0` 不判为完整；CSV 不把 `0` 吞成空串；移除硬编码个人 ADB 路径；`Adb.text` 检查退出码；改用 `ElementTree` 解析 XML。

---

## 二、Batch 2：近期 iPhone Duo 与阅读器布局收口

- [x] **修复 `flutter analyze` lint**（`app/lib/features/reader/reader_body.dart:403-409`）
- [x] **修复 `ReaderScreen` 布局阶段同步 `jumpToPage` 与旋转竞争**（`app/lib/features/reader/reader_screen.dart:538-599, 2166-2205`）
  - 把 `pageBreakBefore` 加入 `paginationKey`；统一 `didChangeMetrics` 与 `didChangeDependencies` 几何变更守卫。
- [x] **修复翻页模式实时调设置闪 `ReaderSkeleton` 与提前污染 `RestorableProperty`/方向/译源**（`app/lib/features/reader/reader_screen.dart:1436-1495, 1944-1964`）
- [x] **修复标准底部控制栏在弹窗打开时 4 秒自动隐藏 + 防连点双弹窗**（`app/lib/features/reader/reader_screen.dart:1739-1755, 2421-2425`）
- [x] **修复 `SceneDelegate.swift` 强引用循环、首帧几何丢失与 trait/safeArea 监听缺失**（`app/ios/Runner/SceneDelegate.swift:9-51`）
- [x] **修复 `ReaderWindowHost` & `ReaderWindow` & `ReaderSideTools`**（`app/lib/core/layout/reader_window.dart:54-58, 95, 156-234, 286-324`）
  - 校验原生 payload 类型与长度；`ReaderSideTools` 防 `capacity == 0` 负索引崩溃；`showReaderProgress` clamp `draft`。
- [x] **修复 `WenkuReaderScreen` Duo 回归**（`app/lib/features/wenku/wenku_reader_screen.dart:83-87, 628-672`）
  - `_sideTools` 在 `_loading == true` 时变更后在页面就绪时同步；
  - `WenkuReaderSettingsOverlay` 恢复宽度 clamp（`ConstrainedBox(maxWidth: 292)`）、尊重 `padding.top`、侧栏模式不硬留 `+ 72`、按 `sideSlot` 左右对齐、在 `DisplayFeatureSubScreen` 内部读取子屏 `MediaQuery`；
  - `SegmentedButton<double>` 对 `japaneseOpacity` 归一到最近合法档位防断言崩溃；
  - JS 指针事件增加左边缘返回手势避让区且不粗暴清除选区。

---

## 三、Batch 3：核心性能瓶颈优化

- [x] **消除下载管理页 400ms 全库 Isolate 轮询风暴**（`app/lib/features/shell/download_management_screen.dart:65-70, 114-162`、`app/lib/main.dart:1259-1262`）
  - 仅在存在活跃下载任务时拉取轻量下载快照，或改为变更通知驱动，空闲时零轮询。
- [x] **文库插图下载与打包移出 UI 主线程 + 消除 4× 重复 ZIP 解压**（`app/lib/features/wenku/wenku_epub_images.dart`、`wenku_epub_store.dart`、`wenku_details_screen.dart`）
  - 网络拉图在异步循环完成，Base64/XML 重写/`ZipEncoder`/校验放进 `Isolate.run`；`_setFontSize` 改用 CSS 变量 + `reflow()` 避免整章重建 WebView；`htmlForSpineAsync` 仅传当前章节及其引用资源，避免复制整本 256 MB 压缩包。
- [x] **网文分页与渲染提速**
  - 为 `ReaderSettings` 实现 `operator ==` 与 `hashCode`（`app/lib/core/model/reader_models.dart`），让 `_itemWidgets` 缓存真正生效；
  - 为 `ReaderPagination` 增加块高度缓存，并用 `TextPainter.getPositionForOffset` 替换 `O(log L)` 二分测高且避免重复测子串；
  - 滚动中工具栏隐藏时跳过每帧全量 `localToGlobal` 扫描；
  - `ReaderChapterCatalogSheet` 缓存 `_bookmarkRows` 并提升静态 `RegExp`。
- [x] **SQLite & 备份性能**
  - `app_database.dart` 在迁移前启用 `WAL` 并设置 `PRAGMA synchronous = NORMAL`；
  - `_stageBackup` 包裹在单事务中；备份导出/预览移至后台 Isolate 执行；
  - `evictCacheTo` 走 `offline_copies_lru_idx` 索引而非全表拉回 Dart 排序；补充缺失索引（`download_intents(novel_id)`、`reading_progress(updated_at_us DESC, novel_id)`、`bookmarks(created_at_us DESC, id)`）；消除 `novelDetail`、`storageSummary`、`chapterBlockCount`、`hasReadableChapterPayload` 的 N+1 与冗余 JSON 解码；`listCachedNovels` 增加 400 分块防超参数上限。
- [x] **网络复用**：`HttpNoveliaIllustrationLoader` 复用 `HttpClient` 连接池；HTTP gateway 改为 `BytesBuilder(copy: false)` + 提前检查 `Content-Length` + 超时 `request.abort()` + 总超时控制。

---

## 四、Batch 4：架构拆解、无障碍与 CI 加固

- [x] **PR CI 与发版资产 URL 加固**：新增 `.github/workflows/ci.yml` 在 PR / push 到 `main` 时运行 `flutter analyze`、`flutter test` 与 `tools/legacy_novelia_migration/tests/`；`.github/workflows/publish-release-artifacts.yml` 改为从 `gh release view --json assets` 读取真实资产下载链接传入 `.github/scripts/generate-update-site.sh`（避免 `+` 标签名手工拼接错链）。
- [x] **HTTP 公共基类抽离与阅读器预取生命周期**：新增 `app/lib/gateway/novelia/novelia_http_client.dart`（`NoveliaHttpClient` + `NoveliaJsonReader`），统一 4 个 HTTP Gateway 的连接池、总超时、`request.abort()`、流式字节上限、401 刷新与匿名回退、JSON 解析与错误映射；为 `ReaderChapterDataSource` / `_NoveliaReaderWindowSession` 补充 `dispose()` 退出取消机制。
- [x] **无障碍与排版清理**：移除 `reader_body.dart` 段落上的 `excludeSemantics: true`，保留 `zh-CN`/`ja-JP` 原生文本语义与独立书签语义；`reader_controls.dart` 的顶部/底部固定高度工具栏改为 `ConstrainedBox(minHeight: ...)` 兼容大字体。
- [x] **大颗粒巨型文件拆解 & 死代码清理**：
  - `sqlite_offline_repository.dart`（2,314 → 189 LOC）按领域拆分为 `sqlite_offline_downloads_part.dart`、`sqlite_offline_catalog_part.dart`、`sqlite_offline_state_part.dart`（与 `backup_repository.dart` 并列），并清理未使用的 `LocalStateRepository` 接口；
  - `main.dart`（1,403 → 818 LOC）抽离 `app/lib/app/app_runtime.dart`、`app_account_actions.dart`、`app_reader_launcher.dart`、`app_download_manager.dart`；
  - `reader_screen.dart`（2,642 → 667 LOC）按职责拆分为 `reader_window_part.dart`、`reader_input_part.dart`、`reader_sheets_part.dart`、`reader_views_part.dart`；`reader_controls.dart`（1,219 → 468 LOC）拆出 `reader_catalog_sheet.dart` 与 `reader_settings_sheet.dart`；
  - `discover_screen.dart`（1,210 → 754 LOC）抽离 `discover_widgets.dart`。

---

## 五、上游网站接口核查（评论 & 登录 · 2026-12-10 实测 + 上游源码核对）

已核对线上服务（`n.novelia.cc`、`auth.novelia.cc`、`forum.novelia.cc`）及上游仓库最新 `main`（`auto-novel/auto-novel@42dd7995`、`auto-novel/auth@097599b1`、`auto-novel/forum@412f111e`、`auto-novel/web-kit`）：

1. **登录与刷新（`https://auth.novelia.cc/api/v1/auth/*`）**：
   - 接口路径与字段未变：`POST /api/v1/auth/login`（JSON `{app: "n", username, password}`）、`POST /api/v1/auth/refresh?app=n`（`Cookie: refresh-token=...`）、`POST /api/v1/auth/logout`。
   - **已核实的客户端适配缺陷**：
     - [x] `POST /api/v1/auth/login` 在用户不存在时返回 **HTTP 404（`用户不存在`）**（实测确认），`refresh` 遇已删除用户亦返回 404；原 `HttpNoveliaAuthGateway._statusFailure` 仅映射 400/401/403，导致 404 误报为 `invalidResponse`。
     - [x] 上游 `login` 已直接返回 `Set-Cookie: refresh-token` + 纯文本 JWT `accessToken` 响应体（与 `@novelia/web-kit` 一致），原实现丢弃登录响应体强制多发一次 `/auth/refresh`。改为优先解析登录响应体 JWT，仅响应体为空时回退 `_refreshWithCookie`。
     - [x] 上游 `097599b1`（2026-12-05）允许 `banned` 角色登录和刷新；`decodeNoveliaAccessToken` 不限制角色枚举，兼容。
     - [x] 401 刷新竞争：`n.novelia.cc` 与 `forum.novelia.cc` 令牌失效均返回 `WWW-Authenticate: Bearer error="invalid_token"`；结合 `AccountSessionController` 传入失效旧 token 去重刷新，避免并发 401 重复刷令牌。
     - [x] `NoveliaShell._ensureSignedIn` 未 `await` `onLoginRequested`（实际绑定异步 `retry()`），导致会话恢复误判为失败。

2. **评论服务（`https://forum.novelia.cc/api/v1/external/comment/novel/{subject}`）**：
   - 接口路径与分页参数未变（实测 `web-syosetu-n8439ed` 与 `wenku-6450c50a84972153850fa9c6` 均返回 HTTP 200 JSON）。
   - **已核实的客户端适配缺陷**：
     - [x] 上游响应新增 `authorBlocked: bool`（当前登录用户拉黑作者时为 `true`，`status` 仍为 `0`），解析器需按 `hidden: status != 0 || authorBlocked` 处理。
     - [x] `forum.novelia.cc` 使用 `OptionalAccessToken` 中间件：携带过期/无效 Bearer Token 会返回 `401`（即使评论可匿名读取）。修复：401 刷新后若仍无有效令牌，对公开评论端点自动匿名重试，避免登录失效拖垮评论加载；同时未登录时不附带无效头。
