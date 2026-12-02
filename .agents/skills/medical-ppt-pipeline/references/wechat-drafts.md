# 微信公众号草稿箱接入

## 适用范围

用于把已通过 `TECHNICAL_READY` 的PPT拼图保存到微信公众号草稿箱。每个PPT输出目录对应一篇草稿，标题默认取PPT文件名，正文按 `拼图_001.jpg`、`拼图_002.jpg` 顺序连续插图。

这里只创建私有草稿，不调用群发或正式发布接口。草稿上传会把本地图片传到微信服务器，因此必须由用户明确指定批次和目标公众号；它不等于医学、隐私、版权或发布审核通过。

## 为什么用API

公众号网页编辑器可能受登录、验证码、会话失效、页面改版或浏览器安全策略影响。草稿API适合稳定批量处理和多账号运行。公开的 WorkBuddy 社区示例提供了 `wechat-draft-publisher` 思路，但其示例脚本的封面上传仍是占位逻辑，也没有完成正文图片上传、回读验收和提交结果不明时的停止规则；不要直接复制执行。

参考实现：<https://github.com/cnproduct/workbuddy-wechat-publisher>

## 多账号与密钥

- 用 `--account-alias` 记录非敏感账号别名。
- 每个公众号使用独立环境变量，例如 `HOSPITAL_A_APP_ID` 与 `HOSPITAL_A_APP_SECRET`，通过 `--app-id-env`、`--app-secret-env` 指定变量名。
- AppSecret 不得写入 JSON、Skill、脚本参数、日志、聊天回复或版本库；access_token 只保留在进程内存中。
- 公众号后台需完成接口权限和IP白名单配置。该设置由账号管理员完成；不能以绕过安全机制的方式代替。

## 离线计划

默认命令只生成计划，不联网：

```powershell
py scripts/wechat_draft.py --run-dir <运行目录> --account-alias <公众号别名>
```

它要求 `qa-results.json` 状态为 `TECHNICAL_READY`，检查输出目录、连续编号、文件大小、SHA256与QA总数，然后写入 `draft-plan.json`。计划不包含密钥。

## 实际保存草稿

在用户明确授权上传该批次到指定公众号后，再运行 live 模式：

```powershell
py scripts/wechat_draft.py `
  --run-dir <运行目录> `
  --account-alias <公众号别名> `
  --app-id-env <APP_ID变量名> `
  --app-secret-env <APP_SECRET变量名> `
  --execute `
  --confirm UPLOAD_TO_WECHAT_DRAFTS
```

每篇草稿执行：

1. 上传全部正文图片并取得微信图片URL。
2. 默认把首张拼图另传为封面素材；也可用 `--cover-media-id` 复用人工确认的封面素材。
3. 以 `articles` 数组调用 `draft/add`。
4. 使用返回的 `media_id` 调用 `draft/get`，比较标题和 `<img>` 数量。
5. 将无密钥结果写入 `draft-results.json`。

## 停止与验收

- `DRAFT_SAVED`：返回草稿ID且回读一致。
- `DRAFT_VERIFY_FAILED`：草稿存在但标题或图片数不符，停止后续文章。
- `DRAFT_SAVE_UNKNOWN`：提交时连接中断，禁止自动重试；先人工检查草稿箱是否已有同名草稿。
- `FAILED` / `PARTIAL`：保留已完成草稿和失败记录，不删除云端数据，不自动继续。

脚本不构造预览/编辑URL，因为API返回的 `media_id` 不保证等同于网页内部参数。验收以 `draft/get` 返回值和用户在草稿箱中的最终目检为准。
