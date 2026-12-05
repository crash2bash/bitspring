import CryptoKit
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
precondition(args.count == 3, "Expected public key file, update archive, and signature")
let publicKey = try String(contentsOfFile: args[0], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: publicKey)!)
let archive = try Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe)
precondition(key.isValidSignature(Data(base64Encoded: args[2])!, for: archive), "Invalid Sparkle archive signature")
print("Verified the Sparkle EdDSA archive signature")
