import Foundation
import Security

enum ProviderCredentials {
    static func helper(installed: URL, bundled: URL) -> URL {
        FileManager.default.isExecutableFile(atPath: installed.path) ? installed : bundled
    }

    // Match only this provider's credential path; preserve other provider accounts.
    static func disconnect(path: String) -> OSStatus {
        guard !path.isEmpty else { return errSecParam }
        guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("runtime/cloud_redirect_credentials") else {
            return errSecUnimplemented
        }
        let helper = helper(installed: URL(fileURLWithPath: "/Applications/Steam.app/Contents/MacOS/cloud_redirect_credentials"),
                            bundled: bundled)
        let capability = Process()
        capability.executableURL = helper
        capability.arguments = ["supports-delete"]
        do { try capability.run(); capability.waitUntilExit() } catch { return errSecUnimplemented }
        guard capability.terminationStatus == 0 else { return errSecUnimplemented }
        let process = Process()
        process.executableURL = helper
        process.arguments = ["delete", path, "--interactive"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? errSecSuccess : errSecAuthFailed
        } catch {
            return errSecUnimplemented
        }
    }
}
