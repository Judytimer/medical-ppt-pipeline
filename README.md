# Medical PPT Pipeline

一套已进入真实批处理的 Windows 本地内容生产流水线：读取现有医护 PPT，预检后自动路由到 PowerPoint + PhotoCraft，生成拼图、封面、多账号素材包与可追溯的运行报告。项目同时包含一个可被 Codex/Agent 调用的 Skill。

> 这是技术加工流水线，不代表医学内容审核通过，也不会默认对外发布。

## 当前阶段

项目已经越过“单个脚本”阶段，形成了可运行的流水线骨架：

- 现有 PPT 发现、完整性检查、页数/宽高比预检与布局路由。
- PowerPoint 导出和 PhotoCraft 2/3/5 拼本地生成，失败时只回退问题文件。
- 多账号计划、素材占用、版本指纹、封面主题审计和版权排除。
- 批次状态、错误分类、可恢复运行、仪表盘、打包与保留期清理。
- 微信草稿 dry-run/授权边界与图片来源标签。

详细盘点见 [当前能力与边缘条件](docs/CAPABILITIES.md)，分层设计见 [架构说明](docs/ARCHITECTURE.md)，一个月的作品化计划见 [工程化路线图](docs/ROADMAP.md)。

## 仓库结构

```text
.agents/skills/medical-ppt-pipeline/  Agent Skill、核心编排脚本、参考规则
scripts/                             工作区编排、封面、审计和测试脚本
config/                              脱敏配置样例
docs/                                能力盘点、架构与路线图
requirements.txt                     Python 运行依赖
```

真实 PPT、成品图、压缩包、账号资料、运行日志和本地密钥被 `.gitignore` 明确排除，不进入 GitHub。

## 快速开始

环境：Windows 10/11、PowerShell 7、Python 3.12+、Microsoft PowerPoint。PhotoCraft CLI 是生产拼图执行器，可通过 `PHOTOCRAFT_CLI` 指定路径。

```powershell
py -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt

Copy-Item `
  .\.agents\skills\medical-ppt-pipeline\assets\account-profiles\six-accounts.example.json `
  .\.agents\skills\medical-ppt-pipeline\assets\account-profiles\six-accounts-v1.json

New-Item -ItemType Directory -Force input,runs | Out-Null
.\.venv\Scripts\python.exe `
  .\.agents\skills\medical-ppt-pipeline\scripts\preflight.py `
  --input .\input `
  --output .\runs\preflight-smoke
```

请只把有权处理且已脱敏的 PPT 副本放入 `input/`。

## 基础验证

```powershell
python -m compileall -q scripts .agents\skills\medical-ppt-pipeline\scripts
pwsh -NoProfile -File .\.agents\skills\medical-ppt-pipeline\scripts\test-copyright-exclusions.ps1
```

图像渲染和端到端测试还需要本地模板、PowerPoint 和 PhotoCraft，因此不应在没有这些依赖时伪报通过。

## 发布与隐私

- 仓库中的 `PASS` 只表示对应技术检查通过。
- 图像文字、医学真实性、患者隐私和版权仍需独立复核。
- 微信接口默认先 dry-run；真实草稿上传需要对目标账号和批次的明确授权。
- 如要将仓库改为公开，先按 [SECURITY.md](SECURITY.md) 重新审计历史。
