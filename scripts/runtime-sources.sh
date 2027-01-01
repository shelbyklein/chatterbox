#!/bin/bash
set -euo pipefail
# Source list for the Foundation-only conversation engine, shared with the daemon.
for name in Models ChatSession ChatSession+Claude ChatSession+Codex ChatSession+Gemini ChatSession+Bedrock GeminiACP BedrockModels AgentStore AgentWatchers WorkThreadStore ChatSession+Host ChatSession+Status ChatSession+Summary ChatSession+Shell ChatSession+Remote ChatSession+PC RemoteMachine ChatSession+Tasks ChatSession+Issues ChatSession+Sidequest ChatSession+Work ChatSession+Pressure ChatSession+Tools SkillCatalog ToolScopes ToolDiscovery ThreadTools ProjectAutomations ClaudeCode CodexAppServer HostClient Usage ClaudeModels SlashCommands Tools ModelPresets ModelSelection GitHub GitHubIssues IssuePrompts Prompts PermissionModes Secrets CodexRoute BackgroundTasks ChatComputer CodexModelCatalog; do
  printf '%s\n' "Chatterbox/Engine/$name.swift"
done
printf '%s\n' Chatterbox/Support/JSON.swift Chatterbox/Support/HostProtocol.swift Chatterbox/Support/Attachments.swift
printf '%s\n' Shared/Flavor.swift Shared/AppPreferences.swift Shared/Backend.swift Shared/MediaKind.swift Shared/PromptUpload.swift Shared/FilePaths.swift Shared/BrowserLink.swift Shared/ContextEdit.swift Shared/CompanionAPI.swift Shared/MobileSharedMedia.swift Shared/Changelog.swift Shared/AppVersion.swift Shared/ThreadPlace.swift
find -L ChatterboxRuntime -name '*.swift' ! -name RuntimeClient.swift
