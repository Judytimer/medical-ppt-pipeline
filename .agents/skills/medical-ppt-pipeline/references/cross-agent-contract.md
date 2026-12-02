# 三代理契约
固定输入目录 `input/`，禁止修改、删除。每轮运行须写 `manifest.json`, `audit.csv`, `decision.json`, `run-report.md`；生成的图片可保存于 `outputs/`，但未校准者带 `unverified` 标记。

涉及具体公众号账号时，先读取 `references/account-material-coordination.md`。共享本机的执行者必须先在中央注册表领取；隔离或云端执行者必须收到由协调方导出的 `account-context.json`。上下文缺失、领取结果不是本人 `CLAIMED`/`RESUME_OWN`，或素材不在本人 `claims` 中时，必须 `BLOCKED`，不得凭聊天记录或相似文件名补做。

同一账号的公共上下文可以展示素材哈希、执行者、run ID、状态、输出位置和事件历史，但不得包含其他执行者的 claim token。claim token 只随本人本次领取结果交付，用于本人回写状态。

`decision.json` 示例：
```json
{"run_id":"demo-001","file":"sample.pptx","format_status":"PASS","topic_status":"REVIEW","clinical_status":"REVIEW","production_status":"HOLD","findings":[{"slide":9,"category":"CROSS_DOMAIN","evidence":"非护理领域产品营销页面","action":"人工核对"}],"files":[],"reviewer":"agent-name"}
```
`production_status=READY_FOR_HUMAN_REVIEW` 才能提交人工审阅，但不代表可直接发布；`PUBLISH_APPROVED` 只能由用户授权的医学审阅者另行确认，不由代理自行设置。
Codex：开发、运行单元测试、规范状态。WorkBuddy 与豆包工作都是完整执行者：在各自授权工作空间处理用户明确指定的现有 PPT，并分别审核自己的输出；任一平台找不到准确输入时必须停止，不得猜文件或生成新的 PPT。用户另行要求交叉复核时，另一平台才读取交接物做独立复核。三者都不自动公开发布。
