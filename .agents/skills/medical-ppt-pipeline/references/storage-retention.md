# 运行目录归档与保留期

运行目录归档采用“确定性脚本先分类、AI只审例外、显式批准后再清理”的三段式流程。AI不得枚举全盘、凭文件名判断删除，或在没有哈希证据时决定清理大文件。

## 第一阶段：只读规划

使用 `scripts/new-storage-retention-plan.ps1`。脚本读取运行摘要和Runner状态，按目录结构统计输入快照、运行拼图副本、封面副本、失败重试、原始背景、传输包和小型记录，输出：

- `storage-retention-plan.json`：全部运行目录和分组统计；
- `ai-review-items.json`：只包含状态冲突、失败替换确认和交付确认等少量例外；
- `storage-retention-summary.md`：任务级汇总。

该阶段绝不移动、压缩或删除文件。

```powershell
& scripts/new-storage-retention-plan.ps1 `
  -OutputDir '<独立审计目录>' `
  -MinRunAgeDays 7 `
  -RetryRetentionDays 3
```

## 第二阶段：脚本复验

只有状态为 `INSTALLED`、超过保留期的分组才能进入复验。输入快照必须核对清单中的唯一源路径与 SHA-256；运行拼图和封面必须核对业务目录已安装副本的 SHA-256；背景必须保留来源页、原图地址和哈希记录；传输包还要有交付确认。任一证据缺失都进入 `AI_REVIEW_*`，不能自动清理。

## 第三阶段：显式执行

清理脚本必须读取锁定的计划哈希、逐项重新验证证据，并要求显式 `-Apply`。默认只生成计划。源素材库、`医疗拼图\待发布`、`医疗拼图\归档`、中央注册表及仍处于 `REVIEW`/`PROCESSING` 的运行目录永远不属于自动清理目标。

当前执行器为 `scripts/invoke-storage-retention-cleanup.ps1`。它只删除已安装且超过保留期的运行副本：输入快照必须与清单源文件 SHA-256 一致；拼图必须与唯一业务成品 SHA-256 一致；`retry-discarded` 只处理AI已确认替换完成的运行，PPTX还必须能在中央注册表找到等哈希源。脚本保留 JSON、日志和 Markdown，不删除整个目录。

先 dry-run，审核 `cleanup-preflight.json` 后才能使用相同计划追加 `-Apply`。

长期保留的最小记录包括：源路径与源 SHA-256、业务输出路径与输出 SHA-256、背景来源与哈希、布局/页数、QA结论、注册表身份、执行器和异常摘要。纯文字记录不能替代唯一源 PPT 或业务成品。
