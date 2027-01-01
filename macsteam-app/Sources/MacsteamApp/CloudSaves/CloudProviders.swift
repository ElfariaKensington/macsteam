import AppKit
import CloudRedirectKit

extension CloudSavesViewController {
    func selectProvider(_ value: String) {
        guard value != backend.currentProvider else { return }
        if value == "folder" { chooseFolder(); return }
        run("Changing save location…") { owner in
            try await owner.backend.updateSetting("providerName", value: value)
            owner.resetConnection()
            await owner.loadProviderCredentialsIfNeeded()
            owner.notice("Restart Steam to use the new location. Existing saves stay in their original location.")
        }
    }

    func chooseFolder() {
        guard let window = view.window else { render(); return }
        let panel = NSOpenPanel()
        panel.prompt = "Choose"
        panel.message = "Choose a writable folder for your cloud saves."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .OK, let url = panel.url else { self.render(); return }
            self.run("Checking the sync folder…") { owner in
                try await owner.backend.chooseFolder(url)
                owner.resetConnection()
                owner.notice("Restart Steam to use this folder.")
            }
        }
    }

    func resetConnection() {
        credentialFields.removeAll()
        credentialValues.removeAll()
        credentialOptions.removeAll()
    }

    func loadProviderCredentialsIfNeeded() async {
        let provider = backend.currentProvider
        guard ["gdrive", "onedrive", "r2", "s3"].contains(provider) else {
            resetConnection()
            return
        }
        guard let helper = Bundle.main.resourceURL?.appendingPathComponent("runtime/cloud_redirect_cli"),
              FileManager.default.isExecutableFile(atPath: helper.path) else {
            return
        }
        guard var values = try? await backend.loadCredentials(),
              provider == backend.currentProvider else { return }
        values.removeValue(forKey: "secret_access_key")
        credentialValues = values
        credentialOptions = [:]
    }

    func oauthRow(for kind: String, needsRuntime: Bool) -> SettingRow {
        let ready = backend.bool("providerAuthenticated")
        let account = ready ? "Account saved in Keychain." : "Sign in with your browser."
        let test = button("Test", id: "test", enabled: ready, prominent: !needsRuntime && ready) { owner in
            owner.run("Testing the saved connection…", cancellable: true) {
                try await $0.backend.checkConnection()
                $0.notice("Connected to \(providerName(kind)).")
            }
        }
        let connect = button(ready ? "Disconnect…" : "Sign In…", id: "connect", prominent: !needsRuntime && !ready) { owner in
            if ready {
                owner.confirm("Disconnect \(providerName(kind))?", message: "Remove the saved sign-in for this provider. Files in the cloud will be kept.", action: "Disconnect", destructive: true) {
                    $0.run("Disconnecting…") { try await $0.backend.disconnect() }
                }
            } else {
                owner.run("Waiting for browser sign-in…", cancellable: true) {
                    try await $0.backend.connect()
                    $0.notice("Connected to \(providerName(kind)).")
                }
            }
        }
        let buttons = NSStackView(views: ready ? [connect, test] : [test, connect])
        buttons.spacing = 6
        return SettingRow(title: providerName(kind), subtitle: account, control: buttons)
    }

    func captureCredentials() {
        for (key, field) in credentialFields where key != "secret_access_key" { credentialValues[key] = field.stringValue }
    }

    func objectStorageCard(_ kind: String, needsRuntime: Bool) {
        let r2 = kind == "r2"
        let hasSecret = credentialValues["has_secret"] as? Bool == true
        let ready = backend.bool("providerAuthenticated") || hasSecret
        let test = button("Test", id: "test", enabled: ready, prominent: false) { owner in
            owner.run("Testing the saved connection…", cancellable: true) {
                try await $0.backend.checkConnection()
                $0.notice("Connected to \(providerName(kind)).")
            }
        }
        var fields: [(String, String)] = r2 ? [("account_id", "Account ID")] : []
        fields += [("access_key_id", "Access key ID"), ("secret_access_key", "Secret access key"),
                   ("bucket", "Bucket"), ("key_prefix", "Key prefix"), ("endpoint", "Endpoint")]
        if !r2 { fields += [("region", "Region"), ("ca_cert_path", "CA certificate path")] }
        var rows = fields.map { key, name in
            let secret = key == "secret_access_key"
            let optional = key == "key_prefix" || key == "ca_cert_path" || (r2 && key == "endpoint")
            let placeholder = secret && hasSecret ? "Leave blank to keep saved key" : optional ? "Optional" : "Required"
            let field = textField(secret ? "" : credentialValues[key] as? String ?? "", placeholder: placeholder, id: key, secret: secret)
            credentialFields[key] = field
            return SettingRow(title: name, control: field)
        }
        if !r2 {
            for (key, name, detail) in [
                ("sign_payload", "Sign payloads", nil as String?),
                ("allow_insecure_http", "Allow HTTP", "Unencrypted connections can expose save data."),
                ("allow_insecure_tls", "Allow unverified TLS", "Only use with a trusted private endpoint.")
            ] {
                let value = credentialOptions[key] ?? credentialValues[key] as? Bool ?? false
                credentialOptions[key] = value
                rows.append(toggle(name, detail, id: key, value: value) { $0.credentialOptions[key] = $1 })
            }
        }
        let save = button("Save and Test", id: "saveCredentials", prominent: !needsRuntime) { $0.saveObjectStorage() }
        let actions = NSStackView(views: [test, save])
        actions.spacing = 6
        rows.append(SettingRow(title: "Save credentials in Keychain", control: actions))
        group(providerName(kind), rows)
    }

    private func saveObjectStorage() {
        let keys = backend.currentProvider == "r2"
            ? ["account_id", "access_key_id", "secret_access_key", "bucket", "key_prefix", "endpoint"]
            : ["access_key_id", "secret_access_key", "bucket", "endpoint", "region", "key_prefix",
               "sign_payload", "allow_insecure_http", "allow_insecure_tls", "ca_cert_path"]
        let values: [Any] = keys.map { key -> Any in
            if let flag = credentialOptions[key] { return flag }
            return credentialFields[key]?.stringValue ?? ""
        }
        run("Saving and testing…") { owner in
            try await owner.backend.saveCredentials(values)
            owner.credentialValues["has_secret"] = true
            try await owner.backend.checkConnection()
            owner.notice("Settings saved. Connection verified.")
        }
    }

    func prepareMigration() {
        if ["gdrive", "onedrive", "r2", "s3"].contains(backend.currentProvider) {
            migrationSource = backend.currentProvider
        }
        if migrationSource == migrationDestination { migrationDestination = migrationSource == "gdrive" ? "onedrive" : "gdrive" }
        scannedSource = nil
    }

    func migration() {
        let options = Self.locations.filter { !["local", "folder"].contains($0.0) }
        let ready = migrationSource != migrationDestination
        let scanned = scannedSource == migrationSource && backend.migrationScanned
        group("Providers", [
            SettingRow(title: "From", control: picker(options, selected: migrationSource, id: "from") { owner, value in
                owner.migrationSource = value
                owner.scannedSource = nil
                owner.listOffset = 0
                owner.render()
            }),
            SettingRow(title: "To", control: picker(options, selected: migrationDestination, id: "to") { owner, value in
                owner.migrationDestination = value
                owner.render()
            }),
            SettingRow(title: "Source data", subtitle: ready ? "Connect both providers before copying. All accounts on the source are included." : "Choose different providers.",
                       control: button("Scan", id: "scan", enabled: ready, prominent: !scanned || backend.migrationApps.isEmpty) { owner in
                owner.scannedSource = nil
                owner.run("Scanning cloud data…", cancellable: true) { controller in
                    try await controller.backend.scan(controller.migrationSource)
                    if controller.backend.migrationScanned { controller.scannedSource = controller.migrationSource }
                    controller.notice(controller.backend.migrationStatus)
                }
            })
        ])
        guard scanned, !backend.migrationApps.isEmpty else { return }
        let list = backend.migrationApps
        group("Transfer", [
            SettingRow(title: "\(quantity(list.count, "game"))", subtitle: "After a successful copy, future syncs will use the destination.",
                       control: button("Copy…", id: "copy", enabled: ready, prominent: true) { owner in
                let source = owner.migrationSource, destination = owner.migrationDestination
                owner.confirm("Copy data to \(providerName(destination))?",
                              message: "Copy all saves from \(providerName(source)). The source files will be kept. Close your games before continuing.",
                              action: "Copy") { controller in
                    controller.run("Copying saves…", cancellable: true) {
                        try await $0.backend.migrate(from: source, to: destination)
                        $0.notice($0.backend.migrationStatus)
                        $0.scannedSource = nil
                    }
                }
            })
        ])
        group("Games", paged(list).map { SettingRow(title: title(for: $0), control: label("App \(number($0, "appId"))")) })
        pagination(list.count)
    }
}
