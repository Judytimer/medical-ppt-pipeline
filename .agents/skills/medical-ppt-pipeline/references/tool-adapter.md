# 执行器适配：本地优先，老师软件回退

## 本地 PhotoCraft
- 带标题16:9工程先使用 `photocraft-local.md` 和本技能脚本；这是用户明确指定的默认省词元路径。
- 页数路由为2—30页布局2、31—45页布局3-2、46页及以上布局5。布局3-2与5拼尾张按老师软件行为从末页向前补满3或5页。
- 预检或执行失败时记录 `LOCAL_FALLBACK`，不要反复尝试。无标题布局、非16:9或要求老师软件像素级原生效果时不走本地快路径。

## 老师软件：本工作区已验证接入

## 已知
- 程序：`F:\医疗\DocPubAssistant.exe`，依赖工作目录 `F:\医疗`。
- 未运行时通过工作区 `scripts/start-docpubassistant.ps1` 启动，不直接调用可执行文件，不使用终端窗口或 Windows Run 对话框启动。
- 使用原生 Computer Use。列出原生应用/窗口后，只操作标题以“文档助手”开头的主业务窗口；同进程的附属窗口不作为输入目标。
- 已验证带标题 `布局5` 可生成 1200×1600 拼图；圆角20、阴影开启、标题仿宋黑色48、标签关闭、水印关闭。
- 2026-10-20 已用独立3页样本实测 `布局3-1` 与 `布局3-2`。`3-1` 采用重复缩略图，较少见；`3-2` 为三张主图直排。2026-10-21 已用38页真实工程验证本地整份3-2，用47页真实工程验证本地5拼及尾张向前补齐。

## 每次调用
1. 读取工作区 `AGENTS.md` 中的原生应用路由并完整读取 `computer-use` 技能、guidance 与 confirmations。
2. 列出原生窗口，核对 `process:F:\医疗\DocPubAssistant.exe` 进程及“文档助手”主窗口；不要把浏览器可用误判为桌面软件可用。
3. 每次动作基于当前窗口状态或本工作区已验证控件；界面变化后重新观察，不能沿用失效坐标。
4. 记录真实输入目录、输出目录、背景图、布局和完成状态。文件系统出现成品不等于视觉验收完成。
5. 原生截图接口若返回不支持，不把这误判为软件不可用；保留错误信息，继续用真实输出做只读验收，且不混用自研 UI 自动化。
6. 老师软件生成结束后保留原图，按 `hidden-watermarks.md` 用 `apply-provenance-tag.ps1` 输出到独立目录并检查来源标签；标签后处理不是老师软件原生能力，报告必须分开标注。

## 工具优先级与回退
- 带标题布局2/3-2/5由本地 PhotoCraft 优先；老师软件是失败回退和非本地校准模式的默认执行器。
- 本地失败后只对失败或未处理的PPT调用老师软件，并沿用背景映射。老师软件再失败时记录 `BLOCKED`，不得伪造输出。
- 不擅自引入 LibreOffice、其他商用软件或新的自研布局作为等价替代。
- 只读取用户指定 PPT，输出至独立运行目录；不登录公众号，不自动上传或发布。

## 已验证配置
```
TOOL_ENTRY: F:\医疗\DocPubAssistant.exe
TOOL_VERSION: UI_TITLE_REPORTS_ACTIVATION_DAYS; NUMERIC_VERSION_NOT_VERIFIED
OPERATIONS: PPT_COLLAGE_LAYOUT5_VERIFIED; LAYOUT3-1_AND_3-2_REFERENCE_SAMPLES_VERIFIED
CURRENT_ACCESS: NATIVE_COMPUTER_USE
FIRST_SAMPLE_PROOF: 医疗拼图/第一批成果-20261016
LOCAL_OPERATION: PHOTOCRAFT_AUTO_ROUTE_LAYOUT2_LAYOUT3-2_LAYOUT5_CALIBRATED
LOCAL_STABILITY_PROOF: 医疗拼图/photocraft-双拼试制-20261020/stability-test-5x; 医疗拼图/photocraft-三拼校准-20261020/stability-32-3x; F:\医疗\_runs\20261021-layout-threshold-calibration
```
