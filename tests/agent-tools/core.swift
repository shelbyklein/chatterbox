import Foundation
import Darwin
import CryptoKit
// Agent tools: levels and layering, discovery of the agents' own config (read only), and
// what Claude's launch and Codex's thread get. No agents run.
func check(_ condition: @autoclosure () -> Bool, _ message:String) throws {
    guard condition() else {throw RuntimeFailure(message)}
    print("PASS \(message)")
}
func digest(_ path:String) -> String {
    var all=""
    for case let file as String in FileManager.default.enumerator(atPath:path) ?? FileManager.default.enumerator(atPath:"/")! {
        if let data=FileManager.default.contents(atPath:path+"/"+file) { all+=file+":"+SHA256.hash(data:data).description+"\n" }
    }
    return all
}
@MainActor func test() async throws {
    let root=RuntimePaths.data.path
    precondition(root.hasPrefix("/tmp/chatterbox-agent-tools."))
    let home=ProcessInfo.processInfo.environment["CHATTERBOX_TOOLS_HOME"]!
    let fm=FileManager.default
    let project=root+"/projects/sdhq"; try fm.createDirectory(atPath:project+"/.claude/skills/wp-check",withIntermediateDirectories:true)
    try "---\nname: wp-check\n---\n".write(toFile:project+"/.claude/skills/wp-check/SKILL.md",atomically:true,encoding:.utf8)
    try #"{"mcpServers":{"wordpress":{"command":"wp-mcp","args":["--site","sdhq"]}}}"#.write(toFile:project+"/.mcp.json",atomically:true,encoding:.utf8)
    // The agents' own config, as on this Mac.
    try fm.createDirectory(atPath:home+"/.claude/skills/impeccable",withIntermediateDirectories:true)
    try "---\nname: impeccable\n---\n".write(toFile:home+"/.claude/skills/impeccable/SKILL.md",atomically:true,encoding:.utf8)
    try #"{"mcpServers":{"inspo":{"type":"http","url":"https://inspomcp.dev/api/mcp"},"graft":{"command":"node","args":["graft.mjs","mcp"],"env":{"GRAFT_TOKEN":"x","MODE":"dev"}}}}"#.write(toFile:home+"/.claude.json",atomically:true,encoding:.utf8)
    try fm.createDirectory(atPath:home+"/.codex",withIntermediateDirectories:true)
    try fm.createDirectory(atPath:home+"/.agents/skills/shared-skill",withIntermediateDirectories:true)
    try "---\nname: shared-skill\n---\n".write(toFile:home+"/.agents/skills/shared-skill/SKILL.md",atomically:true,encoding:.utf8)
    try fm.createSymbolicLink(atPath:home+"/.claude/skills/shared-skill",withDestinationPath:home+"/.agents/skills/shared-skill")
    for (dir,text) in [(home+"/.claude/skills/drifted","claude"),(home+"/.agents/skills/drifted","codex")] {
        try fm.createDirectory(atPath:dir,withIntermediateDirectories:true)
        try "---\nname: drifted\n---\n\(text)\n".write(toFile:dir+"/SKILL.md",atomically:true,encoding:.utf8)
    }
    try """
    model = "gpt-6.1-sol"
    [mcp_servers.inspo]
    url = "https://inspomcp.dev/api/mcp"
    [mcp_servers.helper]
    command = "./Helper.app/run"
    args = ["mcp"]
    cwd = "."
    enabled = false
    [mcp_servers.noun-project]
    command = "/usr/bin/node"
    args = ["dist/index.js"]
    enabled = false
    [mcp_servers.noun-project.env]
    NOUN_PROJECT_API_KEY = "secret"
    """.write(toFile:home+"/.codex/config.toml",atomically:true,encoding:.utf8)
    // Plugins: one switched on (with a server and a skill), one installed but off.
    for (name,on) in [("stripe",true),("cloudflare",false)] {
        let dir=home+"/.claude/plugins/cache/\(name)"
        try fm.createDirectory(atPath:dir+"/skills/\(name)-skill",withIntermediateDirectories:true)
        try "---\nname: x\n---\n".write(toFile:dir+"/skills/\(name)-skill/SKILL.md",atomically:true,encoding:.utf8)
        try #"{"mcpServers":{"api":{"type":"http","url":"https://example/mcp"}}}"#.write(toFile:dir+"/.mcp.json",atomically:true,encoding:.utf8)
        _ = on
    }
    try #"{"plugins":{"stripe@official":[{"installPath":"HOME/.claude/plugins/cache/stripe"}],"cloudflare@official":[{"installPath":"HOME/.claude/plugins/cache/cloudflare"}]}}"#.replacingOccurrences(of:"HOME",with:home).write(toFile:home+"/.claude/plugins/installed_plugins.json",atomically:true,encoding:.utf8)
    try #"{"enabledPlugins":{"stripe@official":true,"cloudflare@official":false}}"#.write(toFile:home+"/.claude/settings.json",atomically:true,encoding:.utf8)
    try fm.createDirectory(atPath:home+"/.codex/helper/Helper.app",withIntermediateDirectories:true)
    fm.createFile(atPath:home+"/.codex/helper/Helper.app/run",contents:Data("#!/bin/sh\n".utf8),attributes:[.posixPermissions:0o755])
    try fm.createDirectory(atPath:project+"/.codex",withIntermediateDirectories:true)
    try "[mcp_servers.sdhq-db]\ncommand = \"db-mcp\"\n".write(toFile:project+"/.codex/config.toml",atomically:true,encoding:.utf8)
    let before=digest(home)+digest(project)

    // T3: discovery
    let found=ToolDiscovery.discover(projectFolder:project)
    func item(_ kind:DiscoveredTool.Kind,_ name:String)->DiscoveredTool?{found.first{$0.kind==kind && $0.name==name}}
    try check(item(.server,"inspo")?.agents == [.claude,.codex],"a server both agents have is one row for both")
    try check(item(.server,"graft")?.source == .claude && item(.server,"wordpress")?.source == .project,"Claude's and the project's own servers are found")
    try check(item(.server,"noun-project")?.enabledThere == false,"Codex servers it has switched off are marked off")
    try check(item(.skill,"impeccable") != nil && item(.skill,"wp-check")?.source == .project,"Claude's and the project's skills are found")
    try check(found.filter{$0.kind == .skill && $0.name=="shared-skill"}.map(\.agents)==[[.claude,.codex]],"a skill both agents load from one folder is one row for both")
    try check(found.filter{$0.kind == .skill && $0.name=="drifted"}.count==2 && item(.skill,"drifted")?.drift==true,"copies that differ are both listed and marked")
    try check(item(.connector,"ChatGPT apps")?.offKey == ToolKey.codexApps,"Codex's apps are one connector row")
    try check(item(.server,"plugin:stripe:api")?.offKey == ToolKey.server("plugin_stripe_api") && item(.skill,"stripe:stripe-skill") != nil,"a switched-on plugin's servers and skills are found")
    try check(!found.contains { $0.name.contains("cloudflare") },"a plugin that's switched off isn't listed")
    try check(item(.server,"graft")?.importable?.env == ["MODE":"dev"],"import copies plain env and leaves keys for Secrets")
    let helper=item(.server,"helper")?.importable
    try check(helper?.command==home+"/.codex/helper/Helper.app/run" && helper?.cwd==home+"/.codex/helper","a server with relative paths imports with absolute ones")
    ToolDiscovery.noteClaudeServers(["inspo","claude.ai Gmail","claude.ai Google Calendar"])
    try check(ToolDiscovery.connectors().map(\.name).contains("Gmail"),"claude.ai connectors a chat loaded are listed")

    // T2: levels
    let runtime=try ConversationRuntime(root:RuntimePaths.data)
    var p=ConversationRecord(model:"default",effort:"",personality:.neutral);p.projectFolder=project;p.activeBackend = .claude
    let projectChat=try runtime.insert(p)
    var st=ConversationRecord(model:"default",effort:"",personality:.neutral);st.studioID=UUID();st.activeBackend = .codex
    st.codex=CodexSettings(folder:root,canEdit:false,mode:"fullAccess")
    let studioChat=try runtime.insert(st)
    let plain=try runtime.insert(ConversationRecord(model:"default",effort:"",personality:.neutral))
    let baseline=ClaudeCodeProcess.arguments(.init(cwd:root,model:"opus",effort:"",permissionMode:"default",appendSystemPrompt:"x"))
    try check(ToolScopes.effective(for:projectChat).isEmpty && ToolScopes.fingerprint(for:projectChat).isEmpty,"no Tools settings: nothing changes")
    let linear=ToolServer(name:"linear",kind:.url,url:"https://mcp.linear.app/mcp",bearerSecret:"LINEAR_TOKEN")
    let wp=ToolServer(name:"wp",kind:.command,command:"wp-mcp",args:["--x"],agents:[.claude])
    let figma=ToolServer(name:"figma",kind:.url,url:"https://figma/mcp")
    try ToolScopes.save([
        "chatterbox":ToolSet(servers:[linear],off:[ToolKey.skill("impeccable")]),
        "studios":ToolSet(servers:[figma],off:[ToolKey.server("inspo"),ToolKey.codexApps]),
        ToolScope.project(project).key:ToolSet(servers:[wp],off:[ToolKey.server("linear"),ToolKey.connector("Gmail")],skillFolders:[project+"/.claude/skills"]),
    ])
    let ep=ToolScopes.effective(for:projectChat), es=ToolScopes.effective(for:studioChat), eplain=ToolScopes.effective(for:plain)
    try check(eplain.servers.map(\.name)==["linear"],"a plain chat gets Chatterbox-wide")
    try check(Set(es.servers.map(\.name))==["linear","figma"] && es.isOff(ToolKey.server("inspo")),"a Studio chat gets Chatterbox-wide + Studios, with its offs")
    // Each Studio has its own set: the old shared one is copied into each, then one can differ.
    var st2=ConversationRecord(model:"default",effort:"",personality:.neutral);st2.studioID=UUID()
    let otherStudioChat=try runtime.insert(st2)
    let migrated=try ToolScopes.migrateStudios([st.studioID!,st2.studioID!])
    try check(migrated,"the shared Studios set is migrated")
    var perStudio=ToolScopes.load()
    try check(perStudio["studios"]==nil && perStudio[ToolScope.studio(st.studioID!).key]==perStudio[ToolScope.studio(st2.studioID!).key],"each Studio gets its own copy; the shared one is gone")
    let again=try ToolScopes.migrateStudios([st.studioID!])
    try check(!again,"migration runs once")
    perStudio[ToolScope.studio(st2.studioID!).key]?.servers.removeAll();try ToolScopes.save(perStudio)
    try check(ToolScopes.effective(for:otherStudioChat).servers.map(\.name)==["linear"] && Set(ToolScopes.effective(for:studioChat).servers.map(\.name))==["linear","figma"],"one Studio's change leaves the other Studio alone")
    try check(ToolScopes.effective(_:[.chatterbox,.studio(UUID())],sets:[:]).isEmpty,"a Studio with no set and no old shared set adds nothing")
    try check(ep.servers.map(\.name)==["wp"],"a project can turn off a Chatterbox-wide server for itself")
    try check(ep.isOff(ToolKey.skill("impeccable")),"Chatterbox-wide offs reach every level")
    var side=projectChat.record;side.id=UUID();side.projectFolder=nil;side.sidechatOf=projectChat.id;side.sidechatProjectFolder=project
    let planning = ChatSession(record:side)
    let sideTools = ToolScopes.effective(for:planning)
    try check(sideTools.servers.map(\.name) == ["wp","chatterbox_sidechat"], "Sidechat inherits project tools plus its own file and message tools")
    let expected = [RuntimePaths.sidechatsDirectory.path,RuntimePaths.data.path,side.id.uuidString,projectChat.id.uuidString]
    let claudeFile = planning.claudeToolsMCPConfigFile(sideTools)!
    let claudeJSON = try JSONDecoder().decode(JSON.self,from:Data(contentsOf:URL(fileURLWithPath:claudeFile)))
    let claudeConfig = claudeJSON["mcpServers"]?["chatterbox_sidechat"]
    let codexConfig = planning.codexToolsConfig(sideTools,codexServers:[])["mcp_servers.chatterbox_sidechat"]
    let geminiConfig = planning.geminiToolsMCPServers(sideTools).first { $0["name"]?.string == "chatterbox_sidechat" }
    for config in [claudeConfig,codexConfig,geminiConfig] {
        let args = config?["args"]?.array?.compactMap(\.string) ?? []
        try check(config?["command"]?.string == "/usr/bin/python3" && args.first == "-I" &&
                  args.count == 6 && args[1].hasSuffix("/Resources/bin/sidechat-tools") && Array(args.suffix(4)) == expected,
                  "isolated helper with a fixed sender, parent and paths")
    }
    try check(ToolScopes.fingerprint(for:planning) == ToolScopes.fingerprint(for:planning), "Sidechat tool config is stable")
    side.sidequestOf=projectChat.id
    try check(ToolScopes.effective(for:ChatSession(record:side)).servers.map(\.name)==["wp"],"sidequests keep their existing tools")
    side.sidequestOf=nil;side.workOf=projectChat.id
    try check(ChatSession(record:side).sidechatServer == nil,"work threads do not get the Sidechat helper")

    // T4: Claude's launch
    let file=projectChat.claudeToolsMCPConfigFile(ep)!
    let spec=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:file))) as! [String:Any]
    try check(((spec["mcpServers"] as! [String:Any])["wp"] as! [String:Any])["command"] as? String=="wp-mcp","the added servers go in a --mcp-config file")
    let mode=try fm.attributesOfItem(atPath:file)[.posixPermissions] as? Int
    try check(mode==0o600,"that file is readable only by this user")
    let rules=ChatSession.claudeDisallowedTools(ep)
    try check(rules.contains("mcp__linear") && rules.contains("mcp__claude_ai_Gmail") && rules.contains("Skill(impeccable)"),"what's off becomes tool rules (server, connector, skill)")
    var shared=ep;shared.skillFolders.append(home+"/.agents/skills/shared-skill");shared.skillFolderAgents[home+"/.agents/skills/shared-skill"]=[.codex]
    try check(shared.skillFolders(for:.claude).count==1 && shared.skillFolders(for:.codex).count==2,"a skill shared with one agent goes only to that agent")
    let plugin=projectChat.claudeToolsPluginDir(ep)!
    try check(fm.fileExists(atPath:plugin+"/skills/wp-check/SKILL.md") && fm.fileExists(atPath:plugin+"/.claude-plugin/plugin.json"),"added skill folders become a plugin")
    let args=ClaudeCodeProcess.arguments(.init(cwd:root,model:"opus",effort:"",permissionMode:"default",appendSystemPrompt:"x",toolsMCPConfig:file,disallowedTools:rules,pluginDirs:[plugin]))
    try check(args.contains("--mcp-config="+file) && args.contains("--disallowedTools=mcp__linear") && args.contains(plugin),"Claude's launch carries them, joined with =")
    try check(ClaudeCodeProcess.arguments(.init(cwd:root,model:"opus",effort:"",permissionMode:"default",appendSystemPrompt:"x"))==baseline,"a launch without tools is unchanged")

    // T5: Codex's thread config
    let codex=studioChat.codexToolsConfig(es,codexServers:ToolDiscovery.codexServerNames())
    try check(codex["mcp_servers.figma"]?["url"]?.string=="https://figma/mcp","Codex threads get the added servers")
    try check(codex["mcp_servers.inspo.enabled"]==false && codex["features.apps"]==false,"and its own servers and apps switched off")
    let stray=studioChat.codexToolsConfig(EffectiveTools(off:[ToolKey.server("not-a-codex-server")]),codexServers:ToolDiscovery.codexServerNames())
    try check(stray.isEmpty,"servers Codex doesn't have aren't named")
    try check(projectChat.codexToolsConfig(ep,codexServers:[])["mcp_servers.wp"]==nil,"a Claude-only server stays out of Codex")
    let key1=studioChat.codexConfigurationKey
    var sets=ToolScopes.load();sets[ToolScope.studio(st.studioID!).key]?.off.removeAll{$0==ToolKey.codexApps};try ToolScopes.save(sets)
    try check(studioChat.codexConfigurationKey != key1,"a change reloads the Codex thread")
    try check(item(.server,"sdhq-db")?.source == .project && ToolDiscovery.codexServerNames(projectFolder:project).contains("sdhq-db"),"a project's .codex/config.toml servers are found, and can be switched off")

    // T6: the toolbar's Tools popover
    func state(_ list:[ToolDiscovery.LoadedServer],_ name:String)->ToolDiscovery.LoadedServer.State?{list.first{$0.name==name}?.state}
    let claudeLoads=ToolDiscovery.loadedServers(.claude,projectFolder:project,tools:ep)
    try check([state(claudeLoads,"inspo"),state(claudeLoads,"graft"),state(claudeLoads,"wordpress"),state(claudeLoads,"plugin:stripe:api")].allSatisfy{$0 == .on},"a Claude chat lists ~/.claude.json's, the project's and plugins' servers")
    try check(state(claudeLoads,"wp") == .addedInChatterbox && state(claudeLoads,"sdhq-db")==nil,"plus what Chatterbox adds, and not Codex's")
    let codexLoads=ToolDiscovery.loadedServers(.codex,projectFolder:project,tools:es)
    try check(state(codexLoads,"inspo") == .offInChatterbox && state(codexLoads,"noun-project") == .offInConfig,"a Codex chat marks what Chatterbox or its config switched off")
    try check(state(codexLoads,"sdhq-db") == .on && state(codexLoads,"figma") == .addedInChatterbox,"and lists the project's and Chatterbox's servers")
    try check(ChatSession.claudeToolSearch([:]) && ChatSession.claudeToolSearch(["ANTHROPIC_BASE_URL":"https://api.anthropic.com"]),"tool search is on by default")
    try check(!ChatSession.claudeToolSearch(["ANTHROPIC_BASE_URL":"http://127.0.0.1:8317"]),"and off on another base URL")
    try check(ChatSession.claudeToolSearch(["ANTHROPIC_BASE_URL":"http://127.0.0.1:8317","ENABLE_TOOL_SEARCH":"true"]) && !ChatSession.claudeToolSearch(["ENABLE_TOOL_SEARCH":"false"]),"unless ENABLE_TOOL_SEARCH says otherwise")

    // T7: Gemini discovery, loadedServers and ACP mcpServers
    let geminiConfigDir = home + "/.gemini/config"
    try fm.createDirectory(atPath: geminiConfigDir, withIntermediateDirectories: true)
    try #"{"mcpServers":{"inspo":{"url":"https://inspomcp.dev/api/mcp"},"vispix":{"serverUrl":"https://mcp.vispix.dev/mcp"}}}"#.write(toFile: geminiConfigDir + "/mcp_config.json", atomically: true, encoding: .utf8)
    try #"{"entries":[{"path":"~/.agents/skills"}]}"#.write(toFile: geminiConfigDir + "/skills.json", atomically: true, encoding: .utf8)
    let foundWithGemini = ToolDiscovery.discover(projectFolder: project)
    try check(foundWithGemini.first { $0.kind == .server && $0.name == "inspo" }?.agents == [.claude, .codex, .gemini], "a server all three agents have merges into one row")
    try check(foundWithGemini.first { $0.kind == .server && $0.name == "vispix" }?.detail == "https://mcp.vispix.dev/mcp", "Gemini serverUrl entries are discovered")
    try check(foundWithGemini.first { $0.kind == .skill && $0.name == "shared-skill" }?.agents == [.claude, .codex, .gemini], "Gemini skills.json entries merge with Claude and Codex")
    let geminiLoads = ToolDiscovery.loadedServers(.gemini, projectFolder: project, tools: es)
    try check(state(geminiLoads, "vispix") == .on && state(geminiLoads, "inspo") == .offInChatterbox && state(geminiLoads, "figma") == .addedInChatterbox,
              "a Gemini chat lists its own servers and what Chatterbox adds")
    let acpServers = studioChat.geminiToolsMCPServers(es)
    try check(acpServers.compactMap { $0["name"]?.string }.sorted() == ["figma", "linear"], "Gemini ACP mcpServers carries Chatterbox servers targeting Gemini")
    try check(ChatSession.agentHasServer("vispix", .gemini, session: studioChat) && !ChatSession.agentHasServer("missing-srv", .gemini, session: studioChat),
              "agentHasServer checks Gemini's own config")
    try fm.removeItem(atPath: home + "/.gemini")

    // T8: Per-agent tool scoping (Chatterbox → Studio/Project → Agent), `on` overrides, and Gemini skill staging
    let skillPackDir = root + "/skill-pack"
    for name in ["archery-proof", "archery-email"] {
        try fm.createDirectory(atPath: skillPackDir + "/\(name)", withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: \(name) skill\n---\nBody\n".write(toFile: skillPackDir + "/\(name)/SKILL.md", atomically: true, encoding: .utf8)
    }
    let agentID = UUID()
    var archieRecord = ConversationRecord(model: "default", effort: "", personality: .neutral)
    archieRecord.studioID = st.studioID
    archieRecord.agentID = agentID
    archieRecord.activeBackend = .gemini
    let archieChat = try runtime.insert(archieRecord)
    let outlookServer = ToolServer(name: "outlook", kind: .url, url: "https://mcp.outlook.example/mcp")
    try ToolScopes.save([
        "chatterbox": ToolSet(servers: [linear], off: [ToolKey.skill("impeccable")]),
        ToolScope.studio(st.studioID!).key: ToolSet(
            servers: [figma],
            off: [ToolKey.server("linear"), ToolKey.skill("archery-email")],
            skillFolders: [skillPackDir]
        ),
        ToolScope.agent(agentID).key: ToolSet(
            servers: [outlookServer],
            off: [ToolKey.server("figma")],
            on: [ToolKey.server("linear"), ToolKey.skill("archery-email")]
        ),
    ])
    let archieEffective = ToolScopes.effective(for: archieChat)
    try check(ToolScopes.scopes(for: archieChat) == [.chatterbox, .studio(st.studioID!), .agent(agentID), .chat(archieChat.id)],
              "an Agent chat layers Chatterbox → Studio → Agent → Chat")
    try check(Set(archieEffective.servers.map(\.name)) == ["linear", "outlook"],
              "an Agent inherits parent scopes, can turn off a Studio server, and can re-enable a server turned off above")
    try check(!archieEffective.isOff(ToolKey.skill("archery-email")) && archieEffective.isOff(ToolKey.skill("impeccable")),
              "an Agent's `on` list re-enables a skill turned off by its Studio while keeping other parent offs")
    let studioOnlyEffective = ToolScopes.effective(for: studioChat)
    try check(ChatSession.activeSkillPaths(studioOnlyEffective, for: .gemini).map(\.0) == ["archery-proof"],
              "Studio-level skill off excludes that skill from scoped skill folders")
    try check(ChatSession.activeSkillPaths(archieEffective, for: .gemini).map(\.0) == ["archery-email", "archery-proof"],
              "Agent-level `on` restores the skill in scoped skill folders for all providers")
    let geminiStage = archieChat.geminiToolsSkillDir(archieEffective)!
    let stagedSkillFile = geminiStage + "/.agents/skills/archery-email/SKILL.md"
    let stagedAttrs = try fm.attributesOfItem(atPath: geminiStage + "/.agents/skills/archery-email")
    try check(fm.fileExists(atPath: stagedSkillFile) && (stagedAttrs[.type] as? FileAttributeType) == .typeDirectory,
              "Gemini scoped skills stage real directories under .agents/skills/ for agy --add-dir")
    let agentKey1 = ToolScopes.fingerprint(for: archieChat)
    var updatedSets = ToolScopes.load()
    updatedSets[ToolScope.agent(agentID).key]?.servers.removeAll()
    try ToolScopes.save(updatedSets)
    try check(ToolScopes.fingerprint(for: archieChat) != agentKey1, "Agent tool changes update the session fingerprint")

    // T9: Standalone Chats baseline (.chats) + per-chat (.chat(id)) overrides + SkillLibrary discovery
    let libPack = RuntimePaths.data.appendingPathComponent("SkillLibrary/dev/dev-plan", isDirectory: true)
    try fm.createDirectory(at: libPack, withIntermediateDirectories: true)
    try "---\nname: dev-plan\ndescription: plan\n---\n".write(toFile: libPack.path + "/SKILL.md", atomically: true, encoding: .utf8)
    let packs = ToolScopes.skillLibraryPacks()
    try check(packs.count == 1 && packs[0].name == "dev" && packs[0].skillCount == 1, "SkillLibrary packs are discovered with skill counts")
    let standaloneNote = ToolServer(name: "notes", kind: .url, url: "https://mcp.notes.example/mcp")
    let chatOnly = ToolServer(name: "scratch", kind: .url, url: "https://mcp.scratch.example/mcp")
    try ToolScopes.save([
        "chatterbox": ToolSet(servers: [linear]),
        "chats": ToolSet(servers: [standaloneNote]),
        ToolScope.chat(plain.id).key: ToolSet(servers: [chatOnly], off: [ToolKey.server("linear")]),
    ])
    let plainEffective = ToolScopes.effective(for: plain)
    try check(ToolScopes.scopes(for: plain) == [.chatterbox, .chats, .chat(plain.id)], "a standalone chat layers Chatterbox → All Chats → Chat")
    try check(Set(plainEffective.servers.map(\.name)) == ["notes", "scratch"], "standalone chat inherits All Chats and applies its own per-chat overrides")

    // T10: Canonical Skills Directory (SkillCatalog) + scope selection & provider delivery
    let createdVoice = try SkillCatalog.createSkill(
        slug: "shelby-voice",
        name: "Shelby Voice",
        description: "Write messages in Shelby's voice.",
        categories: ["Core"],
        body: "Keep it warm and concise."
    )
    let createdIOS = try SkillCatalog.createSkill(
        slug: "mobilebuildmcp-cli",
        name: "MobileBuildMCP CLI",
        description: "Build and test iOS apps.",
        categories: ["iOS & Mac", "Dev"],
        body: "Use mobilebuildmcp."
    )
    try check(createdVoice.id == "shelby-voice" && createdVoice.categories == ["Core"], "SkillCatalog creates flat skill folder + category metadata")
    try check(SkillCatalog.resolvePath(id: "shelby-voice") == createdVoice.folderPath, "SkillCatalog resolves canonical path by slug")
    try check(SkillCatalog.resolvePath(id: "../etc") == nil, "SkillCatalog blocks path traversal slugs")
    let importedPack = try SkillCatalog.importFolder(from: RuntimePaths.data.appendingPathComponent("SkillLibrary/dev"), categories: ["Dev"])
    try check(importedPack.map(\.id) == ["dev-plan"] && importedPack[0].categories == ["Dev"], "SkillCatalog imports a pack folder into flat slugs with category tag")
    try check(Set(SkillCatalog.entries(inCategory: "Dev").map(\.id)) == ["dev-plan", "mobilebuildmcp-cli"], "SkillCatalog filters entries by category")
    try SkillCatalog.renameCategory(from: "Core", to: "Essentials")
    try check(SkillCatalog.entry(id: "shelby-voice")?.categories == ["Essentials"], "SkillCatalog renames category across Skills.json without changing skill slug")

    // Layering: Global (.chatterbox) -> Playbook (.tag) -> Project (.project) with off/on & provider filters
    let catalogSets: [String: ToolSet] = [
        ToolScope.chatterbox.key: ToolSet(skills: ["shelby-voice", "dev-plan"]),
        ToolScope.tag("ios-app").key: ToolSet(skills: ["mobilebuildmcp-cli"], skillAgents: ["mobilebuildmcp-cli": [.claude, .gemini]]),
        ToolScope.project(project).key: ToolSet(off: [ToolKey.skill("dev-plan")]),
    ]
    let layered = ToolScopes.effective([.chatterbox, .tag("ios-app"), .project(project)], sets: catalogSets)
    try check(ChatSession.activeSkillPaths(layered, for: .claude).map(\.0) == ["shelby-voice", "mobilebuildmcp-cli"],
              "Claude receives Global + Playbook catalog skills minus Project off")
    try check(ChatSession.activeSkillPaths(layered, for: .codex).map(\.0) == ["shelby-voice"],
              "Codex respects per-skill agent filter while receiving Global catalog skills")
    try check(ChatSession.activeSkillPaths(layered, for: .gemini).map(\.0) == ["shelby-voice", "mobilebuildmcp-cli"],
              "Gemini receives Global + Playbook catalog skills identically")
    let claudeCatalogPlugin = projectChat.claudeToolsPluginDir(layered)!
    try check(fm.fileExists(atPath: claudeCatalogPlugin + "/skills/shelby-voice/SKILL.md")
              && fm.fileExists(atPath: claudeCatalogPlugin + "/skills/mobilebuildmcp-cli/SKILL.md"),
              "Claude plugin dir links canonical catalog skills")
    let codexCatalogCfg = projectChat.codexToolsConfig(layered, codexServers: [])
    let codexSkillArr = codexCatalogCfg["skills.config"]?.array ?? []
    try check(codexSkillArr.contains { $0["path"]?.string == ChatSession.codexSkillPath(createdVoice.folderPath) + "/SKILL.md" && $0["enabled"]?.bool == true },
              "Codex skills.config points directly at ~/Chatterbox/Skills/<slug>/SKILL.md")
    let geminiCatalogStage = projectChat.geminiToolsSkillDir(layered)!
    try check(fm.fileExists(atPath: geminiCatalogStage + "/.agents/skills/mobilebuildmcp-cli/SKILL.md"),
              "Gemini stages canonical catalog skills under .agents/skills/")
    // Fingerprint responds to catalog skill changes
    try ToolScopes.save([ToolScope.project(project).key: ToolSet(skills: ["shelby-voice"])])
    let fp1 = ToolScopes.fingerprint(for: projectChat)
    try ToolScopes.save([ToolScope.project(project).key: ToolSet(skills: ["shelby-voice", createdIOS.id])])
    let fp2 = ToolScopes.fingerprint(for: projectChat)
    try check(!fp1.isEmpty && fp1 != fp2, "Adding a catalog skill changes the session fingerprint")

    // T11: a shared Codex app-server must still give each chat its own list.
    func codexChat() -> ChatSession {
        var r = ConversationRecord(model: "default", effort: "", personality: .neutral)
        r.projectFolder = project
        r.activeBackend = .codex
        r.codex = CodexSettings(folder: project, canEdit: false, mode: "readOnly")
        return ChatSession(record: r)
    }
    let first = codexChat(), second = codexChat()
    let voice = ChatSession.codexSkillPath(createdVoice.folderPath)
    let plan = ChatSession.codexSkillPath(importedPack[0].folderPath)
    let linked = ChatSession.codexSkillPath(skillPackDir + "/archery-email")
    let secondKey = ToolScope.chat(second.id).key
    var scoped: [String: ToolSet] = [
        "chatterbox": ToolSet(skills: ["shelby-voice", createdIOS.id, "missing"], skillAgents: [createdIOS.id: [.claude]]),
        secondKey: ToolSet(off: [ToolKey.skill("shelby-voice")], skills: ["dev-plan"], skillFolders: [linked])
    ]
    try ToolScopes.save(scoped)
    let roots = ChatSession.codexSkillRoots(in: scoped)
    try check(roots == [voice, plan, linked].sorted(), "only existing Codex-assigned directories are registered, including linked skills")
    try check(roots.allSatisfy { !$0.hasPrefix("/tmp/") }, "extra roots use Codex’s physical paths for macOS temp directory aliases")
    let firstRules = ChatSession.codexSkillConfig(ToolScopes.effective(for: first), roots: roots)
    let secondRules = ChatSession.codexSkillConfig(ToolScopes.effective(for: second), roots: roots)
    func selectors(_ rules: [JSON], _ enabled: Bool) -> Set<String> {
        Set(rules.filter { $0["enabled"]?.bool == enabled }.compactMap { $0["path"]?.string })
    }
    let allowed = [voice + "/SKILL.md"], others = [plan + "/SKILL.md", linked + "/SKILL.md"]
    try check(selectors(firstRules, true) == Set(allowed) && selectors(firstRules, false) == Set(others) &&
              selectors(secondRules, true) == Set(others) && selectors(secondRules, false) == Set(allowed),
              "same-folder threads explicitly exclude one another's roots")
    let empty = ChatSession.codexSkillConfig(EffectiveTools(), roots: roots)
    try check(selectors(empty, false).count == roots.count, "a chat without assignments gets none of the shared roots")
    try check(first.availableSlashCommands.map(\.name) == ["shelby-voice"] &&
              second.availableSlashCommands.map(\.name) == ["archery-email", "dev-plan"] &&
              CompanionMapper.commands(second) == second.availableSlashCommands,
              "Mac and companion commands are scoped by chat even before a folder lookup")
    let invoke = UserMessage(text: "/shelby-voice draft the reply", attachments: [])
    let sent = first.inputs(for: invoke)
    try check(sent.first?["type"]?.string == "skill" && sent.first?["path"]?.string == allowed[0] &&
              sent.last?["text"]?.string == "draft the reply" && second.inputs(for: invoke).first?["text"]?.string == invoke.text,
              "only an enabled slash command becomes a native skill input and its arguments survive")
    scoped[secondKey]?.off = []
    try ToolScopes.save(scoped)
    try check(second.availableSlashCommands.count == 3 && second.inputs(for: invoke) == sent &&
              first.availableSlashCommands.count == 1, "scope toggles update commands and invocation in the intended thread")
    second.record.openModel = "local"
    try check(second.availableSlashCommands.isEmpty, "open models do not receive local Codex skills")

    try check(digest(home)+digest(project)==before,"the agents' own config files are untouched")
    for s in runtime.sessions {s.shutdown()};try runtime.flush()
    print("PASS agent tools")
}
Task { @MainActor in do {try await test();exit(0)} catch {print("FAIL \(error.localizedDescription)");exit(1)} }
RunLoop.main.run()
