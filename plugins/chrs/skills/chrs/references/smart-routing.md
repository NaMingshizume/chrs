# CHRS 0.5.0 智能路由

开启插件后，当前主代理先判断是否值得委派，再选子模型；不会切换正在使用的主模型，也不会额外启动一个分类代理。A/B/C 与 AUTO/CONFIRM 分别控制协作结构和调用审批。

## 模型与参数

默认 smart_routing=true，省额度优先，允许发现账号全部型号。未建档的型号保持 candidate，不会自动调用。初始三个型号的任务档案是可修改的配置基线：Luna 偏实现/排错/测试/提取，Terra 偏分析/研究/审查，Sol 可接复杂任务；这些不是实测优劣结论。偏好顺序不是价格或额度换算。同一任务按能力筛选后使用偏好更靠前的型号；复杂任务直接选合适能力，不逐级试弱模型。

默认按简单/中等/复杂选择 low/medium/high，具体强度必须由原生可用列表支持；必要时只向可支持的更高常规强度调整。用户指定强度不支持时报错。自动路由不使用 max/ultra，避免额外自发委派。未知新型号先收录，明确建档并附依据后才能自动参与；用户在本次请求中明确指定的型号可绕过自动能力档案筛选，但不能绕过账号可用性、禁止名单、强度和权限限制。

设置在项目 chrs.json，可用 set-settings 的 SmartRouting（布尔）、ModelAllowlist / ModelDenylist（数组）修改。空允许列表表示所有有档案的账号可用型号均可参加。可手动关闭智能路由继续使用旧命令。`.chrs/model-profiles.json` 支持 models 字典，按型号 ID 设置 status=eligible/candidate、kinds、complexities、preference 整数和非空 evidence。首次为新型号建档须基于官方信息或经用户授权的验证；不能偷偷做大规模试用。

## 控制接口

以下从 skills/chrs 目录执行，替换授权项目路径。先使用官方提供/当前环境可用的 Python 3.11+；不要为此自动安装依赖。

```powershell
python -B runtime/router.py catalog --root C:\project --cli C:\official-codex\codex.exe
python -B runtime/router.py registry --root C:\project
python -B runtime/router.py plan --root C:\project --request C:\project\.chrs\request.json --save .chrs/routes/task-1.json
.\runtime\chrs.ps1 propose -Root C:\project -BatchId task-1 -ParentSessionId actual-parent-session-id -RoutePlanPath C:\project\.chrs\routes\task-1.json -AcceptanceContractPath C:\project\.chrs\acceptance\task-1.json -Scope '授权作用域' -UserScope '用户需求及授权' -Budget '最多六次槽位含返工' -Tools '实际工具' -ExtraCost '已知费用或未知' -PermissionRequirements '所需权限'
```

上例是写入任务，先按[可执行验收](acceptance.md)创建契约。纯只读任务可省略 `-AcceptanceContractPath`。

PS 控制脚本优先使用显式 PythonExecutable、CHRS_PYTHON、官方缓存运行时，最后才尝试非 Windows 商店别名的 python.exe。没有解释器时清楚报错，不修改全局设置。

请求包含 task_id、task、work_mode（可选）、complexity、need_independent_review、subtasks。每个子任务包含 id、role=Luna/Terra、task、kind、complexity、inputs、outputs、acceptance、independence、benefit、files_to_write、depends_on；可额外指定 model 和 effort。kind 为 implementation/debug/testing/extraction/analysis/review/research。复杂度 simple/moderate/complex。说明应是实际判断，不是模板填充。

```json
{"task_id":"repair","task":"修复并验证模块缺陷","complexity":"moderate","subtasks":[{"id":"fix","role":"Luna","task":"修复明确缺陷并测试","kind":"debug","complexity":"moderate","inputs":"模块路径与复现步骤","outputs":"补丁及测试结果","acceptance":"复现测试通过且不引入回归","independence":"修改范围清楚","benefit":"实现足够独立，预计收益超过交接和复核成本","files_to_write":["src/module.py"],"depends_on":[]}]}
```

小任务或收益不足走 A。B 一个执行者；C 一至两个执行者加一个独立审查角色，总数最多三。Terra 只读，files_to_write=["none"]。审查最终修改的 review 任务必须依赖全部执行者；基于原始材料的 analysis/research 可以独立并行。写入相同或父子路径的任务必须有依赖顺序，不能同时改。计划输出实际型号、强度、理由和 waves；actual_agents_launched 固定为 0。

catalog 只调用官方 app-server model/list，包括分页，写项目 .chrs/model-catalog.json，不启动模型。目录超过60分钟需刷新；账号权限可能变化，缓存不能代替运行验证。plan/validate 不派发代理；由加载技能的当前主代理按原生参数真正启动。只给计划不调用，不算完成委派。

## 执行与复核

preview → 必要时人工 approve → begin → dispatch-plan → 原生 spawn。按 schedule.waves 分批；每批相关任务完成并核对结果后再解锁依赖。task_name 包含尝试次数，必须保持返回值，以便匹配该次派发的会话来源；旧尝试不能用于新尝试验收。提案绑定 ParentSessionId（默认 CODEX_THREAD_ID），不能在事后换父会话。CONFIRM 仍属交互工作流要求，不是平台权限锁；若同一提案有多次实际启动批次，每一批都须按技能向用户确认，提案批准不能被解释成后续所有批次通行证。

```powershell
.\runtime\chrs.ps1 record-run -Root C:\project -BatchId task-1 -WorkerId fix -SessionFile C:\native\child.jsonl -TurnId actual-turn-id -ParentSessionId actual-parent-id
```

读取原生父子来源、task_name 对应 agent_path、turn_context 的真实模型/强度及完成事件，写最小运行证据。身份不匹配则 BLOCKED，缺失证据不算通过；本地文件并非签名证明。Token/金额不可得时留空，不能由调用槽位或耗时估算。根代理还须检查实际补丁、测试和独立证据，最后 review PASS。执行者和审查者不能自行作最终验收。

需要换模型时先记录 REWORK，再生成同一 task_id、模式、工人及文件范围的新计划；revise-route 要求失败证据及理由，保留快照和尝试次数，禁止重置预算。CONFIRM 重新批准。额度或权限用尽时不可通过换任务编号继续调用。根接管仍须测试，并明确哪些子代理没有运行。

## 兼容及能力边界

旧项目和提案继续可读；原手动模型入口、图标、插件 ID、审批、返工和独立验收保留。新日志仅在当前授权项目，官方插件目录不存任务状态。自动评估是主代理遵守技能执行，Python 负责确定性筛选和约束，不是全局后台服务或平台级强制拦截。复杂费用预测、自动基准训练和事务回滚不在本轮范围。

根接管后若继续使用助手产出，仍须有对应原生型号证据；若完整重做所有任务，可用 review -TakeoverMode redo，并提供覆盖全任务的实际验证及独立证据，记录中明确不复用助手结果，不能冒称未运行的子代理已执行。
