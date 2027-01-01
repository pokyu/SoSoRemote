// Built once per build Mac by setup-personal-signing.sh. No key export command.
// The login keychain owns the signing material. Only the public certificate is
// placed on disk. This is for private builds, never for Developer ID distribution.
import CryptoKit
import Foundation
import Security

let bundleID = "dev.pokyu.sosoremote.internet"
let home = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/SoSoRemoteSigning")
let pin = home.appendingPathComponent("personal.der")
let signer = home.appendingPathComponent("rcodesign")
let signerHash = "6c4623db45f1d89af439a2ce42fd65798ef56aaaa3e4ced48879be05f750aacb"
let keyQuery: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: bundleID + ".personal-code-signing.v1",
    kSecAttrAccount as String: "SoSoRemote Personal Signing"
]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    bytes.map { String(format:"%02x", $0) }.joined()
}

// Secret-bearing input and output are pipes. Never include them in arguments,
// inherited configuration, build logs, the source tree or the product.
@discardableResult
func run(_ tool: String, _ arguments: [String], input: Data? = nil) throws -> Data {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: tool)
    task.arguments = arguments
    task.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "HOME":FileManager.default.homeDirectoryForCurrentUser.path]
    let output = Pipe(), pipe = Pipe()
    task.standardOutput = output
    task.standardError = FileHandle.nullDevice
    task.standardInput = pipe
    try task.run()
    if let input { try pipe.fileHandleForWriting.write(contentsOf:input) }
    try pipe.fileHandleForWriting.close()
    let result = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
        fail("\(URL(fileURLWithPath:tool).lastPathComponent) 未完成，停止签名。")
    }
    return result
}

func createIdentity(_ work: URL) throws {
    guard !FileManager.default.fileExists(atPath:pin.path),
          SecItemCopyMatching(keyQuery as CFDictionary,nil) == errSecItemNotFound else {
        fail("已有自用签名或钥匙串不可用。不会创建或替换密钥。")
    }
    let config = work.appendingPathComponent("request.cnf")
    try """
    [req]
    prompt=no
    distinguished_name=dn
    x509_extensions=ext
    [dn]
    CN=SoSoRemote Personal Signing
    [ext]
    basicConstraints=critical,CA:FALSE
    keyUsage=critical,digitalSignature
    extendedKeyUsage=critical,codeSigning
    subjectKeyIdentifier=hash
    """.write(to:config,atomically:true,encoding:.utf8)
    let cert = work.appendingPathComponent("certificate.pem")
    let key = try run("/usr/bin/openssl",["req","-config",config.path,"-x509","-newkey","rsa:3072",
        "-nodes","-days","3650","-sha256","-keyout","/dev/stdout","-out",cert.path])
    let publicPart = try Data(contentsOf:cert)
    guard key.range(of:Data("PRIVATE KEY".utf8)) != nil, !publicPart.isEmpty else { fail("未生成签名身份。") }
    let der = try run("/usr/bin/openssl",["x509","-outform","der"],input:publicPart)
    guard SecCertificateCreateWithData(nil,der as CFData) != nil else { fail("签名证书无效。") }
    var add = keyQuery
    add[kSecAttrLabel as String] = "SoSoRemote 个人版代码签名"
    add[kSecValueData as String] = publicPart + key
    guard SecItemAdd(add as CFDictionary,nil) == errSecSuccess else { fail("未能写入登录钥匙串。") }
    try der.write(to:pin,options:.withoutOverwriting)
    print("已在本机创建 SoSoRemote 的个人签名。请保留钥匙串项目和签名目录。")
}

private func signingMaterial() -> Data {
    var lookup = keyQuery
    lookup[kSecReturnData as String] = true
    var found: CFTypeRef?
    guard SecItemCopyMatching(lookup as CFDictionary,&found) == errSecSuccess, let material = found as? Data
    else { fail("无法读取原签名。请检查登录钥匙串，不要重新生成。") }
    return material
}

func restorePublicCertificate() throws {
    guard !FileManager.default.fileExists(atPath:pin.path) else { fail("公有证书已存在，未覆盖。") }
    let der = try run("/usr/bin/openssl",["x509","-outform","der"],input:signingMaterial())
    guard SecCertificateCreateWithData(nil,der as CFData) != nil else { fail("无法恢复公有证书。") }
    try der.write(to:pin,options:.withoutOverwriting)
    print("已从原有身份恢复公有证书。未更换密钥。")
}

func sign(_ app: URL, _ work: URL) throws {
    guard app.lastPathComponent == "SoSoRemote Internet.app",
          let info = Bundle(url:app)?.infoDictionary,
          info["CFBundleIdentifier"] as? String == bundleID,
          info["CFBundleExecutable"] as? String == "OpenScreens",
          info["SoSoRemoteDirectoryURL"] as? String == "https://remote.sosobase.com" else {
        fail("当前签名仅用于 SoSoRemote Internet 安装包。")
    }
    let certificate = try Data(contentsOf:pin)
    let material = signingMaterial()
    guard try run("/usr/bin/openssl",["x509","-outform","der"],input:material) == certificate
    else { fail("自用签名缺失、过期或与原证书不一致。不会改用临时签名。") }
    try run("/usr/bin/openssl",["x509","-inform","der","-noout","-checkend","0"],input:certificate)
    // Apple's code requirement language specifies a leaf certificate by SHA-1.
    // Compare the full DER above and verify both architectures after signing.
    let leaf = hex(Insecure.SHA1.hash(data:certificate))
    let requirement = "identifier \"\(bundleID)\" and certificate leaf = H\"\(leaf)\""
    let rules = work.appendingPathComponent("requirements")
    try run("/usr/bin/csreq",["-r","="+requirement,"-b",rules.path])
    try run(signer.path,["sign","--config-file","/dev/null","--shallow","--exclude","**","--timestamp-url","none",
        "--code-requirements-file",rules.path,"--pem-file","/dev/stdin",app.path],input:material)
    try run("/usr/bin/codesign",["--verify","--deep","--strict","--all-architectures","-R="+requirement,app.path])
    print("SoSoRemote 自用签名验证通过。证书 SHA-256 \(hex(SHA256.hash(data:certificate)))")
}

func main() throws {
    umask(0o077)
    guard hex(SHA256.hash(data:try Data(contentsOf:signer))) == signerHash else {
        fail("签名工具与已核对的版本不符，已中止。")
    }
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:work,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:work) }
    let args = CommandLine.arguments
    if args.count == 2 && args[1] == "initialize" { try createIdentity(work) }
    else if args.count == 2 && args[1] == "restore-certificate" { try restorePublicCertificate() }
    else if args.count == 3 && args[1] == "sign" { try sign(URL(fileURLWithPath:args[2]),work) }
    else { fail("用法：personal-signing initialize | restore-certificate | sign <SoSoRemote Internet.app>") }
}

do { try main() } catch { fail("未能完成自用签名。请检查签名目录、登录钥匙串和应用文件。") }
