# 交给 Codex 的任务
请使用 `medical-ppt-pipeline` Skill，并先阅读 `SKILL.md`；带标题双拼再读 `references/photocraft-local.md` 和 `references/backgrounds.md`，需要回退老师软件时读 `references/tool-adapter.md`。根据用户意图选择 `technical_smoke`、`draft_save` 或 `review_publish`；内部测试不要运行内容审查。

带标题拼图优先使用技能内的本地 PowerPoint + PhotoCraft 脚本：2—30页双拼（奇数尾3页混合三拼），31—45页整份3-2三拼，46页及以上整份5拼。预检不满足或首次执行失败时再回退 `F:\医疗\DocPubAssistant.exe`，使用原生 Computer Use 与启动脚本操作。背景按PPT工程计数，每5个固定一组；新任务首背景必须与上任务尾背景的SHA-256不同。每张背景保存来源页、原图URL、许可和哈希，交付时直接列出来源页链接。存在第6、11、16……个PPT时，在该组开始前实时联网获取并验收新的无水印实拍风景图，不用AI背景，本地与回退沿用同一映射。

PhotoCraft 是用户已批准并完成基准测试的布局2执行器；除此之外不要再引入新拼图器或渲染引擎，也不要把本地成品伪称为老师软件原生成品。不修改原文件。用户未明确要求并指定公众号时，不上传任何成品；用户要求保存公众号草稿时，先读 `references/wechat-drafts.md` 并只生成 dry-run 计划，得到目标账号和批次授权后才可上传。仅允许创建草稿，不调用正式发布接口。成品对照源页码检查是否漏页、错位、改字、清晰度差，并给出证据及报告。
