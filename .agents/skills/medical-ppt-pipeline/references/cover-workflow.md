# 医护课件封面工作流

## 目标

用无文字母版批量生成封面。普通账号使用1200×1600专科母版和栏目组件；`ppt赶稿库` 使用三款头像母版自动轮换，并在同一生产流程中生成横版1200×510与竖版1200×1600两份封面。模型只在新增母版时参与；文件名、标题、期号、章节数量和栏目文字全部由本地脚本确定性写入。

## ppt赶稿库三款头像轮换

1. 母版固定为 `assets/avatar-cover-templates/20261120-v2-variable-top/guide.png`、`case.png`、`scene.png`，不再使用旧13主题封面。
2. 生产清单不传主题判断；以账号内成品序号为 `issue_no`，脚本按 `(issue_no - 1) % 3` 轮换 `guide → case → scene`。显式主题只用于测试或人工排错。
3. 经常变化的主标题和期号在上方，固定的“护理专题 / 病例复盘 / 临床情景课”在下方。主标题最多两行，带描边与阴影，必须避开人物和固定装饰区。
4. 主标题超过12个中文宽度单位时停止并要求计划提供 `cover_short_title`；不得自动摘要、截断或为了塞入而覆盖人物。
5. 每张封面写出同名 `.layout.json`；生产批次必须生成 `avatar-cover-rotation-audit.json`，并在入库后核对生成版与安装版 SHA-256。

## 横版头像封面（头条大图 1200×510）

横版是竖版头像封面的配套形态，用于公众号头条等横图位，不复用竖版坐标。

1. 母版固定为 `assets/avatar-cover-templates/20261129-landscape-v1/guide.png`、`case.png`、`scene.png`，三款人物居右、左侧标题留白；轮换规则与竖版一致，按 `(issue_no - 1) % 3` 轮换 `guide → case → scene`。
2. 渲染器为 `scripts/build_avatar_landscape_covers.py`，画布 1200×510（约 2.35:1）；标题、期号、栏目签、描边阴影、12 单位上限、保护词与竖版同一套校验，输出同名 `.layout.json`。
3. 清单字段与竖版一致：`project_name`、`title`、`short_title`（超 12 单位时）、`issue_no`、`template`、`filename`；安装清单另补 `display_title`、`business_state`、`source_ppt`、`cover_path`、`expected_collage_count`。
4. `avatar_dual_v1` 对同一渲染清单运行横、竖两个脚本；横版写入运行目录 `covers/`，竖版写入 `covers-portrait/`，两边都必须有同名 `.layout.json` 并通过同一轮换检查。
5. 安装复用 `install-cover-batch.ps1` 两次：横版显式传 `-CoverWidth 1200 -CoverHeight 510` 并安装为 `成品封面图.png`；竖版传 `-CoverWidth 1200 -CoverHeight 1600 -OutputName 成品竖版封面图.png`。业务目录的有封面项目必须恰好同时存在这两份规范文件。
6. 计划内 `include_cover=false` 的项目两版都不生成、不安装；是否为无封面项目新增封面需单独明确授权。

```powershell
python scripts/build_avatar_landscape_covers.py manifest.json --out-dir runs/avatar-landscape-preview
& scripts/install-cover-batch.ps1 -ManifestPath run/install-manifest.json -RunDir run `
  -PendingRootOverride 'F:\医疗\医疗拼图\待发布\ppt赶稿库\待发布N' `
  -CoverWidth 1200 -CoverHeight 510 -Apply
```

## 真实结构优先

1. 运行 `scripts/extract-ppt-outline.ps1`，直接读取 PPTX 内部 OOXML；不依赖 PowerPoint 窗口，也不修改源文件。
2. 有目录页时优先使用目录中的一级章节，过滤封面、目录、致谢等非正文项目。
3. 没有目录页时，根据连续页面的一级标题合并为3至6个内容块。不得为了凑成4项而拆分或补写。
4. 栏目文字应直接、简短且能对应原文。可去掉“第一部分”等序号，不得改变医学含义。
5. 源 PPT 版本必须与业务目录中的拼图数量相符；按页数路由公式反查不一致时停止并核对版本。

## 自适应组件规则

最终画布默认1200×1600；栏目组件的字号和高度不是常量。

1. 根据 `points` 数量选择 `sections_3.png` 至 `sections_6.png`。
2. 先用该栏数的基准字号测量每个栏目。全部未溢出时，直接复用透明组件，不重新绘制。
3. 仅有轻微溢出时，统一缩小栏目字号，保持所有栏文字视觉一致。
4. 到达安全最小字号仍溢出时，增高栏目组件并把超长栏目分为两行；不得裁切、挤入相邻栏或静默省略。
5. 两行和最小字号仍无法容纳时明确报错，要求缩短栏目名称或调整结构。
6. 标题同样先测量；优先自然断句为两行，再缩字号。不得让标题覆盖副标题胶囊。
7. 每张封面写出同名 `.layout.json`，记录 `layout_mode`、字号、组件尺寸、是否复用和换行项目。

## 执行

```powershell
& scripts/extract-ppt-outline.ps1 -InputPath @('a.pptx','b.pptx') -OutputJson outline.json
python scripts/build_medical_covers.py manifest.json --out-dir covers
```

清单字段：

- `project_name`：业务项目文件夹名，只用于待发布/归档目录的精确匹配，不作为展示标题的隐式来源。
- `display_title`：封面展示标题，不含自动追加的 `PPT`；优先取PPT标题页。
- `source_ppt`：源PPTX绝对路径，用于核对文件名和标题页。
- `title_lines`：可选，人工确认的自然断句。
- `background`：无文字专科母版绝对路径。
- `points`：3至6个真实章节标题。
- `filename`：输出 PNG 文件名。
- `cover_path`：生成后封面的绝对路径，或相对清单目录的路径。
- `business_state`：`pending` 或 `archive`，确保归档项目在原位置补封面，不重新进入待发布。
- `expected_collage_count`：可选；安装后校验正文拼图数量未变化。
- `title`：旧清单兼容字段；新批次不得用它代替 `project_name` 和 `display_title`。

## 项目名与展示标题

1. `project_name` 必须和业务文件夹完全一致，任何后缀、空格或括号都不能模糊匹配。
2. `display_title` 应对应PPT前两页的标题文本，可以去掉文件名中的“PPT”“课件”“带参考文献”“(1)”等非展示后缀，但不得改变医学含义。
3. 批量安装器验证归一化后的 `display_title` 是否完整出现在PPT前两页的任一文本框中，并比较源文件名与展示标题；标题和副标题被PPT合并为同一文本框时不误报。差异写入 `SOURCE_FILENAME_TITLE_MISMATCH` 或 `DISPLAY_TITLE_NOT_FOUND_ON_FIRST_TWO_SLIDES`。
4. 标题差异是告警，不自动重命名业务目录；标题页缺失或判断不确定时保留告警供人工复核。

## QA

- 校验输出为1200×1600，并保存 PNG。
- 普通账号封面底图只允许使用 `assets/cover-backgrounds/20261024-v1/approved-cover-backgrounds.json` 中登记且 SHA-256 一致的13套母版；`ppt赶稿库` 只允许使用上述三款头像母版及固定轮换，不得回退旧13主题。
- PhotoCraft 拼图背景、`bg_*.png`、在线风景图或任何未登记底图一律判定为 `FAIL`，不能因画面看起来合适而放行。
- 六账号普通封面运行 `audit-cover-account-theme.py`；`ppt赶稿库` 对横、竖两版分别检查自动轮换结果、布局报告、生成文件尺寸和入库哈希，并检查业务目录恰有两份规范封面。正常路径完全脚本化。
- 检查标题、副标题、编号和栏目文字完整可读，无裁切、覆盖或越栏。
- `component_reuse` 可做批量抽检；`font_adjusted` 和 `component_resized` 必须目视检查首张。
- 用户已确认原创版权；默认不追加医学、隐私或版权人工复核。

## 批量安装与QA

批量任务使用生成清单一次完成预检、安装和QA：

```powershell
& scripts/install-cover-batch.ps1 `
  -ManifestPath 'run\cover-batch-manifest.json' `
  -RunDir 'run'

& scripts/install-cover-batch.ps1 `
  -ManifestPath 'run\cover-batch-manifest.json' `
  -RunDir 'run' `
  -Apply
```

安装前先运行封面底图审查；安装后用同一命令再次运行，确认业务目录封面与生成版哈希一致：

```powershell
python scripts/audit-cover-background-selection.py `
  --selection '<运行目录>\selection-manifest.json' `
  --cover-manifest '<运行目录>\covers\cover-batch-manifest.json' `
  --pending-root 'F:\医疗\医疗拼图\待发布\ppt赶稿库\待发布N' `
  --approved-root 'F:\医疗\医护资料\assets\cover-backgrounds\20261024-v1' `
  --output '<运行目录>\cover-background-audit.json'
```

- 若本轮曾生成过错误封面，把其目录作为 `--forbidden-root` 传入；审查器会额外阻止业务目录成品与错误版本哈希相同。
- 交付报告必须列出每个项目的 `expected_theme`、`actual_theme` 和安装哈希结果，不能只写“封面数量正确”。

- dry-run 全批检查通过后才执行 `-Apply`；任何项目精确匹配、源文件、封面尺寸或目标冲突错误都会阻止整批写入。
- 控制台只返回紧凑汇总；完整标题候选、差异告警、源/目标哈希、安装动作、封面数和拼图数写入 `cover-install-dry-run.json` 或 `cover-install-qa.json`。
- 默认保护名为 `待发布2` 的隔离项目；其他隔离目录通过 `-ProtectedProjectNames` 明确传入，并从清单排除。
- `business_state=pending` 安装到待发布；`business_state=archive` 安装到归档。两者均不移动项目。
- 重复执行相同清单时应得到 `skipped_same_hash`，用于幂等性回归。

## 单张安装到待发布目录

封面 QA 通过后属于正常交付动作，不需要用户再次提醒：

```powershell
& scripts/install-cover-to-pending.ps1 `
  -CoverPath 'run\covers\项目封面.png' `
  -ProjectName '项目文件夹名' `
  -Account 'ppt赶稿库' `
  -RunDir 'run'
```

- 只在 `F:\医疗\医疗拼图\待发布\<账号>` 的直接子目录中做项目名完全相等匹配，不使用模糊包含关系。
- 单张安装器默认复制为 `成品封面图.png`。`ppt赶稿库` 的正式双封面批次不走这一单张入口，而由总控分别安装横版 `成品封面图.png` 与竖版 `成品竖版封面图.png`；运行目录中的验收版继续保留。
- 目标不存在或出现多个候选时标记 `REVIEW` 并停止，不新建业务项目目录，也不把归档项目重新放回待发布。
- 目标已有同名封面时：哈希相同则跳过；哈希不同则先把旧版备份到本次运行目录，再替换业务目录中的当前成品。
- 安装成功并核对哈希后，将同目录中 `成品封面图_*.png` 这类旧试做版或带后缀版本备份到运行目录，再从业务目录移除。不得触碰 `拼图_*.png` 等正文素材。
- 复制后校验1200×1600尺寸和源/目标 SHA-256 一致，并把安装结果写入运行记录。
