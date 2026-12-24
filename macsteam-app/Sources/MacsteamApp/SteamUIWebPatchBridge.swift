// Runtime CDP bridge for Steam UI web patches (Shared Library rows, What's New, Cloud errors).
// Runs in SharedJSContext so Steam updates to steamui/ bundles, bundlers, or CSS hashes never break it.
import Foundation

@MainActor
final class SteamUIWebPatchBridge {
    private struct Snapshot: Equatable {
        let hideWhatsNew: Bool
        let hideCloudErrors: Bool
    }

    private var targetID: String?
    private var lastApplied: Snapshot?

    func sync(targetID: String, endpoint: URL, session: URLSession) async {
        let cfg = (try? String(contentsOf: Paths.configFile, encoding: .utf8))
            .map(MacsteamConfig.parse) ?? MacsteamConfig()
        let current = Snapshot(hideWhatsNew: cfg.hideWhatsNew, hideCloudErrors: cfg.hideCloudErrors)
        if self.targetID == targetID && self.lastApplied == current {
            return
        }

        guard let script = Self.loadBundledScript() else { return }
        let expression = Self.syncExpression(script: script,
                                             hideWhatsNew: current.hideWhatsNew,
                                             hideCloudErrors: current.hideCloudErrors)
        if await SharedContextAchievementBridge.evaluateStatus(expression: expression,
                                                               endpoint: endpoint,
                                                               session: session) == "installed" {
            self.targetID = targetID
            self.lastApplied = current
        }
    }

    static func syncExpression(script: String, hideWhatsNew: Bool, hideCloudErrors: Bool) -> String {
        let whatsNew = hideWhatsNew ? "true" : "false"
        let cloudErrors = hideCloudErrors ? "true" : "false"
        return """
        (() => {
          if (!window.__macsteamWebPatches || window.__macsteamWebPatches.__version !== 1) {
        \(script)
          }
          const result = window.__macsteamWebPatches.configure({
            hideWhatsNew: \(whatsNew),
            hideCloudErrors: \(cloudErrors),
          });
          return result && result.status ? String(result.status) : "pending";
        })()
        """
    }

    static func loadBundledScript() -> String? {
        guard let url = bundledScriptURL() else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func bundledScriptURL() -> URL? {
        if let bundleDir = Bundle.main.resourceURL?.appendingPathComponent("MacsteamApp_MacsteamApp.bundle"),
           let bundle = Bundle(url: bundleDir),
           let url = bundle.url(forResource: "steamui-patches", withExtension: "js") {
            return url
        }
        let flat = Bundle.main.resourceURL?
            .appendingPathComponent("MacsteamApp_MacsteamApp.bundle/steamui-patches.js")
        if let flat, FileManager.default.fileExists(atPath: flat.path) { return flat }
        if let file = Bundle.main.url(forResource: "steamui-patches", withExtension: "js") { return file }
        #if SWIFT_PACKAGE
        return Bundle.module.url(forResource: "steamui-patches", withExtension: "js")
        #else
        return nil
        #endif
    }
}
