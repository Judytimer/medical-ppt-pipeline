# 六账号一键生产

本模式用于一次批次同时处理 `ppt赶稿库`、`星盏PPT`、`莹点PPT`、`小贴纸PPT`、`PPT救急包`、`小棉花PPT`。六个账号可以在不同日期复用同一份原始 PPT；同一自然日内，同一源文件 SHA-256 只能分配给一个账号。计划中的 `batch_date` 必须等于本机执行日期，不能用过去或未来日期绕过检查。

## 入口

使用 `scripts/run-six-account-batch.ps1`。脚本只编排现有的输入快照、中央注册表、PhotoCraft、账号指纹、封面生成、技术 QA、封面安装和待发布/归档对账，不重新实现拼图算法。

```powershell
& scripts/run-six-account-batch.ps1 `
  -PlanPath F:\医疗\批次计划\20261104-six-account.json `
  -BackgroundDir F:\医疗\批次背景\20261104 `
  -RunRoot F:\医疗\医护资料\runs
```

默认生成独立审核运行目录，不写业务目录。用户明确要求“入库”“写入待发布”后增加 `-Apply`。只检查计划和背景池时使用 `-PreflightOnly`。

部分账号出现一般环境故障时保留同一 `batch_id`，修复原因后使用 `-AllowRetry -RetryFailedOnly`。脚本会核验既有成功账号的 `qa-results.json` 后跳过，避免整批重做；若从仅审核模式切换到 `-Apply`，尚未入库的成功账号仍会继续处理。单份PPT达到 `PerPptTimeoutSeconds` 属于素材级终止条件，不再延长时间重试原件；正式入口会释放该素材并从受控库补选新素材，以独立替换批次补足原计划数量。

## 计划格式

计划必须引用已经由 `resolve-task-inputs.ps1` 生成、状态为 `INPUT_READY` 的来源清单；不得在编排脚本里扩大搜索范围。

```json
{
  "schema": "medical-ppt-six-account-plan-v1",
  "batch_id": "20261104-six-account-01",
  "batch_date": "2026-11-04",
  "source_manifest": "F:/医疗/批次计划/20261104-input-manifest.json",
  "accounts": [
    {
      "account_id": "星盏PPT",
      "items": [
        {
          "source_ppt": "F:/医疗/原始材料/示例.pptx",
          "project_name": "示例",
          "display_title": "示例护理汇报",
          "cover_theme": "06_神经系统.png",
          "points": ["疾病概述", "病例介绍", "护理措施", "总结反思"],
          "business_state": "pending"
        }
      ]
    }
  ]
}
```

默认计划包含六个账号；也可显式提供配置账号的严格子集（例如排除小棉花 PPT 的五账号批次）。省略的账号不会创建运行目录、领取素材或写入待发布。每个列入账号至少一份材料。`project_name` 必须等于源 PPT 文件名去掉扩展名；`display_title` 和 `points` 必须来自 `extract-ppt-outline.ps1` 的真实标题页与目录结构。`points` 只能为 3—6 项。`cover_theme` 必须是账号主题目录中的 13 类文件之一。

## 当天去重与跨天复用

- 脚本同时检查本计划和中央注册表中六个账号的 `claimed_at`：同一自然日发现相同源 SHA-256 时停止整批。
- 相同 SHA-256 在不同日期可分配给不同账号；中央注册表仍以“账号 ID + 源 SHA-256”阻止同一账号重复入库。
- 同一次重跑只有 `batch_id` 完全相同且显式 `-AllowRetry` 时才能跳过自身的当天占用；不得用新批次 ID 绕过当天去重。

## 拼图与背景差异

- 所有六个账号都启用 `medical-ppt-account-slide-fingerprint-v1`，即使跨天复用同一原始 PPT，也必须重新生成账号版本。
- `BackgroundDir` 是本批次统一候选池，必须包含图片和 `background-sources.json`。脚本按账号顺序分配全批次唯一 SHA-256 的背景组；两个账号不能通过重命名复用同一张图。
- “背景不同”按图片内容哈希判断，不按文件名判断；拼图组合仍由真实页数路由和稳定页序生成，不能用重命名文件冒充新成品。
- 技术通过时把每份源素材对应的 `background_sha256` 写回中央注册表；跨日期分配同一源 SHA-256 时，预检会排除旧账号版本已经用过的背景哈希。候选池无法满足时停止为 `BACKGROUND_FETCH_REQUIRED`，不得静默复用旧背景。
- 每账号仍按每 5 个 PPT 一组轮换。出现第 6、11、16……份时，候选池中对应组必须是为本批次新获取并完成来源记录的实拍照片。
- 封面人物母版与 PhotoCraft 实拍背景继续分离：封面按内容选择 13 类主题；拼图背景只用有许可记录的实拍照片。

## 交付与状态

- 默认仅生成运行目录、封面、拼图、QA 和审核清单；不公开发布。
- `-Apply` 先安装拼图，再安装封面：普通账号安装唯一 `成品封面图.png`；`ppt赶稿库` 的 `avatar_dual_v1` 同时安装横版 `成品封面图.png` 与竖版 `成品竖版封面图.png`。之后对六个账号分别执行待发布/归档 dry-run 与应用对账。
- 只有数量、页序、尺寸、来源标签、账号指纹、封面和“未生成 PPT”全部通过，才把注册表状态写为 `TECHNICAL_READY`；成功入库后写为 `INSTALLED`。
- 封面必须同时通过 `audit-cover-account-theme.py`：账号字段、账号专属母版根目录、题名主题路由、生成尺寸及入库哈希全部匹配；通过路径不调用模型。
- 原创版权确认沿用，默认跳过医学、隐私和版权人工复核。
- 任一账号失败时保留日志，整批返回 `REVIEW` 或 `PARTIAL_LOCAL_FALLBACK`，不得把未完成账号标成成功。只有超时槽位已经由新素材完整替代且新项目实际入库后，父批次才可合并为 `INSTALLED`，并必须保留 `timeout-replacement-summary.json` 和原失败项目证据。
