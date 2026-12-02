# 医护资料 Skill v1.2 — 本地拼图优先、桌面回退与简易来源标签

## 已经实现、尚未实现
✅ 本地 PowerPoint + PhotoCraft 已按页数自动路由：2—30页布局2，31—45页布局3-2，46页及以上布局5。奇数双拼使用最后3页混合尾组；3/5拼使用老师软件的尾张向前补齐策略。背景按PPT工程每5个一组，新任务首背景不得重复上任务尾背景，并记录来源页地址供溯源。成品可附加不改像素的简易来源标签；失败或不支持时回退老师软件。
⏳ 无标题、非16:9或要求老师软件像素级原生效果时仍走 Computer Use。公众号 live 模式仍需目标账号的接口权限与IP白名单。医学真实性审核与公开发布不由自动化结果代替。

## 目录
```
medical-ppt-pipeline-skill/
  SKILL.md
  scripts/{preflight,bg_select,wechat_draft,simple-provenance}.py
  scripts/{export-ppt-slides,photocraft-two-up,run-photocraft-two-up,run-photocraft-batch,apply-provenance-tag}.ps1
  references/{teacher-process,backgrounds,photocraft-local,hidden-watermarks,review-rules,cross-agent-contract,tool-adapter,wechat-drafts}.md
  prompts/{codex,workbuddy,doubao}.md
```

## Windows 快速开始 (PowerShell)
```powershell
mkdir medical-ppt-project
cd medical-ppt-project
mkdir input, runs
# 把合法PPTX副本放进 input 文件夹（不要复制病人隐私原件到云端）
py -m venv .venv
.\.venv\Scripts\python.exe -m pip install python-pptx
.\.venv\Scripts\python.exe .\.agents\skills\medical-ppt-pipeline\scripts\preflight.py --input input --output runs\codex	rial001
```
把此包的 `medical-ppt-pipeline-skill` 文件夹重命名为 `medical-ppt-pipeline`，放到项目 `.agents/skills/medical-ppt-pipeline`；Codex 打开整个项目工作区，使用 prompts/codex.md。

## Codex 权限建议
在个人环境的 `~/.codex/config.toml` 或项目的 `.codex/config.toml`（受信任项目才加载），设置：
```toml
sandbox_mode = "workspace-write"
approval_policy = "on-request"
```
这能自动完成工作区内常规读写，但工作区之外、网络访问通常要求审批。**不要**为了效率设 `danger-full-access` 加 `never`。受管理的公司机器必须以公司政策为准。

## WorkBuddy
技能市场/已安装 → 添加技能 → 上传技能包；使用压缩包导入。创建独立任务工作区并选择默认权限、Craft/做一做模式，启用 Skill，然后粘贴 prompts/workbuddy.md。只放自己有权处理的副本。完全访问不是必要条件。

## 豆包工作
优先选择独立云电脑/隔离空间；确认所用版本是否有自定义 Skill 导入/文件上传机制。如果没有，把 SKILL.md 与 references 作为任务附件并粘贴 prompts/doubao.md。不要声称一定支持标准技能一键安装。外发云端前先确认资料授权、隐私与商业素材条款。

## 平台迁移包自动生成与审核

核心 Skill 保持一份，平台包只追加入口、权限和交接规则。生成后自动核对核心生产脚本哈希，避免 WorkBuddy 与豆包版本悄悄分叉。

```powershell
& .\.agents\skills\medical-ppt-pipeline\scripts\build-platform-packages.ps1 `
  -OutputRoot .\runs\platform-packages -CompactOutput

& .\.agents\skills\medical-ppt-pipeline\scripts\audit-platform-packages.ps1 `
  -PackageBuildRoot .\runs\platform-packages -CompactOutput
```

WorkBuddy 使用生成的 ZIP；豆包优先使用生成的技能文件夹，客户端支持压缩包时也可用同目录 ZIP。审核 `PASS` 只说明结构、入口与核心哈希一致，不代表两个平台已经实际执行。

## 资料与视频案例
原PPT→检验CSV→异常页示例（隐去患者身份）→拼图验收→人工干预/耗时数据对比。视频号展示时使用自己制作的非患者样本或已授权素材；不能露出医疗隐私、公司界面与内部文件。记录：总数、拦截数、通过数、人工分钟、重跑次数、错误漏检率；不能虚构提效比例。

## 当前局限
- 静态扫描只识别小范围明确词串，是示范性的第一层保险，并非通用主题分类器。
- 一个PPT可能仅有图片化文字，必须真实渲染并人工/视觉复核。
- 源资料教学例子可能仍有知识错误。没有专业审核不得对外作为指导内容。
- 同一个PPT可以技术上成功转图，但因隐私或版权不可发布。
- 简易来源标签属于文件容器元数据；平台压缩、转码或清理元数据后可能丢失，不能替代右上角“成品”等可见标识。
