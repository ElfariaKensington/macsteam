// Shared presentation for the achievement picker, used by the game context
// menu and by the Steam properties-tab URL handler.
import AppKit
import CoreFoundation

@MainActor
enum AchievementPickerPresenter {
    static func present(in editor: GameEditor, store: ConfigStore) {
        let appID = editor.id
        editor.showStatus("Loading achievements…", busy: true)
        editor.loading = Task { @MainActor [weak editor] in
            var definitions: [AchievementDefinition]
            do {
                definitions = try AchievementCatalog.load(appID: appID)
            } catch {
                guard !Task.isCancelled else { return }
                let fetcher = AchievementSchemaFetcher()
                if await fetcher.storeHasAchievements(appID: appID) == false {
                    editor?.showStatus("This game does not have Steam achievements.")
                    return
                }
                guard !Task.isCancelled else { return }
                if await fetcher.ensureSchema(appID: appID),
                   let loaded = try? AchievementCatalog.load(appID: appID) {
                    definitions = loaded
                } else {
                    editor?.showStatus(error.localizedDescription)
                    return
                }
            }

            guard !Task.isCancelled, let editor else { return }
            let current = store.config.achievementSelection(for: appID)
            let earned = AchievementCatalog.earnedIDs(appID: appID, definitions: definitions)
            var selected: Set<String>
            if current?.all == true {
                selected = Set(definitions.map(\.id))
            } else {
                selected = Set(current?.ids ?? []).union(earned)
            }
            selected.formIntersection(Set(definitions.map(\.id)))

            let picker = AchievementPicker(definitions: definitions, selected: selected)
            editor.showPicker(picker) {
                save(picker, definitions: definitions, appID: appID, store: store)
            }
        }
    }

    private static func save(_ picker: AchievementPicker, definitions: [AchievementDefinition],
                             appID: Int, store: ConfigStore) {
        Task { @MainActor in
            let ids = picker.selectedIDs
            let upload = picker.uploadToProfile
            do {
                let earned = AchievementCatalog.earnedIDs(appID: appID, definitions: definitions)
                let chosenSet = Set(ids)
                AchievementSpoofState.clearLocked(appID: appID, ids: chosenSet)
                let removedEarned = earned.subtracting(chosenSet)
                let clearedLocal = removedEarned.isEmpty
                    ? 0
                    : try AchievementCatalog.clearLocalUnlocks(
                        appID: appID, ids: removedEarned, definitions: definitions)
                if clearedLocal > 0 {
                    AchievementSpoofState.recordLocked(appID: appID, ids: removedEarned)
                }
                let current = store.config.achievementSelection(for: appID)
                let configuredIDs = Set(current?.ids ?? [])
                let manual = ids.filter {
                    !earned.contains($0) || current?.all == true || configuredIDs.contains($0)
                }
                if manual.isEmpty {
                    try store.setAchievementAll(appID, enabled: false)
                } else if manual.count == definitions.count && !definitions.isEmpty {
                    try store.setAchievementAll(appID, enabled: true)
                } else {
                    try store.setAchievementIDs(appID, ids: manual)
                }
                CFNotificationCenterPostNotification(
                    CFNotificationCenterGetDarwinNotifyCenter(),
                    CFNotificationName(rawValue: "com.macsteam.achievements.refresh" as CFString),
                    nil, nil, true)

                if upload {
                    if ids.count < definitions.count {
                        let confirm = NSAlert()
                        confirm.messageText = "Sync Steam profile?"
                        confirm.informativeText = "The \(definitions.count - ids.count) achievement"
                            + "\(definitions.count - ids.count == 1 ? "" : "s") you left unselected "
                            + "will also be locked on your Steam profile."
                        confirm.addButton(withTitle: "Upload to Profile")
                        confirm.addButton(withTitle: "Cancel")
                        guard confirm.runModal() == .alertFirstButtonReturn else { return }
                    }
                    let result = await SteamAchievementUploader.upload(
                        appID: appID, ids: ids, allIDs: definitions.map(\.id))
                    NSApp.activate(ignoringOtherApps: true)
                    let profileAlert = NSAlert()
                    profileAlert.messageText = "Steam profile"
                    profileAlert.informativeText = result.message
                    profileAlert.alertStyle = result.ok ? .informational : .warning
                    profileAlert.runModal()
                }
            } catch {
                let failure = NSAlert()
                failure.messageText = "Couldn’t save achievement settings"
                failure.informativeText = error.localizedDescription
                failure.alertStyle = .warning
                failure.runModal()
            }
        }
    }
}
