// Recovery actions on the Steam page.
import AppKit

extension SteamViewController {
    func currentBuildLine() -> String {
        switch MacCrab.status() {
        case .supported, .unsupported:
            if let v = MacCrab.detectedVersion() { return "Current Steam Build: \(v)" }
            return "Current Steam Build: unknown"
        case .unknown:
            return "Current Steam Build: unreadable"
        case .steamMissing:
            return ""
        }
    }

    // MARK: - Actions

    @objc func doRepair() {
        let alert = NSAlert()
        alert.messageText = "Reinstall Steam at the latest build?"
        alert.informativeText = "This will remove macSteam and download a clean copy of Steam. "
            + "This can take a few minutes."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Repair")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runRepair()
    }

    private func runRepair() {
        setBusy(true)
        spinner.startAnimation(nil)
        setRepairing("Getting ready to repair Steam")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<Void, Error> = Result {
                try MacCrab.repairToStock(progress: { step in
                    DispatchQueue.main.async { self?.setRepairing(step) }
                })
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.spinner.stopAnimation(nil)
                self.setBusy(false)
                self.refresh()
                switch result {
                case .success:
                    self.setSucceeded()
                case .failure(let error):
                    if error is SteamInstaller.PermissionDenied {
                        presentAppManagementAlert()
                    } else {
                        presentAlert("Couldn't repair", error.localizedDescription, style: .warning)
                    }
                }
            }
        }
    }


    private func setRepairing(_ step: String) {
        presentStatus(step, detail: "", tone: .neutral)
    }

    private func setSucceeded() {
        presentStatus("Steam repaired",
                      detail: "Steam has been restored to an unmodified client. Run Install to patch Steam with macSteam.",
                      tone: .ok)
    }
}
