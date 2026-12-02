# 待发布批次压缩

压缩分为两层：只有“哪些具体项目应该入包”存在业务语义歧义时，才允许模型从简短候选清单生成 `semantic-selection.json`；目录枚举、路径安全、哈希、打包、压缩测试和清单比对全部由本地脚本与 7-Zip 完成。

用户明确指定完整批次（例如“打包待发布7”）时不需要模型判断，脚本直接打包六账号同名批次子目录。

## 可选语义选择文件

```json
{
  "schema": "medical-ppt-semantic-selection-v1",
  "decision_source": "gpt_semantic",
  "batch_folder": "待发布7",
  "projects": [
    {"account_id": "星盏PPT", "project_name": "精确项目文件夹名"}
  ]
}
```

脚本只接受精确账号名和项目文件夹名；不能包含路径分隔符、通配符或未在待发布批次中存在的项目。没有该文件时，打包所有项目。

## 本地执行与验证

```powershell
& scripts/package-pending-batch-7z.ps1 `
  -BatchFolder '待发布7'
```

默认 `-OutputDir` 为待发布业务根 `F:\医疗\医疗拼图\待发布`：待发包是准备发送的产物，必须落在待发布侧；`归档\` 只放已发公众号的项目，不堆放待发 zip。需要另存时再显式传 `-OutputDir`。

脚本调用 7-Zip 创建 UTF-8 文件名 ZIP、执行 `7z t`、比较压缩包文件清单与打包前清单，并输出 `package-manifest.json` 与 `package-qa.json`。创建阶段意外中断、但 ZIP 已落盘时，可以用同一参数追加 `-VerifyExisting`；它只验证既有归档，不重新压缩，也不会修改业务目录。中文路径的清单比对不通过时，归档不得交付，必须用 UTF-8 规则重新生成新文件名的归档。
