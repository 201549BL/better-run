import Foundation
import Darwin

func protectedDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try protectFile(url, directory: true)
    var url = url
    var values = URLResourceValues(); values.isExcludedFromBackup = true
    try url.setResourceValues(values)
}

func protectFile(_ url: URL, directory: Bool = false) throws {
    var attributes: [FileAttributeKey: Any] = [.posixPermissions: directory ? 0o700 : 0o600]
    #if os(iOS)
    attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
    #endif
    try FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
}

func durableWrite(_ bytes: Data, to url: URL) throws {
    guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw BackendIssue.storage }
    try protectFile(url)
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    try file.write(contentsOf: bytes)
    try file.synchronize()
}

func synchronizeDirectory(_ url: URL) throws {
    let fd = open(url.path, O_RDONLY)
    guard fd >= 0 else { throw BackendIssue.storage }
    defer { close(fd) }
    guard fsync(fd) == 0 else { throw BackendIssue.storage }
}
