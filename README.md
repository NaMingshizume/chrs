# Chihaku · CHRS

CHRS 是一个为 Codex 设计的任务分流和工程验收插件。小任务由当前主代理直接完成。可拆分的任务按账号可用模型、推理强度和任务范围选择子代理，最多同时安排三个。主代理负责检查和交付。

**工程验收**会提前定义可检查的结果。运行检查后，控制器会核对退出状态、原始日志和文件指纹。失败或过期的检查记录无法用于该流程的验收。对于运行效果、界面体验和检查覆盖范围，主代理仍需审查实际结果。

<img src="plugins/chrs/assets/chihaku.png" width="88" alt="Chihaku · CHRS 插件图标">

**[安装 CHRS](#在-windows-安装)** · [协作与验收模式](#协作与验收) · [配置参考](plugins/chrs/skills/chrs/references/settings.md)

可以从一句话开始：「先列出验收条件，再决定是否需要子代理。」CHRS 会按任务范围选择直接处理、分工执行或独立审查，并保存可复核的检查记录。

## 在 Windows 安装

需要支持 `codex plugin` 的 Codex CLI、PowerShell 7 和 Python 3.11 或更新版本。Python 用于模型目录、验收和诊断。原生子代理和具体型号的可用性取决于当前 Codex 会话、账号和设置。

下载并解压仓库源码，或在 GitHub 上复制仓库地址后克隆。在包含 `.agents/plugins/marketplace.json` 的仓库根目录打开 PowerShell：

```powershell
codex plugin marketplace add .
codex plugin add chrs@chihaku-local
```

把源码保留在稳定目录，以便以后重新安装。已使用同名个人市场的用户，请先确认 `codex plugin marketplace list` 显示的来源，避免混用两份安装。新开 Codex 聊天并选择 **Chihaku · CHRS**。可以从这句话开始：

> 用 CHRS 修复这个问题。先列出验收条件，判断是否需要子代理，再根据实际检查结果交付。

不经聊天也可以检查控制器是否可用。在仓库根目录运行以下只读命令，将路径替换为一个已有的项目目录：

```powershell
pwsh -NoProfile -File ./plugins/chrs/skills/chrs/runtime/chrs.ps1 show -Root 'C:\path\to\project'
```

## 协作与验收

| 模式 | 默认分工 |
| --- | --- |
| A | 当前主代理直接完成，0 个子代理 |
| B | 一个执行者，主代理复核 |
| C | 一至两个执行者加一个独立审查者，主代理整合并验收 |

模式和审批是两项设置。AUTO 可按收益选择协作方式，CONFIRM 要求派发前明确确认。CHRS 使用当前会话的原生工具，不能切换已经运行的主模型。审批和预算由 CHRS 工作流管理，平台工具权限仍由 Codex 管理。项目产生的 `.chrs/` 可能含原始检查日志及本机路径，默认排除在 Git 之外。

- [设置与项目配置](plugins/chrs/skills/chrs/references/settings.md)
- [原生模型调度](plugins/chrs/skills/chrs/references/smart-routing.md)
- [可执行验收](plugins/chrs/skills/chrs/references/acceptance.md)
- [运行证据与平台边界](plugins/chrs/skills/chrs/references/platform-limits.md)

## 维护与验证

验收测试使用真实的本地命令和隔离的测试数据，涵盖失败、超时、篡改日志、文件更新、返工、接管和直接执行。它们不调用模型。测试需要 PowerShell 7 和 Python 3.11+，可指定临时目录存放测试日志和证据：

```powershell
python -B ./plugins/chrs/skills/chrs/runtime/tests/test_acceptance.py --runs (Join-Path ([System.IO.Path]::GetTempPath()) ('chrs-test-' + [guid]::NewGuid()))
```

首发包在 Windows 验证了独立安装和技能加载。多代理效果和额度消耗取决于任务，现有数据不足以做量化承诺。

作者：时雨。可执行验收的设计参考 Lauren Tan 的演讲 [All Code Is Slop (Except Mine)](https://ai.engineer/code/2026/talks/lauren-tan)。

## 许可证

CHRS 采用 [MIT 许可证](LICENSE)。
