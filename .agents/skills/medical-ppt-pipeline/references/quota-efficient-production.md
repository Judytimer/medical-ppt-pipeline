# 六倍产能与低额度运行

本参考用于把稳定的医护 PPT 流水线从约 20 份扩到约 120 份。目标是让模型只做边界判断和异常处理，把稳定生产交给本地脚本。用户已确认原创版权，默认跳过医学、隐私和版权人工复核。

## 额度归因

OpenAI 的额度百分比以产品 Usage 页面或账户用量接口为准。本地会话记录不能还原官方计费，只用于比较哪些任务更重。

```powershell
& scripts/audit-codex-usage.ps1 -Days 7 -CompactOutput
```

脚本输出的 `effective_token_proxy` 定义为“未缓存输入 + 输出”，用于同一模型和推理档位下的任务间相对归因，不得写成精确账单或官方额度。

## 120 份的生产单元

- 120 份按六账号平均分配时，每账号 20 份；按每 5 份一张拼图背景，需要 24 张互不重复且来源完整的实拍背景。
- 全批只建立一个来源清单、一个六账号计划、一次预检和一次正式执行。不要按账号拆成六次模型对话。
- 稳定环境使用 `run-six-account-batch.ps1`，脚本内部已经调用账号指纹、PhotoCraft、封面、技术 QA、注册表和对账逻辑。
- 封面由 `audit-cover-account-theme.py` 自动核对账号专属母版目录和题名主题路由；只有异常项目才需要人工判断。
- 正常成功时模型只读取 `six-account-run.json` 的任务级摘要。逐页哈希、指纹、图片清单和完整日志留在磁盘。

建议顺序：

```powershell
& scripts/run-six-account-batch.ps1 `
  -PlanPath '<plan.json>' `
  -BackgroundDir '<backgrounds>' `
  -PreflightOnly

& scripts/run-six-account-batch.ps1 `
  -PlanPath '<plan.json>' `
  -BackgroundDir '<backgrounds>'
```

用户明确要求入库时第二条命令才增加 `-Apply`。

## 失败处理预算

- 成功批次不逐项目重读图片，不重复打开完整 JSON，不再次运行预检。
- `REVIEW` 时先读 `six-account-run.json` 中失败账号的 `error`，再只读该账号对应的 `qa-results.json` 或日志。
- 修复后使用同一 `batch_id`：

```powershell
& scripts/run-six-account-batch.ps1 `
  -PlanPath '<plan.json>' `
  -BackgroundDir '<backgrounds>' `
  -AllowRetry `
  -RetryFailedOnly
```

`-RetryFailedOnly` 会核验成功账号仍有 `TECHNICAL_READY` 的 QA 记录，然后跳过这些账号。若本次增加 `-Apply`，之前仅为 `TECHNICAL_READY` 的账号仍会继续执行入库，不会被错误跳过。

## 可取舍环节

可取消或降级：

- 稳定模板下逐张目视检查；改为数量、尺寸、页序、标题单行、印章和来源标签的脚本检查，只有异常或新版本才目视。
- 每账号手工拼命令、逐文件读运行记录、反复解释相同规则。
- 已通过哈希和许可清单的背景重复视觉判断。
- 正常成功后的第二轮“保险性”全量重跑。
- 医学、隐私和版权人工复核；原创版权确认沿用，除非用户以后明确重新启用内容复核。

不可取消：

- 输入路径与 SHA-256 清单、同日六账号去重、背景来源和许可记录。
- 1200×1600、页序、尾组补齐、标题、印章、来源标签和未生成新 PPT 的确定性检查。
- 新 PhotoCraft 版本、字体、布局或新背景类型的首张、尾张和至少一张中间图抽检。
- 失败文件的局部技术复核，以及封面账号、主题和题名路由的一致性检查。

## 模型使用纪律

- 重复生产优先选择账户中可用的经济型模型和低推理档位；脚本执行本身不需要高推理。
- 高能力模型与高推理只用于首次开发、真实异常或规则变更，不用于每批正常生产。
- 一个生产回合只接受紧凑摘要；不要把完整逐页日志、图片目录或工具输出重新灌回上下文。
- 不把免费 reset 当成扩容方案。reset 只恢复额度，不降低每批消耗；真正的扩容来自“一次计划、一次执行、异常局部重试”。
