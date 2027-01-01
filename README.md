# Agent Team

[English](README.en.md) · **简体中文**

Agent Team 让你在当前对话里把编程任务交给本机的另一款命令行工具（CLI）。你可以直接在项目中检查改动，再把验收意见发回原会话。Codex、Claude Code 和 OpenCode 都可以担任负责人或主程。

准备好已登录的负责人客户端、至少一个已登录的主程 CLI 和一个可信的项目目录。原生 Swift Connector 通过模型上下文协议（MCP）与负责人通信，使用系统 SQLite 和 Unix 进程组。macOS App 无需安装 Python、Swift 工具链或其他后台服务。

## Mac 快速开始

SwiftUI 启动器将 Codex 分成两个入口。**Codex GUI** 用 ChatGPT 桌面应用打开项目，无需负责人 CLI。**Codex CLI** 在终端中运行 `codex`。如果想自行打开客户端，可以选择 **仅接入**。

1. 在苹果菜单的「关于本机」中查看芯片。M 系列选 **Apple Silicon（arm64）**，Intel 处理器选 **Intel（x86_64）**。解压对应的 ZIP，将 **Agent Team.app** 拖到「应用程序」或任意本地文件夹。双击打开，选择要开发的项目。
2. 选择 **Codex GUI**、**Codex CLI**、**Claude Code** 或 **OpenCode**。窗口会列出可派给的主程。若找不到 CLI，展开「工具路径与主程权限」用「定位…」手动指定可执行文件。
3. 点 **接入并启动**，核对配置路径和权限并确认。打开新会话后，试着说「请用 agent_team 的 peers 检查当前模式、工作目录和可用主程，先不要派工。」

两个 Codex 入口共用同一份项目配置和会话映射。GUI 入口直接将文件夹交给桌面应用，不调用终端。其余三个入口在新的终端窗口中启动 CLI，首次使用时可能需要允许启动器控制终端。关闭启动器不会结束客户端。如果客户端已在运行，请重新加载 MCP 或新建会话。

### 可以单独启动 Codex 或 OpenCode 吗？

可以。每个项目给需要派工的负责人配置一次即可。选好项目和负责人，点 **仅接入** 并确认，然后可以退出 Agent Team。之后从该项目目录运行 `codex` 或 `opencode`，也可以直接在 Codex 桌面端打开该项目。客户端加载项目的 MCP 配置后，会自行启动 Connector。

- 只用 Codex 派给 OpenCode 时，接入 Codex 即可。OpenCode CLI 需要已安装、已登录，无需提前打开。
- 两边都要派工时，再选 OpenCode 点一次 **仅接入**。两份配置可以同时保留。Codex GUI 和 CLI 共用 Codex 的配置。
- 客户端已在运行时，重新加载 MCP 或重启客户端。可以让负责人调用 `agent_team.peers` 核对 `workspace`、`host` 和 `available`。

### 负责人模式

从 v0.6.0 起，接入后直接使用负责人模式（`peers.mode` 为 `lead`）。建议负责人明确需求、方案和验收标准，尽早把实现与测试交给指定主程。等待期间用 `status` 查进度，完成后核对改动和测试结果，按需补查。发现问题优先用 `resume` 交回原实现会话。遇到阻塞时，先报告并征求意见再接手。

例如，可以说「让 OpenCode 修复 CSV 导出时双引号转义的问题，保留原接口，只运行单元测试。」

负责人模式通过 MCP 初始化说明和工具描述提供建议。实际执行取决于客户端和模型，负责人仍可读取或修改文件。Connector 不改写主程任务、原生启动参数、权限或项目指令文件。被委派的主程不会收到负责人指引。

### 项目配置

- 启动器只给所选负责人写配置。互换角色时，切换负责人再接入一次。Codex 使用 `.codex/config.toml`，Claude Code 使用 `.mcp.json`。选择 OpenCode 时，启动器沿用已有的 `opencode.json`，否则默认使用 `opencode.jsonc`。若两者同时存在，需手动合并配置。
- 配置固定工作目录、`agent-team-connector` 和检测到的主程路径。请勿提交这些本机路径。启动器将超时设为 1,200 秒，会话映射默认保留 30 天。如需调整，请手动接入。
- 再次接入会更新启动器能识别的自管条目，相同配置不会重复写入。遇到自定义条目冲突、配置路径为符号链接或文件无法按 UTF-8 读取时，请手动检查。
- 启动器记住项目、负责人、启动方式和手动指定的 CLI 路径。重新选择项目会重置权限开关。启动器只检测可执行文件，请另行确认 CLI 登录状态。

### macOS 安装与升级

从当前源码构建的两个版本均支持 macOS 12 或更高版本。若旧版安装包提示需要 macOS 13，请在仓库根目录运行 `./macOS/build.sh`，再打开生成的 `Agent Team.app`。启动器和内置 Connector 使用相同的单一架构。仍需在本机安装并登录所需的 Agent 客户端。分发包采用本地临时签名，未经 Apple 公证，其他 Mac 可能会阻止首次打开。

| Mac 芯片 | 分发包 |
| --- | --- |
| Apple Silicon | `Agent-Team-0.7.0-macOS-Apple-Silicon-arm64.zip` |
| Intel | `Agent-Team-0.7.0-macOS-Intel-x86_64.zip` |

- **首次接入**时，确认后启动器将内置服务写入 `~/Library/Application Support/Agent Team/agent-team-connector`。同一用户的项目共用这一份。之后移动或重命名 App 无需重新接入，也无需保留源码仓库。
- **从 v0.5 及更早版本迁移**时，在新版 App 中为每个项目选择原负责人，重新勾选所需权限，点 **仅接入**，再重新加载 MCP。启动器会更新可识别的旧脚本配置，手动配置请按下文重新生成。新版使用独立会话库，旧任务 ID 无法在新版续接，旧库和各 CLI 历史保持原样。
- **后续升级**时，替换 App，任选一个已迁移的项目，核对权限后点 **仅接入** 并确认更新。重新加载各客户端的 MCP 即可。相同内容不会重复写入。
- **卸载**时，先移除项目内的 `agent_team` 条目并关闭相关服务，再删除 App 和上述 `agent-team-connector`。会话映射单独保存，详见[重启后找回主程会话](#重启后找回主程会话)。

## 支持的角色

| 你正在使用的负责人 | 可派给的主程 |
| --- | --- |
| Codex 桌面端或 Codex CLI | Claude Code、OpenCode |
| Claude Code | Codex CLI、OpenCode |
| OpenCode | Codex CLI、Claude Code |

首次派工用 `delegate` 新开原生 CLI 会话，验收后用 `resume` 让原主程在同一会话里返工。主程直接在指定项目里工作。不会接管已经打开的终端、同步整段聊天或替你提交代码。委派限制为一跳，同一目录串行执行。

Codex 桌面端可以发起任务；Codex 作为**主程**时需要本机装有 Codex CLI。

[与五个开源项目的优缺点对比](docs/comparison.md) · [开源方案调研与设计依据](docs/design.md)

## 手动接入（Linux 或自定义配置）

先确认要用的两个工具已在本机安装、登录，并且信任目标项目及其 hooks 和 MCP 配置。只把 connector 接入**负责人**即可。要随时互换角色，可以给三方都配置。

macOS 用户可直接指定 App 首次接入后安装的原生程序。Linux 需要 Swift 5.8+、glibc 2.29+ 和 SQLite 3.31+ 开发文件，在仓库根目录执行 `swift build -c release --product agent-team-connector`，将下方 `CONNECTOR` 改成编译产物的固定绝对路径。Linux 构建尚未在本次 macOS 环境中验证。

每条命令只打印一段配置。请将 `PROJECT` 改为目标目录，把输出合入对应文件，保留已有条目。本机路径请勿提交。

```sh
PROJECT="/绝对路径/目标项目"
CONNECTOR="$HOME/Library/Application Support/Agent Team/agent-team-connector"

# Codex 对话负责，结果合入目标项目的 .codex/config.toml
"${CONNECTOR}" config --host codex --workspace "$PROJECT"

# Claude Code 负责，结果合入目标项目的 .mcp.json
"${CONNECTOR}" config --host claude --workspace "$PROJECT"

# OpenCode 负责，合入已有的 opencode.json 或 opencode.jsonc，默认使用 opencode.jsonc
"${CONNECTOR}" config --host opencode --workspace "$PROJECT"
```

重新加载相应客户端或新建会话，按宿主提示确认项目和 MCP 信任。Codex 项目级配置仅在受信任项目中生效。不要把固定目录的配置复制到其他项目，否则任务仍会在原目录执行。卸载时移除相应的 `agent_team` 条目即可。

**让主程能写代码。** 默认沿用各工具的非交互权限。需要更改权限时，由你在生成配置时显式选择相应参数，模型调用工具时不能切换。

| 配置参数 | 效果 |
| --- | --- |
| `--codex-write` | 作为主程的 Codex 使用 `--sandbox workspace-write`。默认的 `codex exec` 通常只读。 |
| `--claude-accept-edits` | 作为主程的 Claude 使用 `--permission-mode acceptEdits`，会自动批准文件编辑和部分文件系统命令。仅用于信任的目录。 |
| `--bin claude=/绝对路径/claude` | 指定 CLI 路径，可重复。支持 `codex`、`claude`、`opencode`。桌面端找不到终端里的可执行文件时使用。 |
| `--timeout 1200` | 单轮总时限，单位秒，范围 0 至 86400。设为 0 表示不限总时长，只按心跳判断。 |
| `--idle-timeout 1800` | 无输出空闲上限，单位秒，范围 1 至 86400。worker 只要还在输出就继续，连续无输出超过该秒数才终止。 |
| `--opencode-standalone` | OpenCode 改回 `run --standalone`，不启动私有服务和事件流。仅用于排查。 |
| `--session-days 30` | 新映射保存天数，默认 30，范围 0 至 3650。设为 0 时只用内存，不读写已有数据库。 |

OpenCode 每轮任务会启动一个私有服务（`opencode serve --hostname 127.0.0.1 --port 0`），随机生成 `OPENCODE_PASSWORD` 只经环境变量传给子进程，任务结束即关闭；同时订阅它的 `/api/event` 事件流。worker 仍是 `opencode run --server <URL> --format json`，保持自己的默认 agent、模型和项目权限。connector 不传 `--auto`，也不提供任意命令或额外参数接口；非交互模式会拒绝需要人工确认的请求，请在 OpenCode 自己的设置里授权所需操作。

## 超时、心跳与进度

- **心跳**：worker 的任何输出字节都算心跳，OpenCode 还额外提供事件流（`shell.*`、`session.tool.*`、`session.step.*`、`session.usage.updated`、`session.text.delta`）。`status` 在运行中返回 `progress`（已用秒数、事件数、最近一行）和 `heartbeat`（距上次信号秒数、空闲上限、信号来源）。
- **结束条件**：取消、空闲上限（`--idle-timeout`）或总时限（`--timeout`，0 为不限）。取消和超时都会先让 worker 收尾（Claude 走 SIGTERM 并留 5 秒，OpenCode 走 `session.interrupt`），再终止进程组。
- **可续接**：`timed_out`、`cancelled`、`failed`、`blocked` 只要拿到了原生会话 ID，`resumable` 就是 `true`，可以 `resume` 续做。
- **不要轮询**：等待期间只用 `status`（`wait_seconds` 最长 600 秒），不要读 worker 的文件、日志或进程。

## 在对话里派工

**用 Codex 和 OpenCode 试一次派工**

> 请用 `agent_team` 的 `peers` 核对工作目录和可用主程。如果 OpenCode 可用，请委派它查找项目入口，结合文件路径说明启动流程，保持文件不变。任务运行期间用 `status` 查询进度，结束后对照源码核实它引用的文件。

**Codex 负责，Claude Code 编码，OpenCode 复核**

> 你负责需求和架构。先用 agent_team 的 peers 核对目录和可用工具。为订单导出增加 CSV 支持，先明确列顺序、空值和转义规则。把确认过的接口、允许改动的文件和单元测试要求交给 claude 实现。等待完成，检查实际 diff，再请 opencode 只审查转义边界，最后由你验收。不要提交，只运行单元测试。

**只让负责人派工和验收**

> 请把实现和单元测试全部交给 OpenCode。等待期间只用 `status` 查询进度。完成后检查改动和测试结果，按需抽查相关源码。发现问题用 `resume` 交回原主程。续接失败就报告原因，不要自行改文件。

**反过来让 OpenCode 或 Claude Code 负责**

> 你负责方案与验收。用 agent_team 委派 codex 在 src/csv 和对应单测内修复双引号转义。不要修改公共接口。用 status 等到任务结束，核实文件改动和单测结果。如果权限不足，请报告阻塞原因。

“只审查”和文件范围是任务约定，不是系统强制的隔离。需要严格限制时请配置原生权限或使用独立工作区。

## 验收后交回原主程

可以这样告诉负责人。

> 如果验收发现问题，请保留实现任务的 ID，用 agent_team 的 resume 把复现步骤、预期结果和修改范围交给原主程。等返工结束后再验收。只运行单元测试。

下面用 A、B 代指工具实际返回的任务 ID。

1. 调用 `delegate({"target":"claude","label":"订单 CSV 实现","task":"实现 CSV 导出并补单测"})` 得到 A。调用 `status({"id":"A","wait_seconds":15})`，仅在 `state` 为 `running` 时继续查询。续接前确认 A 已 `completed` 且 `resumable` 为 `true`。
2. 负责人检查改动。如果另请 OpenCode 审查，仍保留 Claude 的**实现任务** A。
3. 调用 `resume({"id":"A","task":"验收发现字段中包含换行时会多出一行。请修复并补回归单测，保持接口不变。"})`。返回新任务 B，`parent_id` 为 A。
4. 用 `status({"id":"B","wait_seconds":15})` 等待并重新验收。还要修改时，用 B 继续 `resume`。A 的报告保持原样。

续接只发送本轮反馈，原生 CLI 自行恢复上下文。使用较早的任务 ID 也会接到该会话的最新状态，不会回滚或分叉。若 CLI 未返回会话 ID，原任务仍可验收，但 `resumable` 为 `false`。续接失败时，先核对工作目录中的改动，connector 不会自动改用新对话重试。

## 重启后找回主程会话

原生版只恢复从 v0.6.0 起保存的映射。相同项目、负责人和权限配置下，重启后可继续派工。

> 用 peers 找到 Claude 的“订单 CSV 实现”会话，把这次验收意见交回原会话。若有多个同名记录，先让我确认任务 ID，不要自动选最近的一条。

- **记得任务 ID** 时直接用 `resume`，也可先用 `status` 查询。重启后 `restored: true` 表示从磁盘恢复了映射，旧答复不在其中。
- **忘记任务 ID** 时用 `peers({})` 查看 `recent`。按主程、标签和保存时间确认记录，将其中的 `id` 传给 `resume`。同一个原生会话只列最近一轮，每页 10 条。若返回 `next_offset`，用该值调用 `peers({"offset":10})` 等后续页。
- **确认保存成功** 时看 `status` 的 `persisted` 和 `expires_at`。数据库不可用时会返回 `storage_warning`，已完成的工作仍然保留，只能在当前进程的内存记录有效时续接。原生 CLI 必须仍能访问该会话。

映射按项目真实路径、负责人类型及两个写入权限开关隔离。同一配置下的新对话也能查到映射。标签可选，最多 64 个可打印字符，返工沿用原标签。请勿在标签中填写敏感内容。

数据默认保存在 `~/.local/state/agent-team/native-sessions.sqlite3`。若 MCP 进程的 `XDG_STATE_HOME` 是绝对路径，则以其替代 `~/.local/state`。只保存映射、标签、时间和配置标识（macOS 使用摘要，未提供 CryptoKit 的平台使用包含项目路径的配置键），不保存任务正文、答复、日志或凭据。数据库是本机明文文件。

每轮成功派工或返工各自计时，默认 30 天后过期。每组配置最多保留最近 256 条映射。启用持久化时，服务启动和访问映射库都会清理过期记录，写入时淘汰超限记录。修改保存天数只影响新记录。清理不会删除 CLI 自身的会话或项目文件。

## 工具约定

| 工具 | 参数示例 | 行为 |
| --- | --- | --- |
| `peers` | `{"offset":0}` | 查看负责人、协作模式、固定工作目录、可执行文件、当前进程的运行中任务和可找回的近期会话。不会测试登录。 |
| `delegate` | `{"target":"claude","task":"…","label":"订单 CSV 实现"}` | 返回 `id`、`target`、`state`。可选标签仅用于查找，正文最多 32,000 个字符，按原文送入 stdin。 |
| `resume` | `{"id":"…","task":"验收意见"}` | 凭已结束且 `resumable=true` 的任务 ID 续接原主程，返回新的任务 ID。同一对话里的后续任务也应优先用它复用会话。与首次派工共用同一目录、权限参数、正文长度限制和超时策略。 |
| `status` | `{"id":"…","wait_seconds":600}` | 最多等 600 秒，默认立即返回。运行中返回 `progress` 与 `heartbeat`；仍为 `running` 时继续查询同一个 ID，避免重复派工。 |
| `cancel` | `{"id":"…"}` | 请求终止该进程组，必要时再查状态。已有改动保留。 |

- `completed` 表示收到了正常结束事件和答复。请继续检查代码、审批拒绝和测试结果。原生 agent 可能在文本中报告无法完成。
- `blocked` 表示检测到 Claude 的权限拒绝。`failed`、`timed_out`、`cancelled` 分别表示执行失败、超时（含空闲超时）和取消。重试前先核对已有改动；这些状态只要有原生会话 ID 就可以 `resume`。
- MCP 进程内保留最近 32 个任务的状态和报告。单份报告最多 24,000 个字符，超出会标记截断。断开连接会请求停止在途任务，未完成的任务不会自动恢复。原生 CLI 自己的历史记录仍由它管理。
- 目录锁只约束指向同一个目录的本 connector 实例，不拦截负责人、编辑器、其他终端或不同子目录的写入。委派期间请让负责人等候，或处理无关文件。
- 工作目录不是沙箱。子进程继承 MCP 进程的环境，继续使用原生凭据、网络、配置和模型服务，可能产生费用。仅向目标 agent 发送获准共享的内容。connector 不转发原始工具日志、推理事件或 stderr。排障时请检查原生 CLI 配置和日志。

## 故障排查

工具拒绝请求时查看 `error`。如果已拿到任务 ID，请通过 `status` 查看 `state` 和 `message`。重试前先检查工作目录中是否已有部分改动。

| 现象 | 排查方法 |
| --- | --- |
| 找不到原生服务或旧配置仍在调用脚本 | 重新解压完整 App，核对项目、负责人和权限，点 **仅接入** 后重新加载 MCP。 |
| 客户端里看不到 `agent_team` | 核对负责人和项目，确认项目信任并重新加载 MCP。若终端启动失败，可自行从项目目录打开客户端。 |
| 主程不可用或异常退出 | 用 **定位…** 或 `--bin` 指定可执行文件。检查对应 CLI 的登录状态、项目信任、权限和日志。 |
| `Workspace busy` | 其他任务占用了目录锁。在发起任务的进程中查看 `peers` 返回的 `active`，用任务 ID 查询 `status`。取消查询只会停止等待，要终止任务请用 `cancel`。 |
| 任务 ID 未知或已过期 | 核对项目、负责人和权限开关。用 `peers` 返回的 `recent` 匹配主程和标签。过期或被淘汰的映射可能已清除。 |
| `OpenCode session missing or outside this workspace` | 续接前，Agent Team 会核对原生会话 ID 和目录。任一校验失败都不会发送反馈。请确认项目路径以及 OpenCode 能否访问原会话。 |
| `storage_warning` | 检查状态目录和 SQLite 文件。创建时二者的权限分别为 `0700` 和 `0600`。若保存失败，在内存记录有效时仍可续接。 |

## 开发

macOS 安装 Apple Command Line Tools 即可构建 App。构建包含本机架构时会更新仓库根目录的 App。修改 Connector 后需重新构建，并在启动器里重新接入一次以更新已安装的服务。

```sh
./scripts/test.sh             # Swift 单元测试，使用模拟事件和专用测试子进程
./scripts/check.sh            # Swift 类型检查、脚本及清单静态检查
./macOS/build.sh              # 本机架构
./macOS/build.sh --release           # 分别构建两个版本
./macOS/build.sh --release arm64     # 仅 Apple Silicon
./macOS/build.sh --release x86_64    # 仅 Intel
```

发布构建把两份 App 分别放在 `dist/arm64/` 和 `dist/x86_64/`，各自的 ZIP 和 SHA-256 校验文件位于 `dist/`。

[Package.swift](Package.swift) 定义命令行服务、核心库和 macOS GUI。打包脚本直接调用 Swift 编译器，完成原生服务及外层 App 的签名、架构检查和分发文件核对。测试不启动真实 Agent 或 GUI。

新增主程时，在 [Agents](Sources/ConnectorCore/Agents) 实现 `AgentAdapter`，注册到 `Worker`，补充会话 ID 校验、原生事件和续接测试。新增负责人还需同步调整[命令行配置](Sources/ConnectorCore/Configuration.swift)与[启动器](Sources/AgentTeamApp/LauncherCore.swift)。
