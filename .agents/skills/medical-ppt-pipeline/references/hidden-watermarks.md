# 简易隐藏来源标签

## 默认做法
- `scripts/simple-provenance.py` 只向PNG `tEXt` 块或JPEG `COM` 段写入 `medical-ppt-container-tag-v1:<16位资产ID>`。
- 资产ID取写入前文件SHA-256的前16位；侧车记录保存完整写入前/后SHA-256。
- 不修改像素、不重新编码、不生成私钥、不写文件名、PPT内容、账号或机器信息。
- 本地 PhotoCraft 成品默认自动写入。用户明确要求纯净容器时使用 `-DisableProvenanceTag`。

## 老师软件或已有图片
保留原图，写入独立目录：
```powershell
& scripts/apply-provenance-tag.ps1 -InputPath <图片或目录> -OutputDir <独立输出目录>
```

验证：
```powershell
python -X utf8 scripts/simple-provenance.py verify <候选图> --expected-asset-id <资产ID>
```

## 边界
- 这是便于本地追踪的隐藏元数据标签，不是防伪水印、DRM或版权证明。
- 文件原样复制时标签保留；微信等平台重压缩、转格式或清理元数据后可能消失。
- 对外识别继续依赖右上角“成品”印章；长期追溯依赖归档中的完整SHA-256和运行报告。
