import Foundation
import CryptoKit

let args = CommandLine.arguments
let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: args[2])!)
guard let signature = Data(base64Encoded: args[3]), key.isValidSignature(signature, for: data) else {
    fatalError("Update signature does not match the packaged public key")
}
