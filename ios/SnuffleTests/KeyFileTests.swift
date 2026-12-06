import CryptoKit
import SnuffleKit
import XCTest
@testable import Snuffle

/// Key files picked or opened from Files and AirDrop, and the QR code link an agent on the computer shows.
final class KeyFileTests: XCTestCase {
    private func write(_ text: String, name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testReadsTheKeyAndTheKeyIdFromApplesFileName() throws {
        let pem = P256.Signing.PrivateKey().pemRepresentation
        let file = try XCTUnwrap(KeyFile(url: write(pem, name: "AuthKey_ABC123DEFG.p8")))
        XCTAssertEqual(file.keyId, "ABC123DEFG")
        XCTAssertEqual(file.pem, pem)
        // An individual key needs nothing else.
        XCTAssertTrue(try AppStoreConnectToken(issuerId: "", keyId: file.keyId ?? "", privateKeyPEM: file.pem).isIndividual)
    }

    func testARenamedKeyStillReadsWithoutAKeyId() throws {
        let file = try XCTUnwrap(KeyFile(url: write(P256.Signing.PrivateKey().pemRepresentation, name: "my-key.p8")))
        XCTAssertNil(file.keyId)
    }

    func testRejectsFilesThatAreNotKeys() throws {
        XCTAssertNil(KeyFile(url: try write("hello", name: "AuthKey_ABC123DEFG.p8")))
    }

    /// What `AgentKeyPrompt`'s script puts in the QR code: the base64 between the PEM lines, percent-encoded.
    private func link(_ pem: String, encode: Bool = true) -> URL {
        let body = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        let p8 = encode ? body.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! : body
        return URL(string: "snuffle://asc-key?id=ABC123DEFG&p8=\(p8)")!
    }

    func testTheAgentsLinkCarriesAWorkingKey() throws {
        let key = P256.Signing.PrivateKey()
        for url in [link(key.pemRepresentation), link(key.pemRepresentation, encode: false)] {
            let file = try XCTUnwrap(KeyFile(opened: url))
            XCTAssertTrue(file.fromLink)
            XCTAssertEqual(file.keyId, "ABC123DEFG")
            XCTAssertEqual(try P256.Signing.PrivateKey(pemRepresentation: file.pem).rawRepresentation, key.rawRepresentation)
            XCTAssertTrue(try AppStoreConnectToken(issuerId: "", keyId: "ABC123DEFG", privateKeyPEM: file.pem).isIndividual)
        }
    }

    func testRejectsOtherLinks() {
        XCTAssertNil(KeyFile(opened: URL(string: "snuffle://asc-key?id=ABC123DEFG")!))
        XCTAssertNil(KeyFile(opened: URL(string: "snuffle://asc-key?p8=MIGT")!))
        XCTAssertNil(KeyFile(opened: URL(string: "snuffle://other?id=ABC123DEFG&p8=MIGT")!))
        XCTAssertNil(KeyFile(opened: URL(string: "https://snuffle.ai/asc-key?id=ABC123DEFG&p8=MIGT")!))
    }
}
