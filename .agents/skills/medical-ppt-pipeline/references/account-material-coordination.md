# 多 Agent 账号素材协作注册表

## 为什么需要中央注册表

聊天上下文不能可靠表示同一账号已经处理过哪些素材，也不能阻止 WorkBuddy、豆包或其他 Agent 同时处理同一份源 PPT。所有账号任务以中央 SQLite 注册表为唯一事实源：

`F:\医疗\_pipeline-state\account-material-registry.sqlite3`

注册表只保存素材身份、账号、执行者、任务、状态和输出位置；不把 PPT 正文写入数据库。

公共账号上下文会保留每次领取和状态变化的执行者、run ID 与时间线，但会隐藏 claim token。claim token 只出现在领取者本人的 `claims` 中，其他 Agent 不能用公共上下文冒用领取权。

## 重复判断

1. **同一账号 + 同一源 SHA-256**：严格重复。只能存在一个有效任务；后来的 Agent 得到 `BUSY`、`ALREADY_DONE` 或 `RESUME_OWN`，不得重新生成。
2. **同一账号 + 同一规范题名 + 不同 SHA-256**：版本冲突。默认返回 `REVIEW_TITLE_COLLISION`；只有明确提供版本标签并允许新版本时才能领取。
3. **不同账号 + 同一源 SHA-256**：允许。每个账号分别领取、生成账号指纹、写入独立业务目录。
4. **相似题名**：只作为人工提示，不能作为自动删除或覆盖依据。
5. **同一 SHA-256 的多个路径**：视为路径别名，不重复处理；注册表保留所有已见路径。

领取时必须一次声明本轮要做的操作集合（如 `technical_smoke,cover_build`）。同一账号、同一源素材按一个生命周期管理，不能把同一份 PPT 拆成多个互不知情的重复项目。

## 状态

- `CLAIMED`：已分配给一个 Agent，尚未开始渲染。
- `PROCESSING`：正在执行。
- `TECHNICAL_READY`：该 Agent 已完成自己的技术 QA。
- `INSTALLED`：已经进入目标账号待发布目录。
- `ARCHIVED`：已经进入目标账号归档目录。
- `REVIEW`：版本冲突、QA 异常或需人工判断。
- `BLOCKED`：缺少路径、工具、权限或交接物。
- `RELEASED`：协调方明确释放，可重新领取。

领取不会自动过期，防止长任务运行时被第二个 Agent 抢走。中断后由原 Agent续接，或由协调方明确释放/允许重试。

## 本机共享模式

先初始化，然后按账号领取输入清单：

```powershell
py .\scripts\account-material-registry.py init

py .\scripts\account-material-registry.py claim `
  --account-id 'ppt赶稿库' `
  --agent-id 'workbuddy' `
  --run-id 'wb-20261027-001' `
  --input-manifest '<运行目录>\input-manifest.json' `
  --context-out '<运行目录>\account-context.json'
```

只处理返回结果为 `CLAIMED` 或 `RESUME_OWN` 的素材。开始执行和完成 QA 后更新状态：

```powershell
py .\scripts\account-material-registry.py set-status `
  --account-id 'ppt赶稿库' --sha256 '<源SHA256>' `
  --agent-id 'workbuddy' --claim-token '<领取令牌>' `
  --status PROCESSING

py .\scripts\account-material-registry.py set-status `
  --account-id 'ppt赶稿库' --sha256 '<源SHA256>' `
  --agent-id 'workbuddy' --claim-token '<领取令牌>' `
  --status TECHNICAL_READY --executor 'photocraft-local-auto-route-v1' `
  --output-path '<项目运行输出目录>'
```

## 隔离或云端模式

协调方在共享主机先执行 `claim` 并把生成的 `account-context.json` 连同输入副本交给目标 Agent。目标 Agent：

- 只处理上下文 `claims` 中分配给自己的素材；
- 不自行扩充文件列表，不把其他账号产物混入；
- 返回源 SHA-256、claim token、真实 executor、QA 状态和输出清单；
- 由协调方验证结果后调用 `set-status` 回写中央注册表。

没有注册表访问权限且没有 `account-context.json` 时，账号任务必须输出 `BLOCKED`，不能凭聊天记忆继续。

## 查看账号上下文与审核

```powershell
py .\scripts\account-material-registry.py context `
  --account-id 'ppt赶稿库' --output '<运行目录>\account-context-latest.json'

py .\scripts\account-material-registry.py audit `
  --account-id 'ppt赶稿库' --output '<运行目录>\account-registry-audit.json'
```

账号上下文必须列出每份素材的源哈希、规范题名、执行者、run ID、状态、输出位置和更新时间。技术通过不等于医学或发布通过。

## 归档再制账本

用户明确允许归档再制时，不得通过修改源哈希或释放原有 assignment 来绕过“账号 + 源 SHA-256”唯一键。注册表使用独立的 `archive_reissues` 与 `archive_reissue_events` 表记录再制身份、原归档位置、新标题、背景哈希、状态和输出位置；默认每个账号的每份源素材最多再制一次。

```powershell
py .\scripts\account-material-registry.py claim-reissue `
  --account-id 'ppt赶稿库' --sha256 '<源SHA256>' --source-path '<只读原PPT路径>' `
  --agent-id 'codex' --run-id '<run-id>' `
  --archive-path '<原归档项目目录>' --project-title '<创新标题>'

py .\scripts\account-material-registry.py set-reissue-status `
  --reissue-id '<再制ID>' --agent-id 'codex' `
  --claim-token '<再制领取令牌>' --status INSTALLED `
  --background-sha256 '<新背景SHA256>' --output-path '<新项目目录>'

py .\scripts\account-material-registry.py reissue-context `
  --account-id 'ppt赶稿库' --output '<运行目录>\archive-reissue-context.json'
```

再制账本与常规 assignment 并存：常规记录继续说明源素材曾经属于哪个项目，再制记录说明这次是经过授权的旧素材新包装。跨旧素材根发现的原 PPT 若尚未出现在 `materials`，`claim-reissue` 必须现场复算 `--source-path` 的 SHA-256 后只补材料身份和路径，不创建或伪造常规 assignment。任何状态都不得暗示已经完成医学审核或公开发布。
