# 架构说明

## 主流程

```mermaid
flowchart LR
    A[已授权 PPT 副本] --> B[输入发现与完整性检查]
    B --> C[预检: 页数 / 比例 / 标题 / 风险]
    C --> D[批次计划与素材注册表]
    D --> E[PowerPoint 单页导出]
    E --> F{PhotoCraft 路由}
    F -->|2 拼| G[横版成品]
    F -->|3 拼| G
    F -->|5 拼| G
    F -->|单文件失败| H[老师软件回退]
    G --> I[封面 / 指纹 / 溯源]
    H --> I
    I --> J[账号主题与产物审计]
    J --> K[待发布包 / 草稿 dry-run]
    K --> L[摘要 / 仪表盘 / 保留期]
```

## 分层

| 层 | 职责 | 当前实现 |
| --- | --- | --- |
| 契约层 | 输入格式、状态语义、平台/安全边界 | `SKILL.md`, `references/` |
| 编排层 | 批次计划、多账号执行、resume/retry/fallback | PowerShell |
| 领域层 | 标题归一化、素材选择、指纹、封面和审计 | Python + PowerShell |
| 执行器层 | PowerPoint COM、PhotoCraft CLI、老师软件回退 | Windows 本地适配器 |
| 状态层 | 素材占用、账号上下文、运行报告 | SQLite + JSON + Markdown |
| 交付层 | 封面、待发布包、草稿与存储清理 | Python/PowerShell |

## 并发模型应该如何演进

并发不应等于“同时启动尽可能多的 PowerPoint”。这条流水线有三种不同资源：

- CPU/文件类：哈希、ZIP 校验、标题分析、图像元数据，可以多工作者并发。
- Office COM 类：PowerPoint 导出更适合受限并发或单专用工作者，需要超时和进程健康检查。
- PhotoCraft/GPU/桌面类：需要按实际执行器建立信号量，桌面回退保持串行。

因此后续调度器应该使用“有界队列 + 资源类型信号量 + 幂等作业状态”，而不是盲目并发。

## Rust 的合理边界

Rust 最适合新增一个 `pipeline-core`，负责可移植、高并发且可单测的部分：文件发现、哈希、PPTX/ZIP 完整性检查、JSON 计划验证、作业队列、状态机与指标。PowerPoint COM、现有 PhotoCraft 参数和老师软件仍保留为 Windows 适配器。

这样 Rust 解决真问题，同时不要求为了换语言重写已验证的图像业务规则。

## 数据边界

- GitHub：代码、脱敏配置样例、测试 fixture、架构和验收文档。
- 本地工作区：真实 PPT、账号资产、模板图、缓存、运行记录与密钥。
- 外部平台：只在对目标账号和批次获得明确授权后才允许写入。
