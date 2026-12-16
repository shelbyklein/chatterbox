import SwiftUI

@main
struct ChatterboxApp: App {
    @State private var model = AppModel()
    @AppStorage("showMenuBarIcon", store: AppPreferences.defaults) private var showsMenuBarIcon = true

    private var usingStudio: Bool { StudioClient.shared.active }

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environment(model)
                .defaultAppStorage(AppPreferences.defaults)
                .task {
                    // A paired phone or the other Mac can update the palette
                    // while this window is open. Keep the current selection intact.
                    while !Task.isCancelled {
                        MacModelColors.update()?.display(in: AppPreferences.defaults)
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    }
                }
                .task {
                    guard Flavor.studioConfigured, !RuntimePaths.isIsolatedDataDir else { return }
                    while !Task.isCancelled {
                        await StudioClient.shared.refreshDirectory()
                        do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    }
                }
                .onOpenURL { url in
                    guard url.scheme==Flavor.current.urlScheme,url.host=="chat",let id=UUID(uuidString:url.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))) else{return}
                    if usingStudio { StudioClient.shared.leave() }
                    model.selectedID=id
                }
                .task {
                    #if DEBUG
                    MobilePush.shared.runRequestedSetup()
                    #endif
                }
        }
        .commands {
            CommandGroup(after: .help) {
                Button("Preview Desk Status Animation") { DeskModel.shared.triggerPreviewUpdate() }
                    .keyboardShortcut("k", modifiers: [.shift, .option, .command])
                Button("Report a Freeze") { Diagnostics.shared.reportFreeze() }
                    .keyboardShortcut("d", modifiers: [.control, .option, .command])
            }
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { model.askNewChat() }
                    .keyboardShortcut("n")
                if !usingStudio {
                    Button("New Claude Chat") { model.askNewChat(backend: .claude) }
                        .keyboardShortcut("n", modifiers: [.command, .option])
                    Button("New Codex Chat") { model.askNewChat(backend: .codex) }
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                    Button("New Gemini Chat") { model.askNewChat(backend: .gemini) }
                    Divider()
                    Button("New Project\u{2026}") { model.showingNewProject = true }
                        .keyboardShortcut("n", modifiers: [.command, .control])
                    Button("Open Project\u{2026}") { model.chooseAndOpenProject() }
                        .keyboardShortcut("o")
                    Button("New Project from GitHub\u{2026}") { model.showingCloneFromGitHub = true }
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                }
            }
        }

        .commands {
            // ⌘⇧P belongs to the mode menu; there's nothing to print.
            CommandGroup(replacing: .printItem) {}
            // Settings open in the main window rather than a window of their own.
            CommandGroup(replacing: .appSettings) {
                Button("Settings\u{2026}") {
                    if usingStudio { StudioClient.shared.showDetails = true; return }
                    model.showingSettings = true
                }
                    .keyboardShortcut(",")
            }

            CommandMenu("Go") {
                if Flavor.studioConfigured {
                    Button(usingStudio ? "Return to " + Flavor.localComputer : "Switch to " + Flavor.otherComputer) {
                        if usingStudio { StudioClient.shared.leave() } else { StudioClient.shared.enter() }
                    }
                    .keyboardShortcut("s", modifiers: [.command, .control, .shift])
                }
                if !usingStudio {
                    Button("Quick Switcher\u{2026}") { ChatCommands.shared.showingQuickSwitcher.toggle() }
                        .keyboardShortcut("k")
                    Divider()
                    Button("Next Chat") { model.selectAdjacentChat(1) }
                        .keyboardShortcut("]", modifiers: [.command, .shift])
                    Button("Previous Chat") { model.selectAdjacentChat(-1) }
                        .keyboardShortcut("[", modifiers: [.command, .shift])
                    Divider()
                    // ⌘0 opens the Desk; ⌘1–⌘4 switch views, in the toolbar's order.
                    Button("Desk") { model.showDesk() }
                    .keyboardShortcut("0")
                    Button("Activity") { model.showActivity() }
                    .keyboardShortcut("1")
                    Button("Hubs") { model.showHubs() }
                    .keyboardShortcut("2")
                    Button("Chats") { model.showView(.chats) }
                    .keyboardShortcut("3")
                    Button("Agents") { model.showView(.agents) }
                    .keyboardShortcut("4")
                    if let chatterbox = model.chatterboxProject {
                        Divider()
                        Button("Chatterbox") { model.openInCurrentSidebar(chatterbox) }
                    }
                    Divider()
                    Button("Agent Browser") { model.showingAgentBrowser.toggle() }
                        .keyboardShortcut("b", modifiers: [.option, .command])
                }
            }

            CommandMenu("Chat") {
                if !usingStudio {
                    if let session = model.selected {
                        RestartThreadControl(session: session)
                    }
                    Divider()
                    Button("Choose Model\u{2026}") { ChatCommands.shared.toggleModelPopover() }
                        .keyboardShortcut("m", modifiers: [.command, .shift])
                    Button("Choose Mode\u{2026}") { ChatCommands.shared.toggleModePopover() }
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                    Divider()
                    Button("Open Terminal Here") { model.openTerminal() }
                        .keyboardShortcut("t", modifiers: [.command, .option])
                        .disabled(model.selected == nil)
                }
            }
        }

        MenuBarExtra(isInserted: $showsMenuBarIcon) {
            MenuBarPanel(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}
