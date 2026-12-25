import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Apple's own pickers. The app sees only what is picked, so it needs no permission.
@MainActor
final class MediaPickers: NSObject {
  /// As many as Android allows at a time.
  private static let limit = 20
  private var picked: (([PHPickerResult]) -> Void)?
  private var opened: (([URL]) -> Void)?

  static var top: UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap(\.windows)
    var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
    while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
    return top
  }

  func pick(_ kind: PickKind, multiple: Bool) async throws -> [PickedFile] {
    guard let top = MediaPickers.top, picked == nil, opened == nil else {
      throw mediaError("picker", "The file picker could not open. Please try again.")
    }
    if kind == .video { return try await videos(from: top, multiple: multiple) }
    let types: [UTType] =
      kind == .audio ? [.audio] : [UTType(filenameExtension: "srt"), .plainText].compactMap { $0 }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.allowsMultipleSelection = multiple
    picker.delegate = self
    let urls = await withCheckedContinuation { done in
      opened = { done.resume(returning: $0) }
      top.present(picker, animated: true)
    }
    return try await Task.detached(priority: .userInitiated) {
      var files: [PickedFile] = []
      do {
        for url in urls { files.append(try MediaPickers.keep(url, name: url.lastPathComponent)) }
        return files
      } catch {
        for file in files { MediaHostImpl.delete(file.uri) }
        throw error
      }
    }.value
  }

  private func videos(from top: UIViewController, multiple: Bool) async throws -> [PickedFile] {
    var settings = PHPickerConfiguration()
    settings.filter = .videos
    settings.selection = .ordered
    settings.selectionLimit = multiple ? MediaPickers.limit : 1
    // The original file, not a converted copy.
    settings.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: settings)
    picker.delegate = self
    picker.presentationController?.delegate = self
    let results = await withCheckedContinuation { done in
      picked = { done.resume(returning: $0) }
      top.present(picker, animated: true)
    }
    var files: [PickedFile] = []
    do {
      for result in results { files.append(try await MediaPickers.copy(result.itemProvider)) }
    } catch {
      for file in files { MediaHostImpl.delete(file.uri) }
      throw error
    }
    return files
  }

  private static func copy(_ provider: NSItemProvider) async throws -> PickedFile {
    try await withCheckedThrowingContinuation { done in
      provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
        // The file is gone once this returns.
        guard let url else {
          return done.resume(
            throwing: mediaError(
              "unreadable", "This video could not be loaded. If it is in iCloud, check your connection."))
        }
        let name = provider.suggestedName.map { "\($0).\(url.pathExtension)" } ?? url.lastPathComponent
        done.resume(with: Result { try keep(url, name: name) })
      }
    }
  }

  /// Gives the app a copy of its own, so projects keep working.
  nonisolated static func keep(_ url: URL, name: String) throws -> PickedFile {
    let id = UUID().uuidString
    let safe = name.replacingOccurrences(of: "/", with: "-")
    let folder = try Folder.media.create().appendingPathComponent(id, isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let target = folder.appendingPathComponent(safe)
      do {
        try FileManager.default.moveItem(at: url, to: target)
      } catch {
        let size = MediaFiles.size(url)
        let reserve: Int64 = 50_000_000
        guard MediaHostImpl.freeSpace() >= reserve,
          size <= MediaHostImpl.freeSpace() - reserve else {
          throw mediaError("storage", "Not enough storage to import this file.")
        }
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
          throw mediaError("storage", "Could not create media copy.")
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var copied: Int64 = 0
        var checked: Int64 = 0
        while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
          if copied == 0 || copied - checked >= 16 * 1024 * 1024 {
            guard MediaHostImpl.freeSpace() >= reserve + Int64(data.count) else {
              throw mediaError("storage", "Not enough storage to import this file.")
            }
            checked = copied
          }
          try output.write(contentsOf: data)
          copied += Int64(data.count)
        }
        guard copied == size else { throw mediaError("storage", "Media copy was incomplete.") }
      }
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw mediaError("storage", "This file could not be copied. Check that your phone has free storage.")
    }
    return PickedFile(uri: Folder.media.uri("\(id)/\(safe)"), name: safe)
  }
}

extension MediaPickers: PHPickerViewControllerDelegate, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private func finish(_ results: [PHPickerResult]) {
    let done = picked
    picked = nil
    done?(results)
  }

  private func finish(_ urls: [URL]) {
    let done = opened
    opened = nil
    done?(urls)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    finish(results)
  }

  func presentationControllerDidDismiss(_ controller: UIPresentationController) { finish([PHPickerResult]()) }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls) }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([URL]()) }
}
