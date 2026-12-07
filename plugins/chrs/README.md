# Chihaku · CHRS

0.6.0 新增[可执行验收](skills/chrs/references/acceptance.md)：工程委派在开工前绑定验收条件，执行实际检查、保存原始日志及文件指纹；失败、缺失、不同批次/轮次或过期证据无法通过该控制器的 PASS。保留默认0子代理与全部现有路由、审批和预算。旧记录仍可读取，标为未结构化证据。

新增智能路由：开启插件后由当前主代理评估任务，按能力档案、账号可用性、预算及依赖选择子模型与强度，然后用官方原生工具真正派发。省额度优先，未知型号只列候选。详见 [智能路由](skills/chrs/references/smart-routing.md)。

新增 A 单模型主义 / B 分工主义 / C 交叉验证主义，AUTO 默认按任务收益选最小模式。角色与模型分离，Terra 默认 gpt-6.1-terra/high 做独立分析与审查。支持合计 0–3 个原生子代理的按需协作。详见 [三模式说明](skills/chrs/references/three-modes.md)。默认 Sol 规划与验收、Luna/high 执行；先评估 0 子代理，委派需要足够收益。

本版新增统一设置入口：可以用中文指定子代理模型、推理强度、并发、AUTO/CONFIRM、直接执行策略、调用槽位、返工上限和耗时提醒。支持仅本批覆盖模型和强度；默认设置修改不会改变已创建批次。详见 [设置说明](skills/chrs/references/settings.md)。不支持的模型组合须报告，不能静默替换。

任务设置保存在当前授权项目。`skills/chrs/runtime/chrs.ps1 show` 无需初始化，`init -Root <项目>` 创建状态。设置命令只修改 CHRS 状态，明确执行 `export-config` 才导出到项目 Codex 配置。旧 schema 0.1 状态及旧命令兼容。

`skills/chrs/runtime/inspect.py doctor` 检查注册、源目录、缓存一致性和官方技能加载；需要 Python 3.11+。`evidence --session <JSONL>` 提取最小运行元数据。健康检查成功不代表未来重启永不丢失或当前桌面已刷新。

通过 Codex CLI 注册市场和安装插件后，可以直接运行诊断。旧版个人市场注册是兼容路径。参见[工作流](skills/chrs/references/workflow.md)和[平台边界](skills/chrs/references/platform-limits.md)。
