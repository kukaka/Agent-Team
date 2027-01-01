# Agent Team

**English** · [简体中文](README.md)

Agent Team lets you delegate a coding task from your current conversation to another CLI on the same machine. You review the changes in your project and can send feedback to the same worker session. Codex, Claude Code and OpenCode can each lead or work.

You need a signed-in lead client, at least one signed-in worker CLI and a project you trust. The native Swift connector provides a Model Context Protocol (MCP) server using system SQLite and Unix process groups. The macOS app needs no Python installation, Swift toolchain or separate background service.

## Quick start on macOS

The SwiftUI launcher uses Chinese labels. **Codex GUI** opens the folder in the ChatGPT desktop app without requiring a lead CLI. **Codex CLI** runs `codex` in Terminal. Use **仅接入** (connect only) to configure the client and open it yourself.

1. Check **About This Mac** in the Apple menu. Choose **Apple Silicon (arm64)** for an M-series chip or **Intel (x86_64)** for an Intel processor. Unzip the matching archive and drag **Agent Team.app** to Applications or another local folder. Open the app and select your project.
2. Choose **Codex GUI**, **Codex CLI**, **Claude Code** or **OpenCode**. The window lists the available workers. If a CLI is missing, expand "工具路径与主程权限" (tool paths and worker permissions) and use "定位…" to point at the executable.
3. Click **接入并启动** (connect and launch), check the config path and permissions, then confirm. In the new session, try "Use agent_team's peers to check the mode, workspace and available workers. Don't delegate yet."

Both Codex choices share the project configuration and session mappings. The GUI opens the folder directly in the desktop app. The other three choices launch their CLIs in a new Terminal window. Allow Terminal automation if prompted. You can close the launcher once the client opens. If the client was already running, reload MCP or start a new session.

### Can I launch Codex or OpenCode directly?

Yes. Select a project and lead, click **仅接入** (connect only) and confirm. You can quit Agent Team. Later, run `codex` or `opencode` from the project directory or open the project in the Codex desktop app. The client starts the connector when it loads the project's MCP configuration.

- If Codex delegates to OpenCode, configure only Codex. Install and sign in to the OpenCode CLI. You can leave it closed.
- For delegation in both directions, also select OpenCode and click **仅接入** once. Both configurations can coexist. Codex GUI and CLI share the Codex configuration.
- If the client was already running, reload MCP or restart the client. Ask the lead to check `workspace`, `host` and `available` with `agent_team.peers`.

### Lead mode

From v0.6.0, the launcher always uses lead mode (`peers.mode` is `lead`). It encourages the host to define requirements, design and acceptance criteria, then delegate implementation and tests early to the designated worker. The lead waits via `status`, reviews the changes and test evidence, and checks gaps as needed. It should use `resume` for corrections in the original implementation session and ask before taking over if blocked.

For example, in lead mode try "Have OpenCode fix double-quote escaping in CSV export. Keep the existing API and run only unit tests."

The connector provides guidance via MCP initialization instructions and tool descriptions. Client and model behavior can vary. The lead retains its native tools and permissions. The connector leaves worker prompts, native CLI arguments, permissions and project instruction files unchanged. Delegated workers receive no lead guidance.

### Project settings

- The launcher configures only the selected lead. Switch leads and connect again to swap roles. Codex uses `.codex/config.toml` and Claude Code uses `.mcp.json`. For OpenCode, the launcher uses an existing `opencode.json` or defaults to `opencode.jsonc`. If both exist, merge the config manually.
- The config pins the workspace, `agent-team-connector` and detected worker paths. Keep these local paths out of version control. The launcher sets a 1,200-second timeout and uses the default 30-day session retention. Use manual setup to change either value.
- Reconnecting updates recognized launcher entries and leaves identical settings alone. If a custom entry conflicts, the config path is a symlink or the file is unreadable as UTF-8, review the file manually.
- The launcher remembers the project, lead, launch mode and CLI paths. Reselecting a project resets the permission toggles. The launcher checks for executables. Verify your CLI logins separately.

### Installing and upgrading on macOS

Both architectures support macOS 12 or later when built from the current source. If an older download requires macOS 13, run `./macOS/build.sh` from the repository root and open the resulting `Agent Team.app`. The launcher and bundled connector target the same single architecture. Install the required agent clients and sign in separately. The builds use ad hoc signatures and lack Apple notarization, so another Mac may block the first launch.

| Mac chip | Archive |
| --- | --- |
| Apple Silicon | `Agent-Team-0.6.2-macOS-Apple-Silicon-arm64.zip` |
| Intel | `Agent-Team-0.6.2-macOS-Intel-x86_64.zip` |

- **First connection.** After confirmation, the launcher installs the connector at `~/Library/Application Support/Agent Team/agent-team-connector`. All projects for that user share this copy. You can then move or rename the app without reconnecting, and you can use it without the repository.
- **Upgrading from v0.5 or earlier.** For each project and lead, reselect the required permissions, click **仅接入** and reload MCP. The launcher updates recognized legacy entries. Regenerate any manually maintained configurations. The native version starts a separate mapping database. Old task IDs cannot resume in it. The previous database and CLI histories stay intact.
- **Upgrading later.** Replace the app, pick any migrated project, check permissions and confirm **仅接入** to update the shared connector. Reload MCP in each client. Identical files are left alone.
- **Uninstalling.** Remove the project's `agent_team` entries, stop the relevant services, then delete the app and the shared `agent-team-connector`. Session mappings are stored separately.

## Supported roles

| Lead you are using | Workers you can delegate to |
| --- | --- |
| Codex desktop app or Codex CLI | Claude Code, OpenCode |
| Claude Code | Codex CLI, OpenCode |
| OpenCode | Codex CLI, Claude Code |

`delegate` starts a new native CLI session. After reviewing the changes, use `resume` to send feedback to that session. Workers edit the project directly. Agent Team leaves your open terminals alone, does not forward the full conversation and makes no automatic commits. Only the lead can delegate, and tasks in the same directory run one at a time.

The Codex desktop app can lead. To use Codex as a **worker**, install the Codex CLI.

[Comparison with five open-source projects](docs/comparison.md) · [Research and design rationale](docs/design.md) (both in Chinese)

## Manual setup (Linux or custom configuration)

First make sure the two tools you need are installed and logged in, and that you trust the target project along with its hooks and MCP configuration. Configure the connector for the **lead** only. Configure all three if you want to swap roles at any time.

On macOS use the native executable installed by the launcher. On Linux, use Swift 5.8+, glibc 2.29+ and SQLite 3.31+ development files. Run `swift build -c release --product agent-team-connector` in the repository and set `CONNECTOR` to the stable absolute path of the resulting binary. The Linux build has not been verified on this Mac.

Set `PROJECT` to your target folder. Each command prints one config fragment. Merge it into the corresponding file, preserving existing entries. Keep these local paths out of version control.

```sh
PROJECT="/absolute/path/to/target/project"
CONNECTOR="$HOME/Library/Application Support/Agent Team/agent-team-connector"

# Codex leads — merge into the target project's .codex/config.toml
"${CONNECTOR}" config --host codex --workspace "$PROJECT"

# Claude Code leads — merge into the target project's .mcp.json
"${CONNECTOR}" config --host claude --workspace "$PROJECT"

# OpenCode leads — use the existing opencode.json or opencode.jsonc, defaulting to opencode.jsonc
"${CONNECTOR}" config --host opencode --workspace "$PROJECT"
```

Reload the client or start a new session, then confirm the project and MCP trust when the host asks. Codex project-level config only takes effect in a trusted project. Do not copy a config that pins one directory into another project, or tasks will still run in the original directory. To uninstall, remove the `agent_team` entry.

**Letting workers write code.** By default each tool keeps its own non-interactive permissions. If you need different permissions, choose them explicitly when you generate the config — a model cannot switch them at call time.

| Config option | Effect |
| --- | --- |
| `--codex-write` | Codex as a worker uses `--sandbox workspace-write`. The default `codex exec` is usually read-only. |
| `--claude-accept-edits` | Claude as a worker uses `--permission-mode acceptEdits`, which auto-approves file edits and some filesystem commands. Use it only in directories you trust. |
| `--bin claude=/absolute/path/claude` | Pin a CLI path if your desktop client cannot find a worker. Repeat for each CLI as needed. Supported names are `codex`, `claude` and `opencode`. |
| `--timeout 1200` | Total limit per round, in seconds, from 0 to 86400. With 0 there is no total limit and only the heartbeat decides. |
| `--idle-timeout 1800` | Idle limit in seconds, from 1 to 86400. A worker keeps running while it produces output and is stopped only after this many seconds without any output. |
| `--opencode-standalone` | OpenCode falls back to `run --standalone` without the private server and event stream. For troubleshooting only. |
| `--session-days 30` | Days to keep new session mappings, 30 by default, from 0 to 3650. With 0 the server keeps mappings in memory only and neither reads nor writes the database. |

Each OpenCode round starts a private server (`opencode serve --hostname 127.0.0.1 --port 0`) with a random `OPENCODE_PASSWORD` that only travels through the child environment, and subscribes to its `/api/event` stream. The worker is still `opencode run --server <URL> --format json`, keeping its own default agent, model and project permissions. The connector never passes `--auto` and offers no way to run arbitrary commands or extra arguments; non-interactive mode refuses requests that need a human confirmation, so authorize what you need in OpenCode's own settings.

## Timeouts, heartbeat and progress

- **Heartbeat**: any output byte from the worker counts, and OpenCode adds its event stream (`shell.*`, `session.tool.*`, `session.step.*`, `session.usage.updated`, `session.text.delta`). While running, `status` returns `progress` (elapsed seconds, event count, last line) and `heartbeat` (seconds since the last signal, idle limit, signal source).
- **Ending conditions**: cancel, the idle limit (`--idle-timeout`) or the total limit (`--timeout`, 0 disables it). Cancel and timeout first let the worker wind down (SIGTERM with a 5 second grace for Claude, `session.interrupt` for OpenCode) and then stop the process group.
- **Resumable**: `timed_out`, `cancelled`, `failed` and `blocked` report `resumable=true` whenever a native session ID was confirmed, so `resume` can continue them.
- **Do not poll**: while waiting, use only `status` (`wait_seconds` up to 600) and never read worker files, logs or processes.

## Delegating from a conversation

**Try a first task with Codex and OpenCode**

> Use `agent_team` to check the workspace and available workers with `peers`. If OpenCode is available, ask it to find the project entry point and explain the startup sequence with file references. Ask it to leave all files unchanged. Poll `status` while the task is running, then verify the references against the code.

**Codex leads, Claude Code implements, OpenCode reviews**

> Use `peers` to check the workspace and available tools. Plan CSV export for orders, including column order, empty values and escaping. Give Claude Code the agreed interface, scope and unit test requirements. Inspect the changes, then ask OpenCode to review escaping edge cases. Verify the final result. Run only unit tests and leave changes uncommitted.

**Keep the lead focused on delegation and review**

> Delegate implementation and unit tests to OpenCode. While it works, only poll `status`. Afterwards, review the changes and test results, checking relevant source files as needed. Send issues back with `resume`. If resuming fails, report the reason and leave the files unchanged.

**OpenCode or Claude Code leads, Codex implements**

> Use `agent_team` to ask Codex to fix double-quote escaping in `src/csv` and its unit tests. Preserve the public interface. Poll `status` until the task ends, then check the changes and unit test results. Report any permission issues.

The worker follows file limits and review-only requests as instructions. For stronger isolation, configure native permissions or use a separate workspace.

## Sending feedback to the original worker

Try this prompt in the lead conversation.

> If you find a problem, use `resume` with the implementation task ID. Send the original worker the reproduction steps, expected result and allowed scope. Review the changes again when the worker finishes. Run unit tests only.

Below, A and B stand for the task IDs the tools actually return.

1. Call `delegate({"target":"claude","label":"order CSV implementation","task":"Implement CSV export and add unit tests"})` to get A. Call `status({"id":"A","wait_seconds":15})` and repeat only while `state` is `running`. To resume, check that A is `completed` and `resumable` is `true`.
2. The lead reviews the changes. If OpenCode reviewed the code as well, keep Claude's **implementation task** A.
3. Call `resume({"id":"A","task":"Review found that a field containing a newline produces an extra row. Fix it, add a regression unit test and keep the interface unchanged."})`. You get a new task B whose `parent_id` is A.
4. Use `status({"id":"B","wait_seconds":15})` to wait, then review again. If more is needed, `resume` from B. A's report stays as it was.

`resume` sends only the new feedback. The native CLI restores the latest session state, even if you supply an earlier task ID. This neither rolls back nor forks the session. If the CLI returned no session ID, you can still review the work, but `resumable` is `false`. If a resume fails, inspect the workspace. The connector never retries in a new conversation automatically.

## Recovering worker sessions after a restart

The native version restores mappings created from v0.6.0 onward. Use the same project, lead and permission settings after restarting.

> Use `peers` to find Claude’s “order CSV implementation” session and send it my review notes. If multiple records match, ask me to confirm the task ID before continuing.

- **If you remember the task ID**, call `resume` directly, or check it with `status` first. After a restart, `restored: true` means the mapping came back from disk; the old answer is not part of it.
- **If you forgot the task ID**, use `peers({})` and look at `recent`. Confirm a record by worker, label and save time, then pass its `id` to `resume`. Only the most recent round of each native session is listed, 10 records per page. If `next_offset` comes back, call `peers({"offset":10})` with that value for the following pages.
- **To confirm it was saved**, look at `persisted` and `expires_at` in `status`. If the database is unavailable you get `storage_warning`; the completed work is still returned and can be resumed while its in-memory record lives. The native CLI must still be able to reach that session.

Mappings are isolated by the project's real path, the lead type and the two write-permission switches. A new conversation with the same configuration can see them too. Labels are optional, at most 64 printable characters, and rework inherits the original label. Do not put sensitive content in a label.

Data lives in `~/.local/state/agent-team/native-sessions.sqlite3` by default. If the MCP process has an absolute `XDG_STATE_HOME`, that replaces `~/.local/state`. Only the mapping, label, timestamps and a configuration key (a digest on macOS, a key including the project path on systems without CryptoKit) are stored — never task text, answers, logs or credentials. The database is a plain local file.

Each successful delegation or rework round is timed separately and expires after 30 days by default. Each configuration keeps at most the 256 most recent mappings. With persistence on, expired records are cleaned up when the server starts and whenever the mapping database is accessed, and records over the limit are evicted on write. Changing the retention only affects new records. Cleanup never deletes the CLI's own sessions or your project files.

## Tool conventions

| Tool | Example arguments | Behavior |
| --- | --- | --- |
| `peers` | `{"offset":0}` | Shows the lead, collaboration mode, pinned workspace, detected worker executables, running tasks in this process and recent recoverable sessions. It does not test logins. |
| `delegate` | `{"target":"claude","task":"…","label":"order CSV implementation"}` | Returns `id`, `target`, `state`. The optional label is only used for lookup; the task text is at most 32,000 characters and goes to stdin verbatim. |
| `resume` | `{"id":"…","task":"review notes"}` | Continues the same worker from a finished task ID with `resumable=true` and returns a new task ID. Follow-up work in the same conversation should also use it to reuse the session. It shares the directory, permission options, text length limit and timeout policy with the first delegation. |
| `status` | `{"id":"…","wait_seconds":600}` | Waits at most 600 seconds; returns immediately by default. While running it returns `progress` and `heartbeat`; while it is still `running`, keep querying the same ID instead of delegating again. |
| `cancel` | `{"id":"…"}` | Asks the process group to stop; check the state afterwards if needed. Changes already made stay. |

- `completed` means a normal end event and an answer arrived. Keep checking the code, the approval denials and the test results — a native agent may report in its text that it could not finish.
- `blocked` means Claude permission denials were detected. `failed`, `timed_out` (including the idle limit) and `cancelled` mean execution failed, timed out or was cancelled. Check the existing changes before retrying; all of them can be resumed when a native session ID was confirmed.
- The MCP process keeps the state and report of the 32 most recent tasks. A single report is at most 24,000 characters; longer ones are marked as truncated. A disconnect asks in-flight tasks to stop, and unfinished tasks are not resumed automatically. Each native CLI still manages its own history.
- The directory lock only binds connector instances pointing at the same directory; it does not stop the lead, an editor, another terminal or a different subdirectory from writing. While a delegation runs, let the lead wait or work on unrelated files.
- The workspace is not a sandbox. The child process inherits the MCP process environment and keeps using the native credentials, network, configuration and model service, which may cost money. Send only content you are allowed to share. The connector does not forward raw tool logs, reasoning events or stderr — check the native CLI's configuration and logs when debugging.

## Troubleshooting

If a tool rejects a request, check `error`. Once you have a task ID, call `status` and read `state` and `message`. Check the workspace for partial changes before retrying.

| Symptom | What to check |
| --- | --- |
| Missing connector or old script referenced | Unpack a fresh copy of the app, check project, lead and permissions, click **仅接入** and reload MCP. |
| The client does not list `agent_team` | Check the selected lead and project, confirm project trust and reload MCP. If Terminal failed to launch, open the client in the project yourself. |
| A worker is unavailable or exits with an error | Locate the executable with **定位…** or `--bin`. Check that CLI's login, project trust, permissions and logs. |
| `Workspace busy` | Another task holds the directory lock. Check `peers.active` in the process that started it and poll its ID with `status`. Cancelling a status query leaves the worker running. Use `cancel` to stop the task. |
| Unknown or expired task ID | Check the project, lead and permission flags. Look in `peers.recent` for the worker and label. Expired or evicted mappings may be gone. |
| `OpenCode session missing or outside this workspace` | Before sending feedback, Agent Team checks the native session ID and directory. If either check fails, no feedback is sent. Verify the project path and that OpenCode can still access the session. |
| `storage_warning` | Check the state directory and SQLite file. The connector creates them with modes `0700` and `0600` respectively. If saving fails, you can still resume while the task remains in memory. |

## Development

On macOS install Apple Command Line Tools. Builds that include the host architecture update the app in the repository root. After modifying the connector, rebuild and reconnect once to update the installed executable.

```sh
./scripts/test.sh             # Swift unit tests with mock events and a child fixture
./scripts/check.sh            # Static Swift, manifest and shell checks
./macOS/build.sh              # Native architecture
./macOS/build.sh --release           # Build both editions separately
./macOS/build.sh --release arm64     # Apple Silicon only
./macOS/build.sh --release x86_64    # Intel only
```

Release builds put the apps in `dist/arm64/` and `dist/x86_64/`, with separate ZIP files and SHA-256 checksums in `dist/`.

[Package.swift](Package.swift) defines the command-line server, core library and macOS GUI. The packaging script uses the Swift compiler directly, signs the helper and app, checks the architectures and compares the archive with the signed app. Tests leave real agents and the GUI closed.

To add a worker, implement `AgentAdapter` in [Agents](Sources/ConnectorCore/Agents), register it with `Worker` and cover session ID validation, CLI events and resume with tests. For a new lead, also update [CLI configuration](Sources/ConnectorCore/Configuration.swift) and the [launcher](Sources/AgentTeamApp/LauncherCore.swift).
