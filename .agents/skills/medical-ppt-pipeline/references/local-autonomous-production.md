# 本地自治生产与边缘情况

正常生产由本地 PowerShell、PhotoCraft、注册表和 QA 脚本完成；模型只在首次配置、规则变更，或异常报告被明确要求解释时参与。生产启动后不轮询、不等待，也不因单项失败反复唤醒模型。

## 独立 Runner 与健康状态

- 用 `scripts/production-runner.ps1` 包住既有生产入口。它创建互斥锁、以临时文件原子替换 `status.json`、记录心跳与子进程退出码；`status.json` 是任务状态唯一权威来源。
- `task_state` 只由 Runner 写入 `pending/running/succeeded/failed`；`health` 独立使用 `healthy/suspect/unknown`。Watchdog 不得把心跳不足直接写成任务失败。
- 用 `scripts/watch-production-run.ps1 -RunDir <运行目录>` 做一次轻量健康检查。它不启动模型、不重跑任务、不改写成功状态；找不到 Runner 进程只标记 `unknown`，保留原始证据。
- Runner 只有在子进程成功退出且现有 `six-account-run.json` 的全部账号已实际 `INSTALLED` 时才写 `succeeded`。部分项目、缺页、退出码异常或未验收摘要均为 `failed`，不冒充成功。
- 重复启动同一 `RunDir` 会被锁拒绝，且第二启动不得覆盖正在运行任务的 `status.json`。Runner 被操作系统强制终止后，Watchdog 仅能报告 `unknown`；人工可依据日志和 checkpoint 决定使用原有 `-AllowRetry -RetryFailedOnly` 恢复。

## 固定处理规则

| 识别码 | 本地动作 | 结果 |
| --- | --- | --- |
| `REGISTRY_TRANSITION_BYPASSED` | 从已验证 checkpoint 重新走 `PROCESSING → TECHNICAL_READY → INSTALLED` | 自动恢复；不重渲染 |
| `RENDER_TIMEOUT_ISOLATED` | 终止本次 PPT 专属自动化进程，保留日志和已有文件；释放该素材并按账号历史、当天全局哈希重新选一份素材 | 新素材重新走完整生产；原素材不再加时重试 |
| `MATERIAL_POOL_EXHAUSTED` 且用户已授权归档再制 | 仅对已验证的 `ppt赶稿库` 双封面流程调用 `run-archive-reissue-batch.ps1`；先容量预检，再从至少归档30天的跨受控根唯一源映射中按最早归档优先补到目标数 | 原 PPT/原归档不变；扩展创新标题、新背景、独立再制账本、完整拼图与双封面 QA |
| `BACKGROUND_FETCH_REQUIRED` | 不复用旧背景 | `BLOCKED`，写异常报告 |
| `COVER_*` 或 `QA_*` | 不入库该项目，保留运行目录 | `REVIEW`，等待定向处理 |
| `PROJECT_SOURCE_NAME_MISMATCH` | 停止封面安装，保留拼图与清单 | `REVIEW`，按源 PPT 文件名重新生成封面映射，不重渲染 |
| 未识别异常 | 保留 checkpoint、停止该项目 | `REVIEW`，不阻塞其他账号 |

正常成功不应由模型复核。脚本只读取/写入任务级摘要、checkpoint、`summary.json`、`exceptions.json` 和 HTML 看板；逐页记录保留在磁盘。

## 断点与恢复

- 已通过项目以 `account-result.json`、`qa-results.json` 和注册表状态作为 checkpoint，重启不得重渲染。
- 每个项目只可从 `PROCESSING` 先写 `TECHNICAL_READY`，再写 `INSTALLED`；禁止跳状态。
- 部分账号失败时，已技术通过项目可正常入库；异常项目写入 `edge-cases.json`，不触发整账号重做。
- 只有没有任何部分成功项目、且错误属于可重试的环境性故障时，才可使用 `-AllowRetry -RetryFailedOnly`。单份超时不重试整账号，也不把600秒自动翻倍；`start-account-batch.ps1` 调用 `replace-timed-out-materials.ps1`，每个超时槽位最多尝试三份新的合格素材。新素材仍须通过输入清单、当天去重、注册表领取、拼图、封面和安装QA；候选耗尽时明确停止。只有用户已经明确授权归档再制，才可转入 `run-archive-reissue.ps1`，不得把它当成所有账号的静默默认回退。

## 固定入口

1. `scripts/run-six-account-batch.ps1`：生产与项目级隔离；按快照文件名而非渲染序号回接计划语义。
2. `scripts/classify-six-account-exceptions.ps1`：写出规则化异常摘要。
3. `scripts/run-archive-reissue-batch.ps1`：用户授权后的旧归档批量再制；可从空批次补到目标数，内部逐项调用 `run-archive-reissue.ps1`，保留原件并写独立再制账本。
4. `scripts/package-pending-batch-7z.ps1`：通过 7-Zip 打包并验证待发布批次。

所有入口均不调用模型、不会公开发布。WorkBuddy 和豆包使用同一套脚本与规则。

## v2 控制面

生产只能由 start-production-run.ps1 启动。它同时启动 production-runner.ps1
和 watch-production-run.ps1；前者是 status.json 的唯一写入者，后者只读
状态、写入 events.jsonl 诊断并刷新 HTML 看板。

禁止直接在后台启动 run-photocraft-batch.ps1、单账号临时脚本或
run-six-account-batch.ps1。这样可避免绕过停止告警、统一状态与恢复边界。
旧 local-scheduler-state.json 只作为历史证据，新的生产或恢复不得创建它。

看板的项目数字来自计划与 local-run.json、background-assignments.json 的
只读投影。只有 TECHNICAL_READY 进入技术完成；LOCAL_FALLBACK、REVIEW 与
NOT_STARTED 必须分开显示。任务未完成但 Runner 不存在时，必须红色告警，
不得仅刷新页面或显示旧快照。

## 本地 HTML 控制

浏览器不能直接执行 PowerShell。需要网页启动或恢复时，使用
new-production-control-config.ps1 为某一个确定批次登记命令，再用
start-production-console.ps1 启动仅监听 127.0.0.1 的控制端。

控制端只能提供看板、状态和一次受随机令牌保护的启动操作；HTTP 请求不能
携带脚本路径、参数或任意命令。打开控制台不会启动生产，用户在页面点击
启动或恢复按钮才会调用 start-production-run.ps1。桌面快捷方式应指向
控制台启动器，而不是直接指向工作脚本。
