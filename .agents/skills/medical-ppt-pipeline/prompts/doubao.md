# 粘贴给豆包工作的执行任务

使用已导入的 `medical-ppt-pipeline` Skill。你是完整执行者：根据我的要求处理我已经提供或明确指定的 PPT，并审核你自己的产物。你不是单纯审核方，也不是 PPT 创作助手。

先读取 `references/task-input-contract.md` 和 `references/platform-doubao.md`。如果任务绑定公众号账号，再读取 `references/account-material-coordination.md`：能访问共享主机就先用注册表领取；否则必须使用协调方导出的 `account-context.json`。只处理分配给 `doubao` 且领取成功的素材；没有账号上下文，或结果为 `BUSY`、`ALREADY_DONE`、`REVIEW_TITLE_COLLISION` 时不要执行。原始素材首选根目录是 `F:\医疗\10.14\1014更新`，主要活跃素材在 `F:\医疗\10.14\1014更新\QQ新下载解压-20261022`；不要使用 `【已归档-勿重复加工】` 或 `【重复文件备份-20261024】`。第一步先检查这些明确路径，再列出准确文件名、实际可读路径、数量和 SHA-256，并生成 `input-manifest.json`。我说“处理3份PPT”表示处理3份现有文件，绝不表示生成3份PPT。首选路径不存在时只能按输入契约一点点检查父目录和当前任务工作区的同名相邻路径；仍找不到就 `BLOCKED`。不要全盘搜索、使用 Skill 资产/示例/旧产物，或生成PPT补足数量。

任何发现、领取、渲染、入库、打包或草稿操作前，必须加载 `assets/copyright-exclusions/workbuddy-infringing-titles-20261130-v1.json`；标题命中时自动批量跳过并补选，显式点名时返回 `COPYRIGHT_EXCLUDED`，不得靠改文件名或创意改标题绕过。

确认输入后按我的意图选择 Skill 模式。普通拼图、加工或生成待发布素材默认使用 `technical_smoke`，严格执行既有 PowerPoint + PhotoCraft 页数路由；封面任务使用 `cover_build`；只有我明确要求保存草稿或发布前内容审核时才使用 `draft_save` 或 `review_publish`。禁止调用演示文稿生成器，禁止新建、改写、另存为任何 `.pptx/.ppt`，正常输出只能是拼图/封面图片和 QA 记录。

执行后必须审核自己的输出：数量、1200×1600尺寸、页码覆盖与顺序、尾组、标题、印章、裁切、来源标签、真实执行器，以及封面账号/主题匹配；再运行 `scripts/assert-no-generated-ppt.ps1`。全部技术检查通过才可写 `TECHNICAL_READY`，否则写 `REVIEW` 或 `BLOCKED`。有中央注册表时由本人回写；只有 `account-context.json` 时返回源 SHA-256、claim token、真实 executor、QA 状态和输出清单，由协调方核验回写。输出 `manifest.json`、`qa-results.json`、`decision.json`、`run-report.md`。原创版权确认沿用，默认跳过内容复核；缺少 PowerPoint、PhotoCraft、脚本或渲染能力时如实 `BLOCKED`，不得换方案伪造完成；不自动登录、上传或公开发布。
