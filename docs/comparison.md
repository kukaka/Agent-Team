# Agent Team 与五个开源协作项目的优缺点对比

**比较基线**　Agent Team v0.2.0 · 2026-12-29 · 单机开发，Codex、Claude Code、OpenCode 轮流担任负责人和主程。

> **v0.6.0 更新**　启动器和 Connector 均已改用 Swift，直接采用[负责人模式](../README.md#负责人模式)，通过 MCP 提示负责人尽早派工、按需验收和续接返工。负责人仍由原生客户端控制。原生版会话库与早期版本分开。
>
> **v0.3.0 更新**　下文保留 v0.2.0 的比较基线。会话映射持久化已在 v0.3.0 实现，采用标准库 SQLite，默认保留 30 天，每组配置最多 256 条。详见[重启后找回主程会话](../README.md#重启后找回主程会话)。

**选型结论**　如果日常工作是“在当前对话拆需求，交给一位主程，验收后回到同一原生会话修改”，建议继续用 Agent Team。它最大的便利是能直接在当前目录返工，最大的风险也来自这里。主程的改动会立即和已有改动混在一起，取消任务不会还原文件。若必须先审查、再决定是否把改动带入主目录，优先试用 **aa-blinov/agent-orchestrator**。

本文按仓库默认实现和官方文档比较。外部源码链接固定到本次核对的提交。对接入成本的判断依据是要维护哪些配置、服务和数据，未实测速度、内存、模型费用或代码质量。

## 一眼看出差别

| 项目 | 谁组织工作 | 验收发现问题后 | 改动如何隔离 | 最适合的场景 |
| --- | --- | --- | --- | --- |
| **Agent Team** | 当前对话中的负责人 | 用实现任务 ID 续接原主程的原生会话 | 同一目录的委派串行，直接改当前文件 | 小步开发、多轮返工 |
| **aa-blinov/agent-orchestrator** | 当前 CLI 负责人 | 记录验收结论，按任务预算再委派 | 实现从 Git HEAD 新建 worktree | 先验收 diff，再集成 |
| **PAL MCP Server · clink** | 当前 MCP 客户端 | PAL 可重建上下文，供不同工具或模型继续使用 | 独立 CLI 上下文，文件是否隔离另行安排 | 跨模型咨询、方案比较 |
| **Vibe Kanban** | 使用工作区和差异视图的开发者 | 行内反馈，续接或分叉取决于适配器 | 任务工作区及独立分支 | 人工逐行审查、并行试做 |
| **OrchestratorInc/agent-orchestrator** | 项目主 agent 和编排系统 | 把 CI 失败、评审意见送回负责分支的 worker | 按任务分支和 worktree 隔离 | 多任务持续推进到 PR 合并 |
| **MCP Agent Mail · Rust 版** | 已经各自运行的 agent | 向原收件人和消息线程发送反馈 | 文件预约与可选提交检查，参与者需配合 | 长期在线、异步协作 |

**两个同名项目的区别**　aa-blinov 维护的是本机 MCP 桥，和本项目最接近。OrchestratorInc 维护的是带工作区、会话管理和 PR 流程的编排平台。两者的使用成本和职责差别很大。

## 返工示例：复核完成后，谁收到修改意见？

假设 Codex 负责 CSV 导出，Claude Code 实现，OpenCode 复核。复核发现带换行的字段被拆成了两行。此时负责人需要把复现样例送回 Claude，并保留上一轮的实现背景。

在 Agent Team 中，Claude 的实现任务为 **A**，OpenCode 的复核任务为 **R**。负责人检查 A 的 `resumable` 后调用 `resume({"id":"A","task":"修复带换行字段的导出，并补一条回归单测"})`。新任务 B 的 `parent_id` 指向 A。即使 R 最晚结束，也不会抢走这次反馈。若误传 R，系统会续接审查者，因而负责人仍需区分实现任务和复核任务。[任务关联逻辑](../Sources/ConnectorCore/TaskManager.swift) · [适配器实现](../Sources/ConnectorCore/Agents)

同样是“继续修改”，以下差异会影响结果。

| 看到的现象 | 实际保留的内容 | 对这次返工的影响 |
| --- | --- | --- |
| 原生会话续接 | 同一个 CLI 会话 ID，历史由原工具恢复 | Agent Team 要求本轮返回的 ID 与原 ID 一致。旧任务 ID 指向会话最新状态，不能回滚到旧轮次。 |
| 从会话分叉 | 继承已有背景，新建另一条会话 | 适合探索备选方案。Vibe Kanban 的 [Codex](https://github.com/BloopAI/vibe-kanban/blob/09576b3e6589abe3ee11d090fc1abd506bc39272/crates/executors/src/executors/codex.rs#L606-L618) 和 [OpenCode](https://github.com/BloopAI/vibe-kanban/blob/09576b3e6589abe3ee11d090fc1abd506bc39272/crates/executors/src/executors/opencode/sdk.rs#L272-L283) 在所查路径中分叉，[Claude](https://github.com/BloopAI/vibe-kanban/blob/09576b3e6589abe3ee11d090fc1abd506bc39272/crates/executors/src/executors/claude.rs#L361-L380) 则使用原生 `--resume`。 |
| 重建上下文 | 由中间层保存、重组历史和文件引用 | [PAL 的 continuation](https://github.com/BeehiveInnovations/pal-mcp-server/blob/7afc7c1cc96e23992c8f105f960132c657883bb1/docs/context-revival.md) 便于把背景给另一模型使用。单凭 continuation ID 无法确认是否回到原 CLI 会话。 |
| 任务、分支或消息关联 | 问题归属、验收记录或通信历史 | 可以找到“谁负责”，还要看执行端能否恢复原生对话。不能把任务号、分支名或邮件线程号直接当作 CLI 会话 ID。 |

## 逐项比较

### 1. aa-blinov/agent-orchestrator 适合把验收条件提前固定

**对方的优势**　使用 Python 标准库和本机 CLI，允许切换负责人。它还能并行征询两到三位 agent，在独立 worktree 中执行预先指定的验收命令，记录基线、diff 摘要、用量和负责人结论。团队可以追查“哪次改动通过了哪些检查”。[功能及限制](https://github.com/aa-blinov/agent-orchestrator/blob/592210510a517ba468bf211e22d7d2e9c7349c31/README.md#what-it-does) · [验收实现](https://github.com/aa-blinov/agent-orchestrator/blob/592210510a517ba468bf211e22d7d2e9c7349c31/src/agent_orchestrator.py#L491-L552)

**本项目的优势**　主程能直接看到负责人尚未提交的接口改动。对方的实现工作区从 HEAD 开始，未提交的前置改动需另行传递。其 `session_id` 由负责人提供，用于关联聊天记录，默认 Codex 命令使用 `--ephemeral`。本项目从主程实际返回的事件提取 ID，返工时再核验。[对方默认启动参数](https://github.com/aa-blinov/agent-orchestrator/blob/592210510a517ba468bf211e22d7d2e9c7349c31/src/agent_orchestrator.py#L40-L88) · [聊天标识处理](https://github.com/aa-blinov/agent-orchestrator/blob/592210510a517ba468bf211e22d7d2e9c7349c31/src/agent_orchestrator.py#L219-L227)

**取舍**　零第三方依赖是两者共有的优点。Agent Team 少了分支集成步骤，也少了自动验收、任务预算和持久化审计。若需要隔离主目录或强制执行指定单测，aa-blinov 更合适。

### 2. PAL MCP Server 适合让多个模型共享分析背景

**对方的优势**　clink 提供规划、审查等角色预设，支持通过配置增加 CLI 和角色提示，还可结合 PAL 的其他模型工具。适合先让不同模型讨论方案，再选一位主程实施。[clink 使用说明](https://github.com/BeehiveInnovations/pal-mcp-server/blob/7afc7c1cc96e23992c8f105f960132c657883bb1/docs/tools/clink.md)

**本项目的优势**　三款目标 CLI 均有内置适配器，反馈原文通过 stdin 传递，不附加角色提示。所查 PAL 预设列出 Gemini、Claude 和 Codex，OpenCode 需另行核对适配。PAL 的 [Codex 预设](https://github.com/BeehiveInnovations/pal-mcp-server/blob/7afc7c1cc96e23992c8f105f960132c657883bb1/conf/cli_clients/codex.json) 默认跳过审批和沙箱，[Claude 预设](https://github.com/BeehiveInnovations/pal-mcp-server/blob/7afc7c1cc96e23992c8f105f960132c657883bb1/conf/cli_clients/claude.json) 选择特定模型和自动接受编辑。这些参数可调整，接入前需检查。

**取舍**　本项目优先沿用 CLI 的模型和权限设置，遇到非交互审批时可能停住。需要跨模型共享完整讨论背景时，负责人还要自己提炼信息交给下一个 agent。

### 3. Vibe Kanban 适合人工审查和比较两套实现

**对方的优势**　独立工作区、终端、差异视图和行内反馈集中在同一个界面。两位主程分别试做同一功能时，可以保留两套结果，再决定采用哪一套。[工作区与审查功能](https://github.com/BloopAI/vibe-kanban/blob/09576b3e6589abe3ee11d090fc1abd506bc39272/README.md#overview)

**本项目的优势**　负责人可以在原对话中完成验收，不必切换到看板或维护多个工作区。代价是没有专门的差异视图，同一目录也无法同时委派两位主程分别试做。

**维护状态**　Bloop 已宣布关闭公司，项目转向开源社区维护。公告说明本地工作区可继续使用，远程看板事项、评论、项目与组织等服务将移除。选型时应区分本地开发功能和旧版远程协作功能。[官方公告](https://www.vibekanban.com/blog/shutdown)

### 4. OrchestratorInc/agent-orchestrator 适合多条 PR 并行推进

**对方的优势**　主 agent 可以拆分任务，把每条分支交给独立 worker，再把 CI 失败、评审意见和合并冲突送回责任方。平台维护会话状态，并为不同 agent 提供终端或结构化聊天接口。具体支持范围取决于适配器。[反馈流程](https://github.com/OrchestratorInc/agent-orchestrator/blob/fe0372b4fec1acc938674c00022ce631735f8d15/README.md#features) · [适配器能力表](https://docs.orchestrator.inc/plugins/agents/) · [状态持久化](https://github.com/OrchestratorInc/agent-orchestrator/blob/fe0372b4fec1acc938674c00022ce631735f8d15/docs/architecture.md#persistence-and-cdc)

**本项目的优势**　只用现有宿主和本机 CLI，负责人无需引入额外的项目管理界面或 PR 工作流。代价是 MCP 断开会请求停止当前任务，负责人也要主动查询结果、检查改动和发起返工。

**取舍**　一个功能快速迭代时，本项目需要维护的状态更少。当同一负责人要持续跟踪多个分支、不同 CI 结果和评审意见时，平台替人维护任务归属的价值更大。

### 5. MCP Agent Mail 适合独立会话之间长期通信

**对方的优势**　持久身份、收件箱和可检索线程让接收方稍后也能读到反馈。文件路径预约可以声明编辑范围和过期时间。它用 SQLite 管理当前状态，并提供 Git 归档，支持 stdio 和 HTTP。[设计与存储](https://github.com/Dicklesworthstone/mcp_agent_mail_rust/blob/8658fc4c0eeaaee9eef27f0f560a722ad44b69ab/README.md#design-philosophy) · [运行方式](https://github.com/Dicklesworthstone/mcp_agent_mail_rust/blob/8658fc4c0eeaaee9eef27f0f560a722ad44b69ab/README.md#server-modes)

**本项目的优势**　负责人提交任务后，connector 直接启动 CLI，能查询和终止自己启动的任务。无需为每个 agent 管理收件箱或约定收信流程。代价是无法把工作直接投递给另一终端里已经打开的任意对话。

**取舍**　若目标是“给另一位已在线的 agent 留言，明天继续”，Agent Mail 更合适。若目标是“现在启动原主程继续改，完成后我来验收”，本项目路径更短。文件预约依赖参与者遵守，目录锁也只约束使用同一目录的 connector 实例。

## 轻量设计的收益和代价

Agent Team v0.6.0 使用 Swift 和系统 SQLite，负责人通过 stdio 启动 MCP 服务。只需给发起派工的一端配置服务，接收端需要已安装并登录的 CLI。要让三端随时互换角色，仍需分别配置。工具只有 `peers`、`delegate`、`resume`、`status` 和 `cancel`。[配置生成](../Sources/ConnectorCore/Configuration.swift) · [工具定义](../Sources/ConnectorCore/MCPServer.swift)

这种设计省去了独立数据库、任务看板和长期运行的主程进程，代价是每轮都要启动 CLI。OpenCode 续接还会多执行一次会话查询。适配器要跟随各 CLI 的参数和事件格式变化，手写的 MCP 子集也需要自行维护。当前面向 macOS 和 Linux，目录锁和进程组清理依赖 POSIX 接口。

## 本项目最值得保留和补齐的地方

| 优先级 | 建议 | 原因 |
| --- | --- | --- |
| 保留 | 原生 ID 核验、明确指定实现任务、失败时不自动改派 | 避免把第三方审查意见误发给最近一次会话。 |
| 优先补齐 | 仅持久化必要的会话映射，按项目和权限配置隔离，设置过期和数量上限 | v0.2.0 只在内存保留最近 32 个任务，重启或淘汰后无法凭旧任务 ID 续接。CLI 自己保留历史也无法补回这层映射。 |
| 有验收需求再加 | 可选的单测结果和负责人结论记录 | 当前 `completed` 仅说明 CLI 返回正常答复，不能证明功能已通过验收。 |
| 有并行需求再加 | 可选 worktree，并明确如何传递未提交改动 | 让需要并行的人获得隔离，同时保留单目录返工的便利。 |

**边界提醒**　Agent Team 的目录锁不会拦住编辑器、负责人或其他终端写入，任务里的“只读审查”也不会自动收紧原生权限。若一次误写的代价很高，应在派工前选择隔离工作区或配置原生只读权限。表中的持久化、验收记录和 worktree 管理均为建议，v0.2.0 尚未实现。[当前使用约束](../README.md#工具约定) · [设计说明](design.md#原生会话续接)
