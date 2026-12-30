# 从开源方案到 Connector 设计

## 先确定交接边界

用户在哪个 agent 里对话，哪个 agent 就负责澄清需求、拆分任务、设计接口、分配工作和验收。被选中的主程接收任务文本，在同一项目中新开原生会话实现功能。交付物有两部分，磁盘上的实际改动和主程的最终报告。负责人应核实两者，尤其要区分“进程正常结束”和“功能通过验收”。

如果只是想快速用上现成的跨 CLI 派工，优先评估 aa-blinov 的实现。这里自建的理由是能控制接入面，适配不使用 Git 的目录，不自动创建分支、注入角色提示或另存对话记录。

## 参考方案与取舍

下表的机制来自项目文档，利弊和首版取舍针对单机、少量 agent、希望保留原生工作流的场景。

| 项目 | 核心机制与优势 | 代价及取舍 |
| --- | --- | --- |
| [PAL MCP Server · clink](https://github.com/BeehiveInnovations/pal-mcp-server#readme) | 主会话通过 MCP 调用外部 CLI，隔离上下文，只拿回结果。可为规划、审查等角色配置专门提示。 | 完整套件还覆盖多模型工作流。只借用 CLI 隔离和结果回传，让负责人自己定义任务。 |
| [Vibe Kanban](https://github.com/BloopAI/vibe-kanban#readme) | 任务关联带分支和终端的工作区，方便查看 diff、反馈和合并。 | 引入看板、工作区生命周期和合并流程。首版由现有对话验收，直接共享目录，接受串行限制。 |
| [Agent Orchestrator](https://github.com/OrchestratorInc/agent-orchestrator#readme) | 多种 agent 适配器，每项工作独立 worktree，CI 或审查意见可以送回责任人。 | 完整的 PR 自动化需要更长的状态生命周期。保留适配器，返工由负责人明确发起。 |
| [MCP Agent Mail](https://github.com/Dicklesworthstone/mcp_agent_mail_rust#readme) | 独立运行的 agent 通过身份、收件箱和线程交换消息，用文件预约减少冲突。适合长期异步协作。 | 需要收件方主动处理、归档和索引，预约依赖参与者配合。当前由 connector 直接启动工作进程，对同一目录加互斥锁。 |
| [aa-blinov/agent-orchestrator](https://github.com/aa-blinov/agent-orchestrator#readme) | 直接同类。当前宿主可切换，排除自身，提供任务预算、并行咨询和隔离实现。 | 对本场景而言，维护聊天标识、调用预算和 worktree 增加了状态。只采用可换负责人、禁自调和受限派工。 |

## 调用链

```text
用户 ↔ 当前对话（负责人）
          │ MCP stdio / tools
          ▼
       connector  ── peers / delegate / resume / status / cancel
          │ 固定 cwd、目录锁、超时与取消
          │ 任务原文 → stdin      stdout 事件 → 最终报告
          ▼
    codex exec  |  claude -p  |  opencode run
          │ 使用各自的模型、工具、项目规则和权限
          ▼
       项目文件 → 负责人检查 diff 和单元测试
```

**向上只提供工具。** 三个宿主都有 MCP 接入点，分别参见 [Codex](https://developers.openai.com/codex/mcp/)、[Claude Code](https://code.claude.com/docs/en/mcp) 和 [OpenCode](https://opencode.ai/docs/mcp-servers/)。服务器实现经典 MCP 的 [stdio](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)、[初始化和关闭](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle)、ping 和 [工具调用](https://modelcontextprotocol.io/specification/2025-11-25/server/tools) 子集。OpenCode 配置显式选 legacy。若未来需要远程传输、授权或更多协议能力，宜改用官方 SDK，避免继续手写协议栈。

**向下保留原生 CLI。** 无需代理模型请求、分析终端画面或替换 agent 循环。MCP 工具调用可能比编码任务更早超时，因此提交和取结果分离。调用方取消等待只会停止这次查询，要终止主程须用 cancel。子进程使用独立进程组，任务超时或收到取消时先发 TERM，再清理组内剩余进程。脱离进程组的外部服务不受控，强杀 connector 也无法保证收尾。

| 原生接口 | 报告提取 | 注意点 |
| --- | --- | --- |
| [codex exec --json](https://developers.openai.com/codex/noninteractive/) | 取最后的 agent_message 并等待 turn.completed | 桌面端可发起任务。作为被派工方需要本机 Codex CLI。保留仓库信任检查。 |
| [claude -p --output-format json](https://code.claude.com/docs/en/headless) | 解析成功 result，识别 is_error 和 permission_denials | 默认加载原有 hooks 和项目 MCP。显式 [acceptEdits](https://code.claude.com/docs/en/permission-modes) 可预先授权部分操作。 |
| [opencode run --standalone --format json](https://opencode.ai/docs/cli/commands) | 只拼接最后一步的 text，检查 step_finish 和错误 | 基于 v2.6.7 的 [stdin 处理](https://github.com/anomalyco/opencode/blob/v2.6.7/packages/cli/src/run/run.ts) 和 [非交互事件](https://github.com/anomalyco/opencode/blob/v2.6.7/packages/cli/src/run/noninteractive.ts)。独立服务使生命周期更清晰，代价是启动开销。 |

**约束的有效范围。** 只运行预设 CLI 和参数，任务文本不进入 shell，也不能指定 cwd。host 由启动配置声明。通过子进程标记阻止转派，环境变量被宿主过滤时，同一目录的锁仍能挡住并发递归。这些是防误操作措施，不构成恶意代码隔离。外部 CLI 仍有自己的工具执行能力和访问边界。

## Swift 原生运行方式

启动器将签名后的命令行程序安装在当前用户的固定目录。宿主按需启动 stdio 服务。负责人通过初始化说明和工具描述收到分工建议，主程收到原始任务文本。子进程使用 `posix_spawn` 设置进程组和工作目录。非阻塞管道同时读写，状态查询与任务取消互不阻塞。没有额外的守护进程。

## 原生会话续接

首次派工完成后，connector 在原任务上记录原生会话 ID。负责人只需调用 `resume(id, task)`。服务根据任务 ID 找回主程和会话，沿用固定的项目目录与启动权限参数。每次启动一个新的 CLI 进程，由 CLI 读取自己的会话历史。connector 不持有会话进程，不拼接旧提示，不读取会话文件。

| 主程 | 会话 ID 来源 | 续接方式 |
| --- | --- | --- |
| [Codex CLI](https://developers.openai.com/codex/noninteractive/) | `thread.started.thread_id` | `codex exec --json [原权限参数] resume <thread_id>` |
| [Claude Code](https://code.claude.com/docs/en/headless) | `result` 事件的 `session_id` | `claude -p --output-format json [原权限参数] --resume <session_id>` |
| [OpenCode](https://opencode.ai/docs/cli/commands) | JSON 事件顶层的 `sessionID` | `opencode run --standalone --format json --session <sessionID>` |

OpenCode v2.6.7 的 [会话选择逻辑](https://github.com/anomalyco/opencode/blob/v2.6.7/packages/cli/src/session-target.ts) 在指定 ID 不存在时可能按该 ID 创建空会话。因此只在 OpenCode 续接前额外执行一次原生 `api --standalone session.get`，核对 ID 和项目目录，查询不携带任务正文。查询与返工共用同一把目录锁和超时预算。两次调用之间仍需避免在其他终端删除会话。

每轮返工有独立任务 ID，`parent_id` 指向提交时引用的任务。只允许从已成功完成且映射有效的任务发起。续接结果必须确认原 ID，缺失或不一致时报告失败。校验无法撤销 CLI 已执行的操作。服务不接受外部传入的原生会话 ID，不按最近使用时间选择对话，也不会转派给其他主程。

## 会话映射的生命周期

[SessionStore](../Sources/ConnectorCore/SessionStore.swift) 使用系统 SQLite，v0.6.0 使用独立的 `native-sessions.sqlite3`。每次操作短暂打开数据库，事务结束后关闭。启用持久化时，多个 MCP 实例共用当前用户的本机数据库，无需额外服务。目录和文件创建权限分别为 `0700` 和 `0600`。只在首次保存时创建文件，生成配置不会写入数据库。

1. **写入**。在释放工作目录锁之前，保存成功且有原生 ID 的任务映射。记录包含配置摘要、任务和父任务 ID、主程、原生会话 ID、可选标签及保存和到期时间。写入失败不改变主程的成功状态，返回存储警告。
2. **恢复**。`status` 和 `resume` 优先查内存，未命中再按任务 ID 与配置摘要查库。配置标识根据项目真实路径、负责人类型和 connector 权限选项生成（macOS 使用 CryptoKit 摘要，未提供 CryptoKit 的系统直接使用配置键），用于分组，不用于加密或身份认证。恢复前重新检查 ID 格式和主程白名单。磁盘记录没有进程句柄，不会被重新调度。
3. **发现**。`peers` 按写入顺序倒序列出会话，每个主程和原生 ID 组合只列一条。返回的是 connector 任务 ID。多轮返工的旧任务在有效期内仍可单独查找。
4. **清理**。每个任务独立到期，读取不续期。启动和访问数据库时删除所有配置下的到期记录。写入与同配置下的数量淘汰在同一事务中完成。服务停用期间无定时任务，重新启用后才会实际删除。只清理映射，不修改 CLI 历史。

负责人类型相同的不同对话可以共享同一配置的历史，原生账号、模型和工具授权仍由本机 CLI 管理。若需隔离不同账号，可为各 MCP 进程配置独立的 `XDG_STATE_HOME`。保存期限、关闭方式和查询示例见[重启后找回主程会话](../README.md#重启后找回主程会话)。

## 后续扩展的触发条件

1. **需要两位主程并行写代码**。增加可选 Git worktree 策略。先处理脏工作区的基线、未跟踪文件和依赖复用，再提供 diff、验收和清理。失败时保留未合并成果。
2. **需要派给已经打开的对话**。增加会话寻址和收件机制，或接入支持原生会话的协议。目前只能续接由 connector 委派且映射仍有效的任务。
3. **需要交互式授权或实时进度**。评估 [Agent Client Protocol](https://github.com/agentclientprotocol/agent-client-protocol) 或各家的原生服务端接口。新增传输适配层，继续保留面向负责人的工具。
