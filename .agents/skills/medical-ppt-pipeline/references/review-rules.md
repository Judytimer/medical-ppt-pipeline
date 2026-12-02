# 逐页检测标准及证据
## 第一关：主题与资料结构
- `CROSS_DOMAIN`: 临床/护理PPT混入房地产、采购、广告、财务或品牌营销等明显不相干内容，给出具体页码和词句；区分合理跨领域案例。
- `PLACEHOLDER`: xxxxx、xxxx、待补、未知年份等未填值。
- `INCONSISTENT_TIMELINE`: 同一病例入出院/手术/撤机日期相互矛盾。不能凭猜测更改。
- `PRIVACY`: 姓名、住院号、联系方式、可识别脸部、病历、未成年人详情。必要时先脱敏并获得授权，不能只靠删除姓名认定充分匿名。
- `DUPLICATE`: 意外的重复内容或重复手术经过。重复目录/封面不算错误。
## 第二关：医学审核待办
- `CLINICAL_CLAIM`: 疗效、结局、诊断标准，必须与来源和最新有效指南人工核对。
- `MEDICATION`: 药名、剂量、途径、频率、尤其儿童病例，必须人工专业复核。
- `UNIT`: mmol/L、mg、ug/kg/min、%等数字单位和阈值异常；自动化可标记但不能自主纠正。
- `PRIVACY`, `COPYRIGHT`: 任何高风险未解决均不得发布。
## 第三关：拼图技术校验
- `RENDER_FAILED`: 无法从源PPT忠实渲染整页，进入BLOCKED。
- `LAYOUT_UNVERIFIED`: 与老师原图无法确认一致，只能作为试验成品。
- `MISSING_PAGE`, `ORDER_MISMATCH`, `CROP`, `LOW_READABILITY`, `FONT_SUBSTITUTION`: 有异常就暂停公开发行。

## 判定口径
- 逐页输出：`file`, `slide`, `category`, `severity`, `evidence`, `action`。
- 专题一致 ≠ 临床正确；制作适配 ≠ 允许发布；文本扫描未命中 ≠ 完整审校。
- 对于疑似个人隐私，任何日志及公开视频只保留类别与页码，不重复个人标识。
