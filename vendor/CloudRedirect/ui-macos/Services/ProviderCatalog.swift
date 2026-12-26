import Foundation

public let providers: [(String, String)] = [("local", "Local Storage"), ("folder", "Custom Folder"), ("gdrive", "Google Drive"), ("onedrive", "OneDrive"), ("r2", "Cloudflare R2"), ("s3", "S3 Compatible")]
public func providerName(_ key: String) -> String { providers.first { $0.0 == key }?.1 ?? key }
func number(_ item: [String: Any], _ key: String) -> Int { (item[key] as? NSNumber)?.intValue ?? Int(item[key] as? String ?? "") ?? 0 }
func string(_ item: [String: Any], _ key: String) -> String { item[key] as? String ?? "" }
