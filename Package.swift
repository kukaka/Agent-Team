// swift-tools-version: 5.8
import PackageDescription

var targets: [Target] = [
    .systemLibrary(name: "CNative", providers: [.apt(["libsqlite3-dev"])]),
    .target(name: "ConnectorCore", dependencies: ["CNative"]),
    .executableTarget(name: "Connector", dependencies: ["ConnectorCore"])
]
var products: [Product] = [.executable(name: "agent-team-connector", targets: ["Connector"])]
#if os(macOS)
targets.append(.executableTarget(name: "AgentTeamApp"))
products.append(.executable(name: "AgentTeam", targets: ["AgentTeamApp"]))
#endif

let package = Package(name: "AgentTeam", platforms: [.macOS(.v13)], products: products, targets: targets)
