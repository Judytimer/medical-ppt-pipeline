# 归档素材再制

## 适用范围

只有用户明确同意在新素材池耗尽后复用较早归档项目时才启用。当前正式实现只适用于已经验证 `avatar_dual_v1` 的 `ppt赶稿库`，既可补一个缺口，也可从空批次连续生产到目标数量；其他账号不能静默套用。

## 固定规则

- 多项目正式入口是 `scripts/run-archive-reissue-batch.ps1`，单项目 worker 是 `scripts/run-archive-reissue.ps1`；正式运行仍由 `scripts/start-production-run.ps1` 启动，不能直接后台启动。
- 批次总控先运行 `scripts/test-archive-reissue-capacity.ps1`，按同一来源、账本、标题和年龄规则确认剩余容量足够，再逐项生产。空批次不再要求预先存在19个项目。
- 默认候选至少归档30天，按归档目录最后修改时间从早到晚选择。
- 排除测试、备份、修复前版本和技术归档目录；归档项目必须能唯一映射到用户授权的受控旧素材根中的原 PPT。默认受控根为 `F:\医疗\10.14`、`F:\医疗\内容素材`、`F:\医疗\医护资料\input` 与 `F:\医疗\医护资料\10份样品`，不得因此扩大为整盘扫描。
- 同一账号、同一源 SHA-256 默认最多再制一次。身份写入独立 `archive_reissues` 账本，不修改常规 assignment，也不把复制件伪装成不同素材。
- 默认启用同账号近8天主题冷却：同时读取常规 assignment 与 `archive_reissues` 账本，把原题名归一为 `topic_key`，拦截同题及核心题名包含关系；容量预检还会在本批候选之间互相去重。可用 `-RecentTopicCooldownDays` 调整天数，但不得用改标题绕过。
- 原 PPT 与原归档目录只读。运行目录保存等哈希快照和全部日志；业务目录只接收新的再制项目。
- 项目标题由 `archive-reissue-title-policy.ps1` 的扩展确定性策略生成：查房、个案、病例讨论、护理、宣教、汇报、指南解读及通用医学题名都有安全变体。完整创新标题用于项目名和拼图；超过12个中文宽度单位时另生成并记录 `cover_short_title`，不再因为完整标题较长淘汰素材。新标题不修改 PPT 内页。
- 背景必须通过来源页、原图 URL 和 SHA-256 三重去重，不能复用历史背景。
- 完整执行 PhotoCraft 页数路由、1200×1600 拼图 QA、横版1200×510封面、竖版1200×1600封面、安装哈希和模板轮换验证。
- 批次从当前实际项目数开始，以“当前数+1”逐槽推进到目标数；单项失败写入独立 attempt 目录并换下一候选，成功项目不重做。每成功补一个项目，只消除父批次中的一个对应超时失败；同批其他失败仍保留为 `PARTIAL_INSTALLED`/`REVIEW`。
- 技术通过仅表示产物与格式合格，不表示医学审核或已经发布。

## 示例

```powershell
.\scripts\start-production-run.ps1 `
  -RunDir '<新运行目录>' `
  -CommandPath '.\scripts\run-archive-reissue-batch.ps1' `
  -CommandArgument @(
    '-RunDir','<新运行目录>',
    '-BatchSubfolder','待发布16',
    '-Account','ppt赶稿库',
    '-TargetProjectCount','20',
    '-MinArchiveAgeDays','30',
    '-RecentTopicCooldownDays','8',
    '-Apply'
  )
```

目标批次可以为空，也可以已有少量项目；总控只补到目标数，不重做已有项目。达到目标时幂等返回。容量不足、源映射不唯一、背景无法取得或全部候选技术失败时明确进入 `REVIEW`，不得伪造满额。
