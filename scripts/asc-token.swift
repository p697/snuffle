// Sign a short-lived App Store Connect token. Both pipes are private to the polling process.
import CryptoKit
import Foundation

func encode(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

let input = try JSONDecoder().decode([String:String].self, from: FileHandle.standardInput.readDataToEndOfFile())
let key = try P256.Signing.PrivateKey(pemRepresentation: input["pem"]!)
let header = ["alg": "ES256", "kid": input["key"]!, "typ": "JWT"]
let now = Int(Date().timeIntervalSince1970)
var claims: [String:Any] = ["iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"]
if let issuer = input["issuer"] { claims["iss"] = issuer } else { claims["sub"] = "user" }
let body = try [header, claims].map { try encode(JSONSerialization.data(withJSONObject: $0)) }.joined(separator: ".")
print(try body + "." + encode(key.signature(for: Data(body.utf8)).rawRepresentation))
