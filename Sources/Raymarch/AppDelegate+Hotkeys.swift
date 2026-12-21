import AppKit
import RaymarchCore

extension AppDelegate {
    // MARK: Launcher shortcut

    func toggleLauncher() {
        // The shortcut closes any open mode, or refocuses a panel left open in the background.
        if panel.lostFocus { panel.refocus() }
        else if panel.isVisible { panel.dismiss() }
        else { toggle(appsMode, named: "apps", query: rootQuery) }
    }

    private func launcherHotKey(_ combo: KeyCombo) -> HotKey? {
        HotKey(combo: combo) { [weak self] in self?.toggleLauncher() }
    }

    /// A single setting in the picker, independent of the selected app and of the settings extension.
    func presentLauncherShortcut() {
        let query = panel.query
        let back = { [unowned self] in panel.present(appsMode, query: query) }
        var failure: String?
        let editor = PanelMode(name: "launcher-shortcut", placeholder: "Launcher shortcut, e.g. cmd+d") { [unowned self] text in
            func message(_ title: String) -> PanelResults {
                PanelResults([PanelItem(title: title, symbol: "keyboard", keepsOpen: true) {}])
            }
            if let error = failure {
                failure = nil
                return message(error)
            }
            let value = text.trimmingCharacters(in: .whitespaces)
            let combo = try? KeyCombo(parsing: value)
            if !value.isEmpty {
                guard let combo, !combo.modifiers.isEmpty || combo.isFunctionKey else {
                    return message("Type a shortcut like cmd+d or alt+space")
                }
            }
            let current = config.hotkey == combo && hotKey?.combo == combo
            let title: String
            if current { title = combo == nil ? "Launcher shortcut is off" : "Launcher shortcut" }
            else { title = combo == nil ? "Turn off launcher shortcut" : "Save launcher shortcut" }
            let row = PanelItem(title: title, symbol: "keyboard", shortcut: combo?.symbols, keepsOpen: true) { [unowned self] in
                if !current, let error = saveLauncherShortcut(combo) {
                    failure = error
                    return panel.requery()
                }
                back()
            }
            return PanelResults([row])
        } onClose: { back() }
        panel.present(editor, query: config.hotkey?.description ?? "")
    }

    private func saveLauncherShortcut(_ combo: KeyCombo?) -> String? {
        // Keep the old registration until the new one and the config write both succeed.
        let previous = hotKey
        if let combo {
            guard let replacement = launcherHotKey(combo) else { return "Shortcut unavailable. Try another combination." }
            hotKey = replacement
        }
        let error = editConfig { text in
            text = ConfigWriter.set(text, table: nil, key: "hotkey", literal: ConfigWriter.quote(combo?.description ?? ""))
        }
        if error != nil { hotKey = previous }
        return error
    }

    // MARK: Item hotkeys

    /// The hotkey set for an app (matched by name, ignoring case) or a command.
    func hotkey(for target: HotkeyTarget) -> KeyCombo? {
        switch target {
        case .app(let name): appHotkeyIndex[name.lowercased()]
        case .command(let id): config.commandHotkeys[id]
        }
    }

    /// Writes a hotkey for an item into the config file (nil removes it), then reloads.
    /// Any other item using the same keys loses them. Returns a message for the footer.
    func setHotkey(_ combo: KeyCombo?, for target: HotkeyTarget) -> String {
        let label = label(target)
        if let combo {
            let reserved = [config.hotkey, config.colorPicker.hotkey].compactMap { $0 }
            if reserved.contains(combo) { return "\(combo.symbols.joined()) is already a Raymarch shortcut" }
        }
        if let error = editConfig({ text in
            func write(_ table: String, _ key: String, _ value: String?) {
                text = ConfigWriter.set(text, table: table, key: key, value: value)
            }
            if let combo {
                for (name, c) in config.appHotkeys where c == combo && target != .app(name) { write("hotkeys.apps", name, nil) }
                for (id, c) in config.commandHotkeys where c == combo && target != .command(id) { write("hotkeys.commands", id, nil) }
            }
            switch target {
            case .app(let name):
                // Reuse the key as already written, so "safari" and "Safari" don't both end up in the file.
                let key = config.appHotkeys.keys.first { $0.lowercased() == name.lowercased() } ?? name
                write("hotkeys.apps", key, combo?.configString)
            case .command(let id):
                // Removing a hotkey the defaults set writes "" over it, so the default doesn't come back.
                let fallback = Config.standard.commandHotkeys[id] == nil ? nil : ""
                write("hotkeys.commands", id, combo?.configString ?? fallback)
            }
        }) { return error }
        return combo.map { "\(label): \($0.symbols.joined(separator: " "))" } ?? "Removed hotkey for \(label)"
    }

    /// A command's hotkey with text typed in the root search: the command takes that text, if it can.
    func runWithTyped(_ command: Command) -> Bool {
        guard panel.isVisible, panel.mode.name == AgentRows.rootMode, let withText = command.withText else { return false }
        guard config.search.shellCommand(for: panel.query) == nil else { return false }
        let typed = panel.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return false }
        withText(typed)
        return true
    }

    func unregisterHotKeys() {
        hotKey = nil
        colorHotKey = nil
        itemHotKeys = []
    }

    func registerItemHotKeys() {
        itemHotKeys = []
        for (name, combo) in config.appHotkeys {
            let hk = HotKey(combo: combo) { [weak self] in
                guard let self else { return }
                if panel.isVisible { panel.dismiss(restoreFocus: false) }
                if let app = apps.first(where: { $0.name.lowercased() == name.lowercased() }) {
                    recordLaunch("app:" + app.path)
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path),
                                                       configuration: NSWorkspace.OpenConfiguration())
                } else {
                    NSLog("raymarch: no app named \(name) for hotkey \(combo)")
                }
            }
            if let hk { itemHotKeys.append(hk) } else { NSLog("raymarch: could not register hotkey \(combo) for \(name)") }
        }
        for (id, combo) in config.commandHotkeys {
            // Default bindings can refer to disabled extensions or unavailable commands.
            guard let target = commands.first(where: { $0.id == id }) else { continue }
            let hk = HotKey(combo: combo, release: target.release) { [weak self] in
                guard let self, let command = commands.first(where: { $0.id == id }) else { return }
                recordLaunch("command:" + id)
                if runWithTyped(command) { return }
                if panel.isVisible && !command.keepsOpen { panel.dismiss() }
                command.run()
            }
            if let hk { itemHotKeys.append(hk) } else { NSLog("raymarch: could not register hotkey \(combo) for \(id)") }
        }
    }

    func registerHotKey() {
        if hotKey?.combo != config.hotkey { hotKey = nil }
        registerItemHotKeys()
        if let combo = config.hotkey, hotKey == nil {
            hotKey = launcherHotKey(combo)
            if hotKey == nil { NSLog("raymarch: could not register hotkey \(combo)") }
        }
        colorHotKey = nil
        if let combo = config.colorPicker.hotkey {
            colorHotKey = HotKey(combo: combo) { [weak self] in
                guard let self else { return }
                if panel.isVisible { panel.dismiss() }
                colorPicker.pick()
            }
            if colorHotKey == nil { NSLog("raymarch: could not register hotkey \(combo)") }
        }
    }

    /// Reminder shortcuts that should close the panel: ones with a modifier (so typing a query never
    /// matches) that aren't Raymarch's own hotkeys.
    var reminderCombos: Set<KeyCombo> {
        let own: Set<KeyCombo> = [config.hotkey, config.colorPicker.hotkey].compactMap { $0 }.reduce(into: []) { $0.insert($1) }
        return Set(appShortcuts.values.compactMap { ShortcutImport.combo(forKeys: $0.keys) })
            .filter { !$0.modifiers.isEmpty && !own.contains($0) }
    }

    /// Rescans only when something the index depends on may have changed.
    func rescanIfNeeded() {
        if appsDirty || Date().timeIntervalSince(lastScan) > 600 || currentImportStamps() != importStamps { rescan() }
    }

    private func currentImportStamps() -> [Date?] {
        config.shortcutImports.map {
            try? FileManager.default.attributesOfItem(atPath: ($0 as NSString).expandingTildeInPath)[.modificationDate] as? Date
        }
    }

    /// Watches the search paths, so adding, removing or moving an app marks the index for a rescan.
    private func watchSearchPaths() {
        let paths = config.search.paths.map { ($0 as NSString).expandingTildeInPath }
            .filter { FileManager.default.fileExists(atPath: $0) }
        guard appWatcher?.paths != paths else { return }
        appWatcher = DirectoryWatcher(paths: paths) { [weak self] in
            MainActor.assumeIsolated { self?.appsDirty = true }
        }
    }

    func rescan() {
        appsDirty = false
        lastScan = Date()
        importStamps = currentImportStamps()
        watchSearchPaths()
        let search = config.search, previous = apps
        let imports = config.shortcutImports, manual = config.appShortcuts
        Task.detached(priority: .userInitiated) {
            let found = AppIndex.scan(paths: search.paths, maxDepth: search.maxDepth)
            let indexed: [String: String] = found == previous ? [:] : Swift.Dictionary(
                found.map { ($0.path, RunningApps.resolve($0.path)) }, uniquingKeysWith: { first, _ in first })
            let shortcuts = ShortcutImport.suggestions(ShortcutImport.load(paths: imports), manual: manual, apps: found) {
                Bundle(path: $0)?.bundleIdentifier
            }
            await MainActor.run {
                if shortcuts != self.appShortcuts {
                    self.appShortcuts = shortcuts
                    if found == self.apps {
                        if self.panel.isVisible { if self.panel.mode.name == "apps" { self.panel.requery() } } else { self.prewarm() }
                    }
                }
                guard found != self.apps else { return }
                RunningApps.shared.remember(indexed)
                let points = LauncherPanel.iconPoints(self.panel.config)
                let scale = self.panel.backingScaleFactor
                let paths = found.map(\.path)
                let space = self.panel.pixelSpace
                if self.config.appearance.showIcons {
                    Task.detached(priority: .utility) { IconCache.shared.preload(paths, points: points, scale: scale, space: space) }
                }
                self.apps = found
                if self.panel.isVisible { if self.panel.mode.name == "apps" { self.panel.requery() } } else { self.prewarm() }
            }
        }
    }
}
