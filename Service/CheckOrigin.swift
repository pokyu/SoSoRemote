import Foundation
import Network
import CryptoKit

@main struct OriginTest {
    static func main() async throws {
        setbuf(stdout,nil)
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
        guard let (port,cert) = LocalRelayOrigin.configuration(root:root),
              let line = readLine(), let json = line.data(using:.utf8),
              let args = try JSONSerialization.jsonObject(with:json) as? [String:String],
              let token = args["token"], let id = args["id"],
              Data(SHA256.hash(data:cert)).base64EncodedString() == args["fingerprint"]
        else { throw URLError(.badServerResponse) }
        do {
            let unexpected = try await LocalRelayOrigin.connect(port:port,certificate:Data())
            unexpected.cancel()
            fatalError("wrong certificate accepted")
        } catch {}
        let connection = try await LocalRelayOrigin.connect(port:port,certificate:cert)
        defer { connection.cancel() }
        let stream = RelayStream(connection)
        let req = ["GET /v1/relay HTTP/1.1","Host: localhost","Connection: Upgrade","Upgrade: sosoremote-v1",
            "Authorization: Bearer " + token,"X-Relay-ID: " + id,"",""].joined(separator:"\r\n")
        try await stream.write(Data(req.utf8))
        try await stream.upgrade()
        try await stream.write(Data("origin".utf8))
        var result = Data()
        while result.count < 6 { result.append(try await stream.read()) }
        precondition(result == Data("return".utf8))
        print("Origin TLS, certificate rejection and mixed transport passed")
    }
}
