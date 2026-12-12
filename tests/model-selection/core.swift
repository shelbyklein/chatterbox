import Foundation
import Darwin
// Keeping the closest effort across a switch, and new sessions starting on what their kind
// last used.

func check(_ condition: @autoclosure () -> Bool, _ message:String) throws {
    guard condition() else {throw RuntimeFailure(message)}
    print("PASS \(message)")
}
@MainActor func test() async throws {
    let root=RuntimePaths.data
    precondition(root.path.hasPrefix("/tmp/chatterbox-model-selection."))
    UserDefaults.standard.setVolatileDomain([
        "claudePath":ProcessInfo.processInfo.environment["FAKE_PROVIDER"]!,"codexPath":ProcessInfo.processInfo.environment["FAKE_PROVIDER"]!,
        "easyCLIProxyEnabled":false,"remoteControlClaudeChats":false
    ], forName:UserDefaults.argumentDomain)
    // The closest effort a model takes.
    try check(ModelSelection.closest("max",in:["low","medium","high"])=="high","max becomes high")
    try check(ModelSelection.closest("minimal",in:["low","medium","high"])=="low","minimal becomes low")
    try check(ModelSelection.closest("medium",in:["low","medium","high"])=="medium","a supported effort stays")
    try check(ModelSelection.closest("",in:["low","high"])=="","the model's default stays the default")

    let runtime=try ConversationRuntime(root:root)
    await runtime.resume()
    var r=ConversationRecord(model:"opus",effort:"max",personality:.neutral)
    r.activeBackend = .claude
    let s=try runtime.insert(r)
    let selection=ModelSelection.shared
    // Switching to Codex keeps the closest effort (Codex here takes low, medium, high).
    selection.choose(ModelChoice(backend:.codex,model:"gpt-6.1-sol"),for:s)
    try check(s.record.backend == .codex && s.record.codex?.model=="gpt-6.1-sol" && s.record.codex?.effort=="high","Claude at max → Codex at high (closest)")
    try check(ModelSelection.lastUsed(.chats)==LastModel(backend:.codex,model:"gpt-6.1-sol",effort:"high"),"remembered for Chats")
    selection.setEffort("low",for:s)
    try check(s.record.codex?.effort=="low" && ModelSelection.lastUsed(.chats)?.effort=="low","dragging the effort is remembered too")
    try check(ModelSelection.lastUsed(.studios)==nil,"other kinds are separate")

    // A new Chats session starts there; a named agent that differs keeps its own.
    var fresh=ConversationRecord(model:"opus",effort:"",personality:.neutral);fresh.activeBackend = .claude
    let next=try runtime.insert(fresh)
    ModelSelection.startLikeLast(next,kind:.chats)
    try check(next.record.backend == .codex && next.record.codex?.model=="gpt-6.1-sol" && next.record.codex?.effort=="low","a new session starts on what Chats last used")
    var named=ConversationRecord(model:"opus",effort:"",personality:.neutral);named.activeBackend = .claude
    let claudeOnly=try runtime.insert(named)
    ModelSelection.startLikeLast(claudeOnly,kind:.chats,requested:.claude)
    try check(claudeOnly.record.backend == .claude && claudeOnly.record.model=="opus","New Claude Session stays on Claude")

    // Amazon Bedrock: profile catalog parsing (filtering Legacy/EOL + on-demand + image modalities), SigV4, Converse codec, EventStream -> SSE, and session switching.
    let sampleProfiles = """
    {"inferenceProfileSummaries":[
      {"inferenceProfileId":"us.anthropic.claude-sonnet-4-6","inferenceProfileName":"US Anthropic Claude Sonnet 4.6","status":"ACTIVE"},
      {"inferenceProfileId":"global.anthropic.claude-sonnet-4-6","inferenceProfileName":"Global Anthropic Claude Sonnet 4.6","status":"ACTIVE"},
      {"inferenceProfileId":"us.amazon.ergo-1.0","inferenceProfileName":"US Amazon Ergo 1.0","status":"ACTIVE"},
      {"inferenceProfileId":"us.amazon.nova-2-lite-v1:0","inferenceProfileName":"US Amazon Nova 2 Lite","status":"ACTIVE"},
      {"inferenceProfileId":"us.amazon.nova-premier-v1:0","inferenceProfileName":"US Nova Premier","status":"ACTIVE"},
      {"inferenceProfileId":"us.meta.llama4-maverick-17b-instruct-v1:0","inferenceProfileName":"US Llama 4 Maverick 17B Instruct","status":"ACTIVE"},
      {"inferenceProfileId":"us.stability.stable-outpaint-v1:0","inferenceProfileName":"US Stable Image Outpaint","status":"ACTIVE"},
      {"inferenceProfileId":"us.cohere.embed-v4:0","inferenceProfileName":"US Cohere Embed v4","status":"ACTIVE"}
    ]}
    """.data(using:.utf8)!
    let sampleFoundations = """
    {"modelSummaries":[
      {"modelId":"anthropic.claude-sonnet-4-6","modelName":"Claude Sonnet 4.6","modelLifecycle":{"status":"ACTIVE"},"inputModalities":["TEXT","IMAGE"],"outputModalities":["TEXT"],"inferenceTypesSupported":["INFERENCE_PROFILE"]},
      {"modelId":"amazon.ergo-1.0","modelName":"Amazon Ergo 1.0","modelLifecycle":{"status":"ACTIVE"},"inputModalities":["TEXT"],"outputModalities":["TEXT"],"inferenceTypesSupported":["INFERENCE_PROFILE"]},
      {"modelId":"amazon.nova-2-lite-v1:0","modelName":"Nova 2 Lite","modelLifecycle":{"status":"ACTIVE"},"inputModalities":["TEXT","IMAGE"],"outputModalities":["TEXT"],"inferenceTypesSupported":["INFERENCE_PROFILE"]},
      {"modelId":"deepseek.v3.2","modelName":"DeepSeek V3.2","modelLifecycle":{"status":"ACTIVE"},"inputModalities":["TEXT"],"outputModalities":["TEXT"],"inferenceTypesSupported":["ON_DEMAND"]},
      {"modelId":"deepseek.r1-v1:0","modelName":"DeepSeek-R1","modelLifecycle":{"status":"LEGACY"},"inputModalities":["TEXT"],"outputModalities":["TEXT"],"inferenceTypesSupported":["INFERENCE_PROFILE"]},
      {"modelId":"meta.llama4-maverick-17b-instruct-v1:0","modelName":"Llama 4 Maverick","modelLifecycle":{"status":"LEGACY"},"inputModalities":["TEXT","IMAGE"],"outputModalities":["TEXT"],"inferenceTypesSupported":["INFERENCE_PROFILE"]}
    ]}
    """.data(using:.utf8)!
    let parsedBedrock = BedrockModels.parseCatalog(inferenceProfiles: sampleProfiles, foundationModels: sampleFoundations)
    try check(parsedBedrock.map(\.id) == ["us.anthropic.claude-sonnet-4-6","us.amazon.ergo-1.0","us.amazon.nova-2-lite-v1:0","deepseek.v3.2"],
              "Bedrock catalog filters Legacy/EOL/non-chat models, deduplicates us.* over global.*, and adds active on-demand models")
    try check(parsedBedrock[0].name == "Claude Sonnet 4.6" && parsedBedrock[0].isClaude && parsedBedrock[0].supportsImages
              && parsedBedrock[1].name == "Amazon Ergo 1.0" && !parsedBedrock[1].isClaude && !parsedBedrock[1].supportsImages
              && parsedBedrock[2].name == "Nova 2 Lite" && parsedBedrock[2].supportsImages
              && parsedBedrock[3].name == "DeepSeek V3.2" && !parsedBedrock[3].supportsImages,
              "Bedrock display names, Claude classification, and image modality flags are accurate")

    // Image stripping for text-only Bedrock models (including tool_result images from reading PNGs).
    let imgReq: [String: Any] = [
        "model": "us.amazon.ergo-1.0",
        "messages": [
            ["role": "user", "content": [
                ["type": "text", "text": "Inspect this sprite"],
                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]],
                ["type": "tool_result", "tool_use_id": "tu_img", "content": [
                    ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]]
                ]]
            ]]
        ]
    ]
    let stripped = BedrockConverseCodec.toConverseRequest(from: imgReq, fallbackModel: "us.amazon.ergo-1.0", supportsImages: false)
    let strippedJSON = String(decoding: try JSONSerialization.data(withJSONObject: stripped.payload), as: UTF8.self)
    try check(!stripped.hasImages && !strippedJSON.contains("\"image\"") && strippedJSON.contains("Image omitted"),
              "text-only Bedrock models replace user and tool_result image blocks with a text note instead of sending unsupported image blocks")

    // SigV4 signing for model IDs containing colons.
    let sigReq = BedrockSigV4.signedRequest(
        region: "us-east-2",
        modelID: "us.amazon.nova-2-lite-v1:0",
        action: "converse-stream",
        body: Data("{}".utf8),
        credentials: BedrockCredentials(accessKeyID: "AKIAIOSFODNN7EXAMPLE", secretAccessKey: "secret", sessionToken: "tok", expiration: nil),
        date: Date(timeIntervalSince1970: 1_700_000_000)
    )
    try check(sigReq.url?.absoluteString == "https://bedrock-runtime.us-east-2.amazonaws.com/model/us.amazon.nova-2-lite-v1%3A0/converse-stream",
              "Bedrock SigV4 URL percent-encodes colons in model IDs")
    try check((sigReq.value(forHTTPHeaderField: "Authorization") ?? "").contains("/us-east-2/bedrock/aws4_request") && sigReq.value(forHTTPHeaderField: "X-Amz-Security-Token") == "tok",
              "Bedrock SigV4 sets Authorization scope and session token")

    // Anthropic Messages -> Bedrock Converse request translation.
    let anthropicReq: [String: Any] = [
        "model": "us.amazon.nova-2-lite-v1:0",
        "stream": true,
        "max_tokens": 32000,
        "system": [["type": "text", "text": "Be concise."]],
        "messages": [
            ["role": "user", "content": [["type": "text", "text": "Read foo.txt"]]],
            ["role": "assistant", "content": [
                ["type": "thinking", "thinking": "ignored"],
                ["type": "tool_use", "id": "tu_1", "name": "Read", "input": ["path": "foo.txt"]]
            ]],
            ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "tu_1", "content": "hello"]
            ]]
        ],
        "tools": [["name": "Read", "description": "Read a file", "input_schema": ["type": "object", "properties": ["path": ["type": "string"]]]]]
    ]
    let converted = BedrockConverseCodec.toConverseRequest(from: anthropicReq, fallbackModel: "fallback")
    let inf = converted.payload["inferenceConfig"] as? [String: Any]
    let msgs = converted.payload["messages"] as? [[String: Any]] ?? []
    let toolCfg = converted.payload["toolConfig"] as? [String: Any]
    try check(converted.stream && (inf?["maxTokens"] as? Int) == 16384 && msgs.count == 3 && (toolCfg?["tools"] as? [[String: Any]])?.count == 1,
              "Anthropic request translates cleanly to Bedrock Converse with explicit maxTokens and tools")
    var novaV1Req = anthropicReq
    novaV1Req["model"] = "us.amazon.nova-pro-v1:0"
    let novaV1Inf = BedrockConverseCodec.toConverseRequest(from: novaV1Req, fallbackModel: "fallback").payload["inferenceConfig"] as? [String: Any]
    try check((novaV1Inf?["maxTokens"] as? Int) == 5120, "Nova v1 models cap maxTokens at 5120")

    // AWS binary EventStream framing -> Anthropic SSE translation.
    func makeEventFrame(eventType: String, json: String) -> Data {
        func header(_ k: String, _ v: String) -> Data {
            var d = Data()
            let kb = Data(k.utf8), vb = Data(v.utf8)
            d.append(UInt8(kb.count)); d.append(kb); d.append(7)
            d.append(UInt8((vb.count >> 8) & 0xFF)); d.append(UInt8(vb.count & 0xFF)); d.append(vb)
            return d
        }
        let headers = header(":message-type", "event") + header(":event-type", eventType)
        let payload = Data(json.utf8)
        let total = UInt32(12 + headers.count + payload.count + 4)
        let hLen = UInt32(headers.count)
        var frame = Data()
        for val in [total, hLen, UInt32(0)] {
            frame.append(contentsOf: [UInt8((val >> 24) & 0xFF), UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF)])
        }
        frame.append(headers); frame.append(payload); frame.append(contentsOf: [0, 0, 0, 0])
        return frame
    }
    let wire = makeEventFrame(eventType: "messageStart", json: #"{"role":"assistant"}"#)
        + makeEventFrame(eventType: "contentBlockDelta", json: #"{"contentBlockIndex":0,"delta":{"text":"Hi!"}}"#)
        + makeEventFrame(eventType: "contentBlockStop", json: #"{"contentBlockIndex":0}"#)
        + makeEventFrame(eventType: "messageStop", json: #"{"stopReason":"end_turn"}"#)
        + makeEventFrame(eventType: "metadata", json: #"{"usage":{"inputTokens":12,"outputTokens":3}}"#)
    var decoder = BedrockConverseCodec.EventStreamDecoder()
    var translator = BedrockConverseCodec.StreamTranslator(modelID: "us.amazon.nova-2-lite-v1:0", messageID: "msg_test")
    var sseOut = ""
    // Feed in tiny 7-byte slices to verify partial-frame buffering.
    var offset = 0
    while offset < wire.count {
        let end = min(wire.count, offset + 7)
        for frame in decoder.append(wire.subdata(in: offset..<end)) {
            sseOut += translator.handle(frame).joined()
        }
        offset = end
    }
    try check(sseOut.contains("event: message_start") && sseOut.contains(#""text":"Hi!""#) && sseOut.contains("event: content_block_stop") && sseOut.contains(#""stop_reason":"end_turn""#) && sseOut.contains("event: message_stop"),
              "AWS binary EventStream chunks decode and emit valid Anthropic SSE events")

    // ChatSession switching between Claude Bedrock, non-Claude Bedrock (bridge), and regular Claude/Codex.
    s.setBedrockModel("us.anthropic.claude-sonnet-4-6")
    try check(s.record.backend == .claude && s.record.bedrockModel == "us.anthropic.claude-sonnet-4-6" && !s.usesBedrockBridge,
              "selecting a Claude Bedrock model switches to Claude natively without the bridge")
    let claudeBedrockEnv = s.claudeLaunchEnvironment
    try check(claudeBedrockEnv["CLAUDE_CODE_USE_BEDROCK"] == "1" && claudeBedrockEnv["ANTHROPIC_BASE_URL"] == nil && claudeBedrockEnv["AWS_REGION"] != nil,
              "Claude Bedrock env enables CLAUDE_CODE_USE_BEDROCK and never injects proxy URL")

    s.setBedrockModel("us.amazon.nova-2-lite-v1:0")
    try check(s.record.bedrockModel == "us.amazon.nova-2-lite-v1:0" && s.usesBedrockBridge,
              "selecting a non-Claude Bedrock model uses the local Bedrock bridge")
    try await s.prepareBedrockModel()
    let bridgeEnv = s.claudeLaunchEnvironment
    try check((bridgeEnv["ANTHROPIC_BASE_URL"] ?? "").hasPrefix("http://127.0.0.1:") && bridgeEnv["ANTHROPIC_AUTH_TOKEN"] == BedrockBridge.shared.token && bridgeEnv["CLAUDE_CODE_USE_BEDROCK"] == nil,
              "non-Claude Bedrock env points Claude Code at the authenticated local bridge")

    s.setModel("opus")
    try check(s.record.bedrockModel == nil && s.record.model == "opus", "picking a regular Claude model clears Bedrock")

    var req = Companion.SettingsRequest()
    req.add(.init(bedrockModel: "us.amazon.nova-2-lite-v1:0"), backend: "claude")
    try check(req.bedrockModel == "us.amazon.nova-2-lite-v1:0" && !req.isEmpty, "Companion SettingsRequest records Bedrock model picks")
    req.add(.init(model: "opus"), backend: "claude")
    try check(req.bedrockModel == nil && req.model == "opus", "Companion SettingsRequest clears Bedrock when another model is picked")

    req.add(.init(backend: "codex", model: "gpt-6.1-sol", effort: "high"), backend: "claude")
    try check(req.backend == "codex" && req.model == "gpt-6.1-sol" && req.effort == "high",
              "New Chat keeps the effort from a preset that changes providers")
    req.add(.init(backend: "claude", model: "opus", effort: ""), backend: "codex")
    try check(req.effort == "", "Auto explicitly clears the previous effort")
    req.add(.init(backend: "codex", model: "gpt-6.1-sol"), backend: "claude")
    try check(req.effort == nil, "A plain model change still drops the previous effort")
    var commands: [JSON] = []
    s.remoteCommand = { _, body in commands.append(body) }
    ModelSelection.apply(.init(backend: .claude, model: "sonnet"), effort: "low", to: s)
    try check(commands.count == 1 && commands[0]["model"]?.string == "sonnet"
              && commands[0]["effort"]?.string == "low" && commands[0]["backend"] == nil,
              "Mac delivers a same-provider model and effort together")
    s.remoteCommand = nil

    for s in runtime.sessions {s.shutdown()}
    try runtime.flush()
    print("PASS model selection")
}
Task { @MainActor in do {try await test();exit(0)} catch {print("FAIL \(error.localizedDescription)");exit(1)} }
RunLoop.main.run()
