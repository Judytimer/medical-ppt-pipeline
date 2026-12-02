# 当前能力与边缘条件

## 盘点结论

当前项目是“可运行的本地内容生产系统原型”，而不只是一组图像脚本。核心 Skill 已经拥有输入合同、执行器路由、批次状态、质量门、失败回退和交付边界。当前最缺的不是“换语言”，而是标准化配置、自动测试、并发资源模型、可观测性和可展示的端到端样例。

## 已跑通的主链路

1. 发现已有 PPT/PPTX，验证文件存在、容器可读、名称和批次输入合同。
2. 预检页数、宽高比、标题和风险文本，得出布局与执行器路由。
3. 用本地 PowerPoint 导出页图，用 PhotoCraft 执行 2/3/5 拼，保存执行器与验收记录。
4. 按账号分配素材，建立 SQLite 素材登记与占用状态，避免重复使用。
5. 生成横竖封面，校验账号、主题、尺寸、安装目录与文件哈希。
6. 组装待发布包，可执行压缩、微信草稿 dry-run、仪表盘展示与保留期清理。

## 已处理的边缘条件

| 类别 | 已有处理 | 对应实现 |
| --- | --- | --- |
| 输入不存在/为空 | 阻断空路径、非 PPT 文件和无输入批次，输出明确错误类型 | `resolve-task-inputs.ps1`, `discover-batch-inputs.ps1` |
| PPTX 损坏 | 在导出前校验 ZIP 中心目录，避免把损坏文件送入 PowerPoint | `discover-batch-inputs.ps1` |
| 页数边界 | 2–30 页、31–45 页、46+ 页分路由；奇数尾组采用混合/向前补齐 | `layout-route.ps1`, `run-photocraft-batch.ps1` |
| 非 16:9 | 单独标记、隔离重试，不让一份异常文件拖垮整批 | `retry-non16x9-isolated.ps1` |
| 无标题/异常标题 | 标题清洗、后缀剔除、禁止字符处理；极端长标题缩小字号 | `ppt-title-utils.ps1`, `title-fit.ps1` |
| 奇怪 Unicode/标点 | NFKC 归一化、拷贝后缀/页数后缀兼容，并有专门封面压力测试 | `copyright-exclusions.ps1`, `test_avatar_cover_*` |
| 重名/重复 PPT | 基于哈希、页数和规范标题的去重与重命名 | `audit-original-ppts.py`, `consolidate-ppt-duplicates.py` |
| 多账号素材冲突 | SQLite 登记、claim token、释放/完成状态，按账号记录输出 | `account-material-registry.py` |
| 同源内页过于相似 | 多账号内页版本指纹和轻量图像变体 | `account-slide-fingerprint.py` |
| 封面账号串用 | 生成前、生成后和安装后三段账号/主题审计 | `audit-cover-account-theme.py` |
| 已知侵权题目 | 归一化名称后拦截，同时扫描输入、计划和输出 | `copyright-exclusions.ps1`, `audit-copyright-exclusions.ps1` |
| 背景授权与轮换 | 记录来源和许可，按批次轮换，避免相邻任务重复 | `bg_select.py`, `fetch-commons-cc0-backgrounds.ps1` |
| 单件超时 | 释放已占用素材并替换，不将工具阻塞误记为内容拒绝 | `replace-timed-out-materials.ps1` |
| 部分失败 | 成功项保留，仅将失败文件送入回退路径 | `run-photocraft-batch.ps1`, `classify-six-account-exceptions.ps1` |
| 中断后继续 | 持久化账号结果、项目状态与运行摘要，支持 resume/recover | `resume-*`, `recover-six-account-ready-projects.ps1` |
| 重发容量 | 建立归档上下文、标题重合策略与最大重发次数 | `run-archive-reissue.ps1`, `test-archive-reissue-capacity.ps1` |
| 图片溯源 | 容器元数据、哈希和可选图像指纹检查 | `simple-provenance.py`, `inspect-image-provenance.py` |
| 数据清理误删 | 只删除运行根目录内、且经哈希/引用验证的候选项 | `new-storage-retention-plan.ps1`, `invoke-storage-retention-cleanup.ps1` |
| 网络结果不明 | 草稿写入状态标为 `DRAFT_SAVE_UNKNOWN` 并停止，禁止盲目重试 | `wechat_draft.py` |

## 已有测试/验收证据

- 版权标题归一化与输入阻断测试。
- 归档重发容量和标题重合策略测试。
- 头像封面奇怪标题、极端标题和压力测试。
- 生产 runner 对“已返回成功但产物未通过验收”的二次验证。
- 运行报告区分 `TECHNICAL_READY`、`FIRST_BATCH_READY`、`LOCAL_FALLBACK`、`BLOCKED` 等语义。

## 尚未完成的工程化

- 存在本地绝对路径和业务账号默认值，需要收敛为统一配置层。
- Python/PowerShell 测试尚未进入统一 CI，端到端测试依赖 Windows、PowerPoint 和 PhotoCraft。
- 批处理并发约束分散在脚本中，还没有统一的作业调度器、资源信号量和崩溃恢复协议。
- 观测主要依赖 JSON/Markdown/日志，没有统一指标、trace id 和性能基线。
- 没有可脱离生产数据展示的小型合成样例与录屏。
- 医学真实性、隐私和版权不能由技术成功状态代替。
