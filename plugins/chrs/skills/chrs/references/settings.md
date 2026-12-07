# CHRS 设置

默认仍是 Sol 负责规划和验收，子代理使用 `gpt-6-luna/high`。先评估 0 子代理，有收益才调用；更改模型不会自动增加代理数。

## 直接用中文设置

选择 CHRS 插件后，可以说：

- “CHRS 设置：子代理用 gpt-6-luna，强度 high，最多 2 个，AUTO，保存到当前项目。”
- “这次子代理改用 gpt-6.1-sol，强度 medium；不要改默认设置。”
- “只让主代理做，禁止启动子代理。”
- “查看 CHRS 当前设置。”

持久设置写入当前授权项目的 `chrs.json`，同步该项目中标记的 AGENTS 规则。未初始化时先 init；已有项目保持原设置，只修改明确指定的字段。不向插件缓存或全局 Codex 配置写任务设置。没有项目时可仅遵守本次要求，不创建持久文件。

## 可调整项

| 设置 | 参数 | 范围 / 默认 |
| --- | --- | --- |
| 子代理默认模型 | `-Model` | 模型 ID；默认 gpt-6-luna |
| 子代理推理强度 | `-Effort` | low / medium / high / xhigh / max / ultra；默认 high |
| 主代理推理强度 | `-RootEffort` | 同上；新项目默认 high，旧项目保留原值，仅配置值 |
| 并发上限 | `-Count` | 0–3；默认上限 3，0 禁止委派 |
| 审批模式 | `-Mode` | AUTO / CONFIRM；默认 AUTO |
| 路由策略 | `-Strategy` | adaptive / direct；默认 adaptive |
| 每批调用槽位（含返工） | `-MaxHelperCalls` | 0–30；默认 6 |
| 返工上限 | `-MaxReworks` | 0–2；默认 2 |
| 耗时提醒 | `-WarnAfterMinutes` | 正整数分钟；默认 30 |

强度选项是否可用取决于具体模型、客户端和账号。CHRS 只校验设置格式，调用时必须核对可用性；遇到不支持的组合须报告并停止，不能偷偷换模型或强度。高强度不保证更省额度。角色模型可用 -RootModel / -Model / -TerraModel 调整，默认主代理仍是 gpt-6.1-sol。

## 控制脚本

以下从本插件 `skills/chrs` 目录执行；项目路径需替换为实际授权目录。

```powershell
.\runtime\chrs.ps1 show -Root C:\authorized-project
.\runtime\chrs.ps1 init -Root C:\authorized-project
.\runtime\chrs.ps1 set-settings -Root C:\authorized-project -Model gpt-6-luna -Effort high -Count 2 -Mode CONFIRM
.\runtime\chrs.ps1 set-settings -Root C:\authorized-project -Strategy direct
```

仅传入要修改的字段。多项设置先验证再保存，非法输入不产生部分更新。旧 `set-mode`、`set-reasoning` 等入口继续兼容。状态字段 `luna_model` / `luna_reasoning_effort` 沿用旧名，现表示执行子代理的默认模型和强度。

`propose` 可额外指定 `-Model <模型ID> -Effort <强度>`，仅覆盖这一批。模式 B 内部使用同一组合；模式 C 自动添加独立 Terra 组合，合计同一预算。模型和强度进入提案摘要及审批记录。之后修改默认值不改变现有批次；返工继续使用批次组合，并遵守原审批要求。`dispatch-plan` 在 begin 之后输出明确的原生调用参数，不启动模型，不作为实际执行证据。直接用原生工具传入这些值并核对实际子代理元数据。

## 官方配置与当前会话

设置 CHRS 状态不切换正在运行的主代理。需要导出官方项目配置时，明确执行：

```powershell
.\runtime\chrs.ps1 export-config -Root C:\authorized-project
```

此命令会写项目 `.codex/config.toml` 和 `.codex/agents/luna.toml`，包括模型、推理强度、并发及既有权限默认项；不写全局配置。Count=0 或 direct 会导出 agents.enabled=false。导出后在新会话验证加载结果。

官方自定义代理文件中的模型和强度优先于启动参数，因此临时换模型时应使用不固定冲突值的原生代理类型。不能指定模型/强度的工具应如实报告限制；不能把配置文件、调度计划或显示名当作真实运行证明。[官方子代理配置说明](https://learn.chatgpt.com/docs/agent-configuration/subagents)。CONFIRM、预算和文件所有权仍属工作流规则，不是平台级权限控制。

0.4.0 新增 WorkMode=A/B/C/AUTO、RootModel、TerraModel、TerraEffort。Luna 命名的旧并发字段现为包括 Terra 的总上限。见 [三模式说明](three-modes.md)。模式 C 每个角色有各自配置，不再整批同一模型；propose 的 Model/Effort 临时覆盖仅用于执行者。
