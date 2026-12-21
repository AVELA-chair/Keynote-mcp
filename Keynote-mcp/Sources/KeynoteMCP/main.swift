import MCP
import Foundation

// MARK: - Entry Point

// Command-line helpers (--setup, --doctor, --version ...) run and exit without starting the server
if CLI.handle(CommandLine.arguments) { exit(0) }

// Log startup to stderr (stdout is reserved for MCP JSON-RPC)
fputs("[keynote-mcp] Starting KeynoteMCP server\n", stderr)

// Build the server
let server = Server(
    name: "keynote-mcp",
    version: Guide.version,
    instructions: Guide.instructions,
    capabilities: Server.Capabilities(
        prompts: Server.Capabilities.Prompts(listChanged: false),
        resources: Server.Capabilities.Resources(subscribe: false, listChanged: false),
        tools: Server.Capabilities.Tools(listChanged: false)
    )
)

// Register tool list handler
await server.withMethodHandler(ListTools.self) { _ in
    return ListTools.Result(tools: ToolProfile.filter(ToolDefinitions.all + DesignTools.definitions))
}

// Prompts and resources: the kickstart every client and model gets
await server.withMethodHandler(ListPrompts.self) { _ in ListPrompts.Result(prompts: Guide.prompts) }
await server.withMethodHandler(GetPrompt.self) { params in
    guard let r = Guide.prompt(params.name, params.arguments ?? [:]) else { throw MCPError.invalidParams("Unknown prompt: \(params.name)") }
    return r
}
await server.withMethodHandler(ListResources.self) { _ in ListResources.Result(resources: Guide.resources) }
await server.withMethodHandler(ReadResource.self) { params in
    guard let text = Guide.read(params.uri) else { throw MCPError.invalidParams("Unknown resource: \(params.uri)") }
    let mime = params.uri.hasSuffix("pitch-deck") ? "application/json" : "text/markdown"
    return ReadResource.Result(contents: [.text(text, uri: params.uri, mimeType: mime)])
}

// Register tool call handler
await server.withMethodHandler(CallTool.self) { params in
    fputs("[keynote-mcp] Calling tool: \(params.name)\n", stderr)
    do {
        let result = try ToolDispatcher.dispatch(name: params.name, arguments: params.arguments)
        fputs("[keynote-mcp] Tool \(params.name) succeeded\n", stderr)
        return CallTool.Result(
            content: [.text(text: result, annotations: nil, _meta: nil)],
            isError: false
        )
    } catch {
        // Surface the full error message so Claude can see exactly what went wrong
        fputs("[keynote-mcp] Tool \(params.name) failed: \(error.localizedDescription)\n", stderr)
        return CallTool.Result(
            content: [.text(text: "ERROR: \(error.localizedDescription)", annotations: nil, _meta: nil)],
            isError: true
        )
    }
}

// Connect via stdio and run until the client disconnects
let transport = StdioTransport()
try await server.start(transport: transport)
fputs("[keynote-mcp] Connected via stdio\n", stderr)

// Keep alive until transport closes
await server.waitUntilCompleted()
fputs("[keynote-mcp] Server shutting down\n", stderr)
