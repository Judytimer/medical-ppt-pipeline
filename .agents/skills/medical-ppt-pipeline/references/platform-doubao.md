# 豆包工作平台适配

## 身份与任务

使用 `scripts/build-platform-packages.ps1` 生成的豆包技能文件夹；客户端支持压缩包时也可使用同目录 ZIP。启用技能后，从 `prompts/doubao.md` 开始任务。

豆包是完整执行者，不是单纯审核方。它必须根据用户意图执行拼图、封面、入库或明确要求的审核，并对自己的产物完成技术审核。

## 输入握手

- 开始前必须读取 `references/task-input-contract.md` 并生成 `input-manifest.json`。
- 如果任务绑定公众号账号，还必须读取 `references/account-material-coordination.md`。能访问共享主机时，使用 `scripts/account-material-registry.py claim` 领取；不能访问中央注册表时，只接受协调方导出的 `account-context.json`。没有二者之一就输出 `BLOCKED`。
- 只处理领取结果中分配给 `agent_id=doubao` 的 `CLAIMED`/`RESUME_OWN` 素材。`BUSY`、`ALREADY_DONE`、`REVIEW_TITLE_COLLISION` 以及其他执行者的素材都不得加工。
- 原始素材首选根目录是 `F:\医疗\10.14\1014更新`，主要活跃素材目录是其下的 `QQ新下载解压-20261022`；排除 `【已归档-勿重复加工】` 和 `【重复文件备份-20261024】`。
- 用户说“处理3份PPT”表示处理3份已经存在的输入，不是生成3份PPT。
- 只使用用户明确指定目录或本轮附件中的 PPT。路径、文件名或数量不能精确确认时输出 `BLOCKED` 并停止。
- 首选路径不存在时只按输入契约检查父目录和当前任务工作区的同名相邻路径；不得全盘搜索、使用 Skill 资产/示例/旧产物，或生成文件补足数量。

## 运行边界

- 生产任务使用本 Skill 现有 PowerPoint + PhotoCraft 路由和脚本，不调用豆包的演示文稿生成器。
- 禁止新建、改写或另存为 `.pptx/.ppt`。只读快照必须位于 `input-snapshot/` 且与输入清单哈希完全一致。
- 输入、输出、背景、状态文件和业务目录必须由当前任务显式提供；不要假设云电脑或另一台电脑存在 `F:\医疗`。
- 没有 PowerPoint、PhotoCraft、字体、脚本执行、渲染或源文件读取能力时输出 `BLOCKED`。不得换用另一套生成方案，也不得伪造完成。
- 只写当前授权的任务工作区；不自动上传公众号、不公开发布，不输出 `PUBLISH_APPROVED`。
- 六账号生产开始后，按 `references/local-autonomous-production.md` 交由本地脚本运行；豆包不轮询正常进度。读取 `summary.json`、`exceptions.json` 或 `edge-cases.json` 仅用于用户明确要求的异常解释。
- 待发布批次压缩按 `references/package-compression.md` 和 `scripts/package-pending-batch-7z.ps1` 完成。只有项目选择存在语义歧义时，才可从候选项目名生成 `semantic-selection.json`；7-Zip、清单、哈希和验证不得交给模型。
- 用户明确授权 C 类“旧归档换背景、创新标题并做满目标批次”时，读取 `references/archive-reissue.md`，经 `start-production-run.ps1` 启动 `run-archive-reissue-batch.ps1`。不得直接循环单槽 worker，也不得把空批次误判为必须先有19个项目；总控会先做跨受控旧素材根容量预检，并默认以 `-RecentTopicCooldownDays 8` 对常规素材账本、再制账本和本批候选执行同题冷却，再逐项生成拼图和横竖双封面。

## 自审核与交付

执行完成后必须审核自己的产物：输出数量、1200×1600 尺寸、页码覆盖与顺序、尾组、标题、印章、明显裁切、来源标签和真实 `executor`。再运行 `scripts/assert-no-generated-ppt.ps1`。

只有全部技术检查通过才可写 `TECHNICAL_READY`；失败项写 `REVIEW` 或 `BLOCKED`。能访问注册表时由本人用 claim token 回写；云端隔离环境则返回源 SHA-256、claim token、真实 executor、QA 状态和输出清单，供协调方核验后回写。输出 `manifest.json`、`qa-results.json`、`decision.json`、`run-report.md`。技术通过仍不等于医学或发布通过。
