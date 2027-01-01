import SwiftUI
import AppKit

@main
enum Launcher {
    // Swift 5.7's SceneBuilder cannot branch on API availability.
    static func main() {
        if #available(macOS 13, *) {
            AgentTeamApp.main()
        } else {
            MontereyApp.main()
        }
    }
}

@available(macOS 13, *)
struct AgentTeamApp: App {
    var body: some Scene {
        Window("Agent Team", id: "launcher") {
            LauncherView()
        }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

private struct MontereyApp: App {
    var body: some Scene {
        WindowGroup("Agent Team") {
            LauncherView()
        }
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

struct LauncherView: View {
    @AppStorage("project") private var project = ""
    @AppStorage("host") private var host = Agent.codex
    @AppStorage("useDesktop") private var desktop = false
    @AppStorage("timeout") private var timeout = 1200
    @AppStorage("idleTimeout") private var idleTimeout = 1800
    @State private var tools = Tools.detect()
    @State private var desktopApp: URL?
    @State private var codexWrite = false
    @State private var claudeEdits = false
    @State private var advanced = false
    @State private var busy = false
    @State private var notice = ""
    @State private var problem: String?

    private let accent = Color(red: 0.03, green: 0.51, blue: 0.46)
    private var workers: [Agent] { Agent.allCases.filter { $0 != host && tools.paths[$0] != nil } }
    private var ready: Bool { !project.isEmpty && !workers.isEmpty && !busy }
    private var selectedLead: Lead { host == .codex && desktop ? .desktop : .cli(host) }
    private var canLaunch: Bool { selectedLead == .desktop ? desktopApp != nil : tools.paths[host] != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Agent Team").font(.system(size: 23, weight: .bold, design: .rounded))
                    Text("选一个项目，从你常用的开发工具开始。").foregroundColor(.secondary)
                }
                Spacer()
                Button { refresh() } label: { Label("重新检测", systemImage: "arrow.clockwise") }
                    .help("重新查找本机的命令行工具")
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("项目文件夹").font(.headline)
                Button { chooseProject() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill").font(.system(size: 25)).foregroundColor(accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(project.isEmpty ? "选择要开发的项目" : URL(fileURLWithPath: project).lastPathComponent)
                                .fontWeight(.medium).lineLimit(1)
                            Text(project.isEmpty ? "仅在所选项目下接入 MCP" : project)
                                .font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(project.isEmpty ? "选择…" : "更换…").foregroundColor(accent)
                    }.padding(14).contentShape(Rectangle())
                }.buttonStyle(.plain).background(panel)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("开发负责人").font(.headline)
                HStack(spacing: 10) {
                    ForEach(Lead.choices, id: \.self) { lead in leadCard(lead) }
                }
                HStack {
                    Image(systemName: "arrow.turn.down.right")
                    Text(workers.isEmpty ? "请先定位至少一位主程的 CLI" :
                         "可派给 " + workers.map(\.title).joined(separator: "、"))
                    Spacer()
                }.foregroundColor(.secondary).frame(height: 26)
            }
            Label("负责人规划与验收，主程实现和测试。返工优先续接原会话。", systemImage: "person.2")
                .font(.callout).foregroundColor(.secondary)
            DisclosureGroup("工具路径与主程权限", isExpanded: $advanced) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Codex GUI").frame(width: 90, alignment: .leading)
                        Text(desktopApp?.path ?? "未找到 ChatGPT / Codex.app")
                            .font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }
                    ForEach(Agent.allCases) { agent in
                        HStack {
                            Text(Lead.cli(agent).title).frame(width: 90, alignment: .leading)
                            Text(tools.paths[agent] ?? "未找到").font(.caption).foregroundColor(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("定位…") { locate(agent) }.controlSize(.small)
                        }
                    }
                    Divider()
                    if host != .codex {
                        Toggle("允许 Codex 在工作区写入", isOn: $codexWrite)
                    }
                    if host != .claude {
                        Toggle("允许 Claude Code 自动接受文件编辑", isOn: $claudeEdits)
                    }
                    Text("未勾选时沿用原生权限。OpenCode 使用自身项目设置。")
                        .font(.caption).foregroundColor(.secondary)
                    Divider()
                    HStack {
                        Text("单轮总时限（秒，0 为不限）").frame(width: 190, alignment: .leading)
                        TextField("1200", value: $timeout, format: .number).frame(width: 90)
                    }
                    HStack {
                        Text("无输出空闲上限（秒）").frame(width: 190, alignment: .leading)
                        TextField("1800", value: $idleTimeout, format: .number).frame(width: 90)
                    }
                    Text("空闲上限按心跳判断：worker 只要还在输出就继续，连续无输出超过该秒数才终止。")
                        .font(.caption).foregroundColor(.secondary)
                }.padding(.top, 9)
            }.padding(12).background(panel)
            Divider()
            HStack {
                Text(statusText).font(.callout).foregroundColor(.secondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("仅接入") { connect(start: false) }.disabled(!ready)
                Button("接入并启动") { connect(start: true) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!ready || !canLaunch)
            }.controlSize(.large)
        }
        .padding(24).frame(width: 598).fixedSize(horizontal: false, vertical: true)
        .tint(accent)
        .onAppear { refresh() }
        .onChange(of: host) { _ in notice = "" }
        .onChange(of: desktop) { _ in notice = "" }
        .alert("Agent Team", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("知道了") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private var panel: some View {
        RoundedRectangle(cornerRadius: 11).fill(Color(nsColor: .controlBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.secondary.opacity(0.18)))
    }

    private var statusText: String {
        if busy { return "正在请求启动…" }
        if !notice.isEmpty { return notice }
        if selectedLead == .desktop {
            guard let app = desktopApp else { return "未找到包含 Codex 的 ChatGPT 桌面应用。" }
            return "在 \(app.deletingPathExtension().lastPathComponent) 中打开项目，不启动终端。"
        }
        if !canLaunch { return "未找到负责人 CLI，可展开上方设置定位。" }
        return "在 macOS 终端打开 \(selectedLead.title)，不修改全局设置。"
    }

    private func leadCard(_ lead: Lead) -> some View {
        let selected = selectedLead == lead
        let installed = lead == .desktop ? desktopApp != nil : tools.paths[lead.host] != nil
        let detail = lead == .desktop ? (desktopApp?.deletingPathExtension().lastPathComponent ?? "未找到 App")
                                       : (installed ? "终端" : "未找到 CLI")
        return Button {
            host = lead.host
            desktop = lead == .desktop
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(lead.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(selected ? accent : .secondary)
                }
                HStack(spacing: 6) {
                    Circle().fill(installed ? Color.green : Color.orange).frame(width: 7, height: 7)
                    Text(detail).font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
            }.padding(10).frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .background(panel)
            .background(accent.opacity(selected ? 0.05 : 0))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected ? accent : .clear, lineWidth: 2))
            .accessibilityValue(selected ? "已选为负责人" : "未选中")
    }

    private func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "选择项目"
        if !project.isEmpty { panel.directoryURL = URL(fileURLWithPath: project) }
        if panel.runModal() == .OK, let folder = panel.url {
            project = folder.resolvingSymlinksInPath().path
            codexWrite = false
            claudeEdits = false
            notice = ""
        }
    }

    private func refresh() {
        tools = Tools.detect()
        // The combined ChatGPT app registers as com.openai.codex and handles folder events.
        let bundled = URL(fileURLWithPath: "/Applications/ChatGPT.app")
        desktopApp = Bundle(url: bundled)?.bundleIdentifier == "com.openai.codex"
            ? bundled : NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
        for agent in Agent.allCases {
            if let saved = UserDefaults.standard.string(forKey: "bin." + agent.rawValue),
               FileManager.default.isExecutableFile(atPath: saved) {
                tools.paths[agent] = saved
            }
        }
        notice = ""
    }

    private func locate(_ agent: Agent) {
        let picker = NSOpenPanel()
        picker.showsHiddenFiles = true
        picker.title = "选择 \(agent.title) 命令行可执行文件"
        picker.prompt = "使用此文件"
        if picker.runModal() == .OK, let url = picker.url {
            guard !url.hasDirectoryPath, FileManager.default.isExecutableFile(atPath: url.path) else {
                problem = "请选择可执行的 CLI 文件。"
                return
            }
            tools.paths[agent] = url.path
            UserDefaults.standard.set(url.path, forKey: "bin." + agent.rawValue)
            notice = ""
        }
    }

    private func connect(start: Bool) {
        do {
            let root = URL(fileURLWithPath: project, isDirectory: true)
            guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw LauncherError("项目文件夹已不存在，请重新选择。")
            }
            let install = try ProjectChange(connectorFrom: Bundle.main.bundleURL, to: tools.connector)
            let args = tools.arguments(for: host, root: root, codexWrite: codexWrite, claudeEdits: claudeEdits,
                                       timeout: min(max(timeout, 0), 86400),
                                       idleTimeout: min(max(idleTimeout, 1), 86400))
            let change = try ProjectChange(root: root, host: host, command: tools.connector.path, arguments: args)
            if change.changed || install.changed {
                let alert = NSAlert()
                alert.messageText = "为 \(selectedLead.title) 接入 Agent Team？"
                var info = ""
                if install.changed {
                    info += "将安装或更新当前用户各项目共用的 Connector：\n\(install.url.path)\n\n"
                }
                if change.changed {
                    info += "将写入 \(change.url.path)\n\n"
                }
                info += "仅在你信任的项目中接入。配置包含本机路径，请勿提交到共享仓库。"
                if args.contains("--codex-write") { info += "\n允许 Codex 写入工作区。" }
                if args.contains("--claude-accept-edits") { info += "\nClaude Code 将自动接受文件编辑。" }
                if change.removesPermission {
                    info += "\n\n将关闭之前启用的主程权限，原权限下的会话将暂时不可见。如需保留，请取消并重新勾选原权限。"
                }
                alert.informativeText = info
                alert.addButton(withTitle: start ? "接入并启动" : "接入")
                alert.addButton(withTitle: "取消")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                try install.apply()
                try change.apply()
            }
            notice = "已接入负责人模式。已打开的客户端请重新加载 MCP。"
            if start {
                let destination = try selectedLead.destination(tools: tools, desktopApp: desktopApp, root: root)
                try launch(destination, root: root)
            }
        } catch { problem = error.localizedDescription }
    }

    private func launch(_ destination: LaunchDestination, root: URL) throws {
        if case .openFolder(let folder, let app) = destination {
            busy = true
            NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: .init()) { _, error in
                DispatchQueue.main.async {
                    busy = false
                    if let error {
                        problem = "项目已接入，桌面端打开失败。\n" + error.localizedDescription
                    } else {
                        notice = "项目已发送到桌面端。请重新加载 MCP，打开新的 Codex 会话。"
                    }
                }
            }
            return
        }
        guard case .terminal(let line) = destination else { return }
        let process = Process()
        process.currentDirectoryURL = root
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", LaunchDestination.terminalScript, line]
        process.terminationHandler = { child in
            let succeeded = child.terminationStatus == 0
            DispatchQueue.main.async {
                busy = false
                if succeeded {
                    notice = "启动请求已发送。用 peers 检查工作目录和可用主程。"
                } else {
                    problem = "项目配置已保存。启动请求失败，请检查终端自动化权限或从项目目录手动打开客户端。"
                }
            }
        }
        busy = true
        do { try process.run() }
        catch { busy = false; throw error }
    }
}
