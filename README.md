# MyClipboard

macOS 剪贴板历史工具，菜单栏常驻（LSUIElement）。Swift 6 + SwiftUI + GRDB/SQLite。

## 功能

- 热键唤出搜索面板，回车写回剪贴板，⇧回车只写纯文本
- 文本 / 图片 / 文件三类捕获，图片转 HEIC 存储、列表用 JPEG 缩略图
- 搜索：FTS5 trigram 分词（支持中文与子串），短于 3 字符退化为 LIKE；空格分词后词间 AND
- 固定条目（pinned）置顶，不参与清理与自动淘汰
- 收藏条目（favorite）同样不参与清理与自动淘汰，但不置顶；面板与看板可筛选「只看收藏」
- 标签：捕获时自动推理内容类型（JWT、Token、SSH、连接串、URL、邮箱、IP、UUID、颜色），也可手动打标签（⌘T）；面板按标签筛选（chips 多选 AND，或搜索框 `#标签` 语法）；移除自动标签后不再自动贴回
- 管理看板：历史浏览（可按标签筛选）与批量删除、占用统计、按时间/类型清理、手动 vacuum
- 从 Maccy 一次性导入，含从 SwiftData 变更日志恢复被条数上限删除的历史
- 忽略指定 app 的复制内容；跳过 transient / concealed（密码管理器）标记的剪贴板
- 划词翻译：全局热键（默认 ⌃⌘T）或面板内 ⌘E 唤出无焦点悬浮翻译窗，接入 OpenAI 兼容流式 API（支持智能翻译 / 纯译文 / 解释三模式）；取词优先走 Accessibility API，回退到菜单 Copy / 模拟 ⌘C 时自动暂停监听并还原剪贴板，不污染历史

## 设计背景

起因是 Maccy 唤出面板需数秒。2026-08-03 对一个实际使用的 Maccy 2.x 库（SwiftData 存储）做只读聚合查询，观察到：

- 库文件 177MB，`ZHISTORYITEM` 仅 207 条活记录
- `ZHISTORYITEMCONTENT` 共 15,370 行，其中 14,881 行（97%）的 `ZITEM` 为空，指向已删除的条目。这些行不是 SQLite free page（`freelist_count` = 3），空间不参与回收
- 图片以 `public.tiff` 未压缩内联存储：29 行合计 133MB；其中属于活跃条目的仅 8 行、37MB
- 文本类内容合计约 12MB

以上为单个库的实测数据，未验证其在其他 Maccy 用户环境中的普遍性。对应到本项目的做法：

| 现象 | 本项目做法 |
| --- | --- |
| 删除条目后内容行残留，磁盘不回收 | `content` 表对 `item` 外键 `ON DELETE CASCADE`，删除时同步删除外置 blob 文件；建库即设 `PRAGMA auto_vacuum = INCREMENTAL`，每次删除后执行 `incremental_vacuum` 与 `wal_checkpoint(TRUNCATE)` |
| 图片存未压缩 TIFF | 捕获时转 HEIC（quality 0.8）存储，写回剪贴板时转 PNG；另存一份 240px JPEG 缩略图在 `item.thumbnail` |
| 列表加载时读取完整内容 | 列表查询只读 `item` 表（含缩略图），完整内容按选中项懒加载；单条内容超 32KB 外置为文件，DB 内只存路径 |
| 磁盘占用无上限约束 | 配额计量基于 sqlite/wal/shm 文件与 blobs 目录的实际文件大小，超限在菜单栏与看板提示 |

搜索输入 80ms 防抖、预览 60ms 防抖，查询与内容读取在后台 Task 执行。捕获路径上的哈希、图片转码、写库在串行后台队列执行，不占主线程。

设计目标是在上述规模的数据下唤出面板 <100ms，该指标尚未做基准测量。

## 存储

内容按各类型数据的 SHA256 去重，重复内容只更新 `lastUsedAt`。

配额默认 1GB，默认为软配额：超限只在菜单栏与看板提示，不删数据。开启「自动淘汰」后才按 `lastUsedAt` 淘汰最旧条目，固定与收藏的条目不参与淘汰。

数据目录 `~/Library/Application Support/MyClipboard/`：`clipboard.sqlite` 与 `blobs/`。

## 构建与安装

要求 macOS 15+、Swift 6 工具链。

```
./scripts/make-app.sh
cp -R build/MyClipboard.app /Applications/
```

脚本执行 release 构建、组装 app bundle 并签名：优先使用 `$SIGN_IDENTITY` 或本机 Keychain 中的首个 `Apple Development` 证书（避免重编译后 TCC 授权失效），否则回退 ad-hoc（`SIGN_IDENTITY=-` 可强制 ad-hoc）。

图标源为 `scripts/AppIcon.svg`，`scripts/make-icon.sh` 将其渲染为 `scripts/AppIcon.icns`（经 NSImage 光栅化，不依赖 rsvg/ImageMagick）。icns 随仓库提交，改图标后手动执行一次即可。

macOS 15.4+ 对程序化读取剪贴板会反复弹确认，需在「系统设置 > 隐私与安全性 > 粘贴板」将 MyClipboard 设为「始终允许」。使用全局划词翻译还需在「系统设置 > 隐私与安全性 > 辅助功能」勾选 MyClipboard。首次启动会检测并提示。

## 快捷键

面板内：

| 键 | 行为 |
| --- | --- |
| ↑ / ↓ | 移动选中 |
| ↩ | 复制选中项 |
| ⇧↩ | 只复制纯文本 |
| ⌘1–9 | 直接复制第 N 项 |
| ⌘P | 固定 / 取消固定 |
| ⌘L | 收藏 / 取消收藏 |
| ⌘T | 编辑选中项标签（逗号分隔，Enter 保存 / Esc 取消） |
| ⌘E | 翻译选中项 |
| ⌘F | 切换「只看收藏」 |
| ⌘⌫ | 删除选中项 |
| ⌘, | 打开管理看板 |
| esc | 关闭面板 |

翻译浮窗内（默认全局热键 ⌃⌘T，可在设置页修改）：

| 键 | 行为 |
| --- | --- |
| ↩ / ⌘↩ | 阅读态复制译文并关闭（已钉住时不关闭）；编辑态提交重新翻译 |
| ⌘C | 未选中局部文本时复制整段译文 |
| ⌘1–3 / ⇥ | 切换模式（智能翻译 / 纯译文 / 解释）并重翻 |
| ⌘R | 重新翻译 |
| ⌘I | 编辑原文 |
| ⌘P | 钉住 / 取消钉住浮窗 |
| esc | 编辑态退出编辑；阅读态关闭浮窗 |

唤出热键在设置页录制，可配最多 3 组，行为相同（某组被其它 app 占用时仍有备用）。需含至少一个 ⌘/⌃/⌥ 修饰键。被系统占用的组合（如 ⌃⌘Space）注册后不会触发。

## 未实现

- 模拟粘贴到前台 app（只写回剪贴板，粘贴由用户自己按 ⌘V）
- 同步 / 多设备

## License

MIT，见 [LICENSE](LICENSE)。
