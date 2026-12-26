import Foundation

/// A project and copies of its media in one file. ProjectFiles.kt describes the format.
enum ProjectFiles {
  private static let mark = Data("FREEEDIT".utf8)
  private static let version = 1
  private static let part = 1 << 20
  private static let maxHeader = 32 << 20
  private static let maxFiles = 1000
  private static let reserve: Int64 = 50_000_000

  static func write(to target: URL, header: String, uris: [String]) throws {
    let files = try uris.map(MediaFiles.existing)
    guard files.reduce(reserve, { $0 + MediaFiles.size($1) }) < MediaHostImpl.freeSpace(),
      FileManager.default.createFile(atPath: target.path, contents: nil)
    else { throw full }
    let output = try FileHandle(forWritingTo: target)
    defer { try? output.close() }
    func number(_ value: Int) throws {
      try output.write(contentsOf: withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) })
    }
    func bytes(_ data: Data) throws {
      try number(data.count)
      try output.write(contentsOf: data)
    }
    do {
      try output.write(contentsOf: mark)
      try number(version)
      try bytes(Data(header.utf8))
      try number(files.count)
      for file in files {
        try bytes(Data(String(file.pathExtension.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(5)).utf8))
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        while try autoreleasepool(invoking: {
          guard let data = try input.read(upToCount: part), !data.isEmpty else { return false }
          try bytes(data)
          return true
        }) {}
        try number(0)
      }
    } catch {
      try? FileManager.default.removeItem(at: target)
      throw full
    }
  }

  /// Copies the files into the app. Nothing is kept if any part is wrong.
  static func read(_ file: URL) throws -> OpenedProject {
    let input = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    var folders: [URL] = []
    var uris: [String] = []
    func exactly(_ count: Int) throws -> Data {
      if count == 0 { return Data() }
      guard let data = try input.read(upToCount: count), data.count == count else { throw damaged }
      return data
    }
    func number() throws -> Int { try exactly(4).reduce(0) { $0 << 8 | Int($1) } }
    func bytes(_ most: Int) throws -> Data {
      let count = try number()
      guard count <= most else { throw damaged }
      return try exactly(count)
    }
    do {
      guard try input.read(upToCount: mark.count) == mark else {
        throw mediaError("unreadable", "This isn’t a FreeEdit project file.")
      }
      guard try number() == version else {
        throw mediaError("unreadable", "This project was saved by a newer version of FreeEdit.")
      }
      let header = String(decoding: try bytes(maxHeader), as: UTF8.self)
      let count = try number()
      guard count <= maxFiles else { throw damaged }
      for _ in 0..<count {
        let type = String(decoding: try bytes(20), as: UTF8.self).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        // Like picked files, each has a folder of its own.
        let id = UUID().uuidString
        let folder = try Folder.media.create().appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        let name = type.isEmpty ? "media" : "media.\(type)"
        let target = folder.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw full }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        while try autoreleasepool(invoking: {
          let data = try bytes(part)
          if data.isEmpty { return false }
          guard MediaHostImpl.freeSpace() > reserve else { throw full }
          try output.write(contentsOf: data)
          return true
        }) {}
        uris.append(Folder.media.uri("\(id)/\(name)"))
      }
      return OpenedProject(header: header, uris: uris)
    } catch {
      folders.forEach { try? FileManager.default.removeItem(at: $0) }
      throw error
    }
  }

  private static let damaged = mediaError("unreadable", "This project file is damaged or incomplete.")
  private static let full = mediaError("storage", "The project could not be saved. Check that there is enough free storage.")
}
