# CHRS 三模式 / v0.2 策略，插件 0.4.0

| 模式 | 原则 | 流程 | 子代理数 |
| --- | --- | --- | --- |
| A 单模型主义 | 少调度 | Sol 直接完成、工具验证和自审 | 0 |
| B 分工主义 | 明确分工 | Sol 规划 → Luna 执行 → Sol 复核 | 1 |
| C 交叉验证主义 | 独立判断 | Luna 执行 + Terra 独立分析/审查 → Sol 裁决 | 2–3（合计） |

角色与型号分离。新项目 Sol 默认 gpt-6.1-sol/high、Luna gpt-6-luna/high、Terra gpt-6.1-terra/high。旧项目保留原参数。主模型配置不切换当前会话。

选择插件后可说：“CHRS 自动选 A/B/C”；“这次模式 B”；“这次模式 C，Terra 用 6.1 Terra/high”；“只用模式 A”。模式 C 默认一执行者一审查者；第三个单元只有独立执行范围时才增加。并发上限合计 3，不是 Luna 三个外加 Terra。

## 项目控制

```powershell
.\runtime\chrs.ps1 set-settings -Root C:\project -WorkMode AUTO -TerraModel gpt-6.1-terra -TerraEffort high
.\runtime\chrs.ps1 set-settings -Root C:\project -WorkMode A
.\runtime\chrs.ps1 route -Root C:\project
```

route 不写文件、不派发代理。缺少拆分依据时返回 A。提供五项有内容的判断：`-IndependentTask`（为何可独立）、`-TaskInputs`、`-Deliverables`、`-AcceptanceCriteria`、`-Benefit`（预计收益为何超过调度成本），才可能推荐 B；另加 `-NeedIndependentReview` 且上限至少 2，可推荐 C。这些是主代理需判断并核实的输入，不是机器已证明的收益。

propose 同样要求这五项以及已有的作用域、文件、任务、权限、预算、输出及验证参数；用 `-WorkMode B/C` 明确方案。B 恰好一个任务；C 的 AgentTasks 最后一个任务给 Terra，其余给 Luna。每批角色/模型/强度快照纳入审批摘要，改默认值不改批准批次。begin 仍不启动模型，dispatch-plan 仅生成原生调用参数。CONFIRM 要对每批及返工重新批准。切到 A 或上限 0 会阻止既有待调度批次。

Terra 先基于原始材料独立形成意见；若检查最终代码，必须等代码稳定并针对同一版本审查。不要让 Terra 与 Luna 修改同一文件。dispatch-plan 的任务正文包含角色、作用域和验证要求；Terra 的只读要求属于工作流约束，实际权限继承当前会话。

所有后续 review PASS 必须同时给 `-Verification` 和 `-IndependentEvidence`，由根整合者登记。仅写一句“测试通过”并不是充分证据；根代理须读取实际测试结果/审查报告。ReviewNotes 记录冲突、缺陷及裁决。旧批次仍能读写，不能篡改历史摘要或伪造补充审查。旧批次今后登记 PASS 也要求补充实际独立验收证据，已有历史记录保持原样。A 无独立模型审查时保持 independent_review=false；可以有独立工具验证，不应把所有小任务升级成 C。

## 本轮边界与后续

本轮保留控制脚本，不重写 Controller。角色注册由项目模型映射及批次快照实现；可用性由实际原生运行核对，未执行不标可用。保留 evidence 工具的实际模型/耗时信息；未提供 Token、账户额度或金额时不估造费用。冲突通过根审查记录处理。回滚使用用户项目版本控制/已记录备份，禁止自动覆盖未提交改动；没有版本控制时先保存明确文件备份，插件不提供通用事务回滚。

历史基准 22/22 对 22/22，9:33/约5% 对 6:47/约4%，仅单次观测。新的 A/B/C 基准方案是三类相同输入任务、相同验收、隔离副本、记录正确率/通过率/耗时/可获得的 Token 或额度/返工回滚次数；缺失指标留空，禁止用调度槽位换算钱。运行完整矩阵需另外明确预算，性能收益尚未证明。

官方型号与配置：[模型说明](https://learn.chatgpt.com/docs/models)、[子代理说明](https://learn.chatgpt.com/docs/agent-configuration/subagents)。
