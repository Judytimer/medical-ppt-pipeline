# 多账号内页版本指纹

## 触发条件

仅在用户明确要求为两个或以上账号制作素材、同一 PPT 分配给多个账号、或直接说“多账号素材”时启用。普通单账号拼图不启用，不依据目录数量自行猜测。

## 执行位置

PowerPoint 只读导出内页后、PhotoCraft 拼接前执行 `scripts/apply-account-slide-fingerprint.ps1`。每个账号分别运行一批，传入稳定且唯一的 `AccountId`；不得对已经拼好的成品重复叠加。

脚本生成独立的 `slides-account-variant/`，不覆盖 `slides/` 原始导出页。亮度、饱和度和轻噪点由账号 ID、原页哈希和文件名共同确定，因此同一账号同一输入可复现，不同账号得到不同二进制版本。

## 质量门槛

- 尺寸、页数、顺序和透明通道保持不变。
- 每页 SHA-256 必须改变。
- PSNR 不低于 45 dB。
- dHash256 与原页距离不超过 8，防止把版本指纹做成可见内容变形。
- `account-slide-fingerprint.json` 必须为 `PASS`，否则停止拼接并进入 `REVIEW`。
- 若某页首次扰动超过 dHash 上限，脚本按固定比例自动衰减该页的饱和度差异与噪点，仍使用同一账号种子；不放宽质量门槛，也不需要模型逐页调参。

这些微变化只用于本地版本区分、账号来源追踪和避免二进制完全相同；不得表述为绕过平台近似内容识别。不得搜索、试探或优化平台检测阈值，也不得镜像、遮挡、打乱页序或损伤医学信息。

## 低词元调用方式

两个及以上账号优先只调用一次总控脚本；它逐账号建立独立目录，详细证据留在各账号目录，只向调用方返回一条小型汇总，并写入 `multi-account-run.json`：

```powershell
run-photocraft-multi-account.ps1 -InputDir '<PPT目录>' -BackgroundDir '<背景目录>' -OutputRoot '<运行目录>' -Accounts '账号A','账号B' -EnvironmentValidated
```

模型正常只读取总控返回值和 `multi-account-run.json`。只有其中账号失败、数量异常或 QA 超线时，才读取对应账号的 `background-assignments.json`、项目 `local-run.json` 或逐页指纹清单；不得在正常批次中把逐页 JSON 全部回传到聊天。

单份与单账号批量入口统一加 `-CompactOutput`，详细记录仍落盘：

单份入口：

```powershell
run-photocraft-two-up.ps1 ... -AccountId '<账号稳定名称>' -CompactOutput
```

批量入口：

```powershell
run-photocraft-batch.ps1 ... -AccountId '<账号稳定名称>' -CompactOutput
```

同一批给多个账号时，为每个账号使用独立 `OutputRoot` 分别执行，不能在一个输出目录内混放多个账号。
