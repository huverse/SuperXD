import Flutter
import UIKit
import UniformTypeIdentifiers

final class MangaFilePicker: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  private let worker = DispatchQueue(label: "superxd.manga-files", qos: .userInitiated)
  private var picker: UIDocumentPickerViewController?
  private var reply: FlutterResult?
  private var directory = false
  private var firstPick = true

  func register(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "superxd/manga_files", binaryMessenger: messenger).setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "pickFiles" || call.method == "pickDirectory" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard self.reply == nil, let presenter = UIApplication.shared.topViewController,
            presenter.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
            !presenter.isBeingDismissed, !presenter.isBeingPresented else {
        result(FlutterError(code: "BUSY", message: "请从前台选择文件", details: nil))
        return
      }
      self.directory = call.method == "pickDirectory"
      let controller = self.directory
        ? UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        : UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
      let arguments = call.arguments as? [String: Any]
      controller.allowsMultipleSelection = !self.directory && (arguments?["multiple"] as? Bool) == true
      controller.delegate = self
      self.picker = controller
      self.reply = result
      presenter.present(controller, animated: true)
      controller.presentationController?.delegate = self
    }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if let picker, presentationController.presentedViewController === picker {
      documentPickerWasCancelled(picker)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard controller === picker else { return }
    picker = nil
    finish(directory ? nil : [[String: String]]())
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard controller === picker else { return }
    guard !urls.isEmpty else { return documentPickerWasCancelled(controller) }
    picker = nil
    // 拷贝完成前保留 reply，避免第二次选择覆盖本轮回调。
    let folder = directory
    let sweep = firstPick
    firstPick = false
    worker.async {
      do {
        let payload = try MangaPickSession().copy(urls, directory: folder, sweep: sweep)
        DispatchQueue.main.async { self.finish(payload) }
      } catch {
        DispatchQueue.main.async {
          self.finish(FlutterError(code: "PICK_FAILED", message: "文件读取失败", details: nil))
        }
      }
    }
  }

  private func finish(_ value: Any?) {
    let callback = reply
    reply = nil
    callback?(value)
  }
}

// 每次选择独占一个缓存目录。完成后交给 Dart 在导入、取消或失败时回收。
private final class MangaPickSession {
  private enum Failure: Error { case invalid }
  private static let maxFiles = 5000
  private static let maxDepth = 3
  private static let maxEntries = maxFiles * (maxDepth + 1)
  private static let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
  private static let allowed: Set<String> = [
    "cbz", "zip", "cbr", "rar", "cb7", "7z", "cbt", "tar", "epub",
    "jpg", "jpeg", "png", "webp", "avif", "jp2", "j2k", "jxl"
  ]
  private let files = FileManager.default
  private var remaining = 2 << 30
  private var count = 0
  private var visited = 0

  func copy(_ urls: [URL], directory: Bool, sweep: Bool) throws -> Any {
    // asCopy 的系统临时副本另行回收，绝不删除用户授权的原目录。
    defer {
      if !directory {
        let temp = files.temporaryDirectory.resolvingSymlinksInPath().path + "/"
        for url in urls where url.isFileURL && url.resolvingSymlinksInPath().path.hasPrefix(temp) {
          if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            try? files.removeItem(at: url)
          }
        }
      }
    }
    let cache = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let base = cache.appendingPathComponent("manga_pick", isDirectory: true)
    if !files.fileExists(atPath: base.path) {
      try files.createDirectory(at: base, withIntermediateDirectories: false)
    }
    let info = try base.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard info.isDirectory == true, info.isSymbolicLink == false,
          base.resolvingSymlinksInPath().path == cache.resolvingSymlinksInPath().appendingPathComponent("manga_pick").path
    else { throw Failure.invalid }
    // AppDelegate 在进程内只创建一次选择器，只清理上次异常退出留下的会话。
    if sweep, let orphans = try? files.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
      for orphan in orphans where UUID(uuidString: orphan.lastPathComponent) != nil {
        try? files.removeItem(at: orphan)
      }
    }
    let root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    do {
      guard urls.count <= Self.maxFiles, urls.allSatisfy({ $0.isFileURL }) else { throw Failure.invalid }
      if directory {
        guard urls.count == 1, let source = urls.first else { throw Failure.invalid }
        let folder = try copyFolder(source, into: root)
        return ["path": folder.path, "name": folder.lastPathComponent, "root": root.path, "fileCount": count] as [String: Any]
      }
      var picks: [[String: String]] = []
      for source in urls {
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.invalid }
        let target = try destination(source, in: root)
        try copyFile(source, to: target)
        picks.append(["path": target.path, "name": target.lastPathComponent, "root": root.path])
      }
      return picks
    } catch {
      try? files.removeItem(at: root)
      throw error
    }
  }

  private func copyFolder(_ source: URL, into root: URL) throws -> URL {
    let scoped = source.startAccessingSecurityScopedResource()
    defer { if scoped { source.stopAccessingSecurityScopedResource() } }
    let folder = try destination(source, in: root)
    var failure: NSError?
    var copied: Result<Void, Error>?
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &failure) { url in
      copied = Result { try self.copyTree(url, to: folder, depth: 0) }
    }
    guard failure == nil, let copied else { throw Failure.invalid }
    try copied.get()
    return folder
  }

  private func copyTree(_ source: URL, to target: URL, depth: Int) throws {
    let info = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard info.isDirectory == true, info.isSymbolicLink != true else { throw Failure.invalid }
    try files.createDirectory(at: target, withIntermediateDirectories: false)
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .isHiddenKey]
    var failed = false
    guard let entries = files.enumerator(
      at: source, includingPropertiesForKeys: Array(keys),
      options: [.skipsSubdirectoryDescendants],
      errorHandler: { _, _ in
        failed = true
        return false
      }
    ) else { throw Failure.invalid }
    for case let entry as URL in entries {
      // 连空目录、隐藏文件和不支持的格式也计入整棵目录树的遍历上限。
      guard visited < Self.maxEntries else { throw Failure.invalid }
      visited += 1
      let values = try entry.resourceValues(forKeys: keys)
      let name = entry.lastPathComponent.lowercased()
      guard !name.hasPrefix("."), values.isHidden != true, values.isSymbolicLink != true else { continue }
      if values.isDirectory == true {
        if depth < Self.maxDepth { try copyTree(entry, to: destination(entry, in: target), depth: depth + 1) }
      } else if values.isRegularFile == true,
                Self.allowed.contains(entry.pathExtension.lowercased()) || (name.hasPrefix("cover.") && !entry.pathExtension.isEmpty) ||
                name == "comicinfo.xml" || name == "details.json" {
        try copyFile(entry, to: destination(entry, in: target))
      }
    }
    if failed { throw Failure.invalid }
  }

  private func destination(_ source: URL, in folder: URL) throws -> URL {
    let name = source.lastPathComponent.components(separatedBy: Self.forbidden).joined()
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !name.hasPrefix(".") else { throw Failure.invalid }
    var url = folder.appendingPathComponent(name)
    let ext = (name as NSString).pathExtension
    let suffix = ext.isEmpty ? "" : "." + ext
    let stem = name.dropLast(suffix.count)
    var index = 2
    while files.fileExists(atPath: url.path) {
      url = folder.appendingPathComponent("\(stem) (\(index))\(suffix)")
      index += 1
    }
    return url
  }

  private func copyFile(_ source: URL, to target: URL) throws {
    guard count < Self.maxFiles, files.createFile(atPath: target.path, contents: nil) else { throw Failure.invalid }
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    let output = try FileHandle(forWritingTo: target)
    do {
      // 及时释放 Foundation 桥接产生的临时对象，避免累积到整次选择结束。
      var more = true
      while more {
        try autoreleasepool {
          guard let data = try input.read(upToCount: 64 * 1024), !data.isEmpty else {
            more = false
            return
          }
          guard data.count <= remaining else { throw Failure.invalid }
          remaining -= data.count
          try output.write(contentsOf: data)
        }
      }
      try output.close()
      count += 1
    } catch {
      try? output.close()
      throw error
    }
  }
}
