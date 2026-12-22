import CryptoKit
import Darwin
import Flutter
import UIKit
import UniformTypeIdentifiers

// 前台和 Workmanager 的引擎共用串行队列，不持有另一个引擎的通道。
final class MangaExternalStorage: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  static let shared = MangaExternalStorage()
  private let worker = DispatchQueue(label: "superxd.manga-storage", qos: .userInitiated)
  private var picker: UIDocumentPickerViewController?
  private var reply: FlutterResult?

  func register(messenger: FlutterBinaryMessenger, foreground: Bool) {
    FlutterMethodChannel(name: "superxd/manga_storage", binaryMessenger: messenger).setMethodCallHandler { call, result in
      if call.method == "pickExternalDirectory" {
        guard foreground, self.reply == nil, let presenter = UIApplication.shared.topViewController,
              presenter.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              !presenter.isBeingDismissed, !presenter.isBeingPresented else {
          result(FlutterError(code: "BUSY", message: "请从前台选择目录", details: nil))
          return
        }
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        controller.delegate = self
        self.picker = controller
        self.reply = result
        presenter.present(controller, animated: true)
        controller.presentationController?.delegate = self
        return
      }
      if call.method == "clearExternalDirectory", let picker = self.picker {
        self.documentPickerWasCancelled(picker)
        picker.dismiss(animated: true)
      }
      self.run(result) { try MangaDirectory().handle(call.method, call.arguments as? [String: Any] ?? [:]) }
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
    let callback = reply
    reply = nil
    callback?(nil)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard controller === picker, let callback = reply else { return }
    guard let root = urls.first else { return documentPickerWasCancelled(controller) }
    picker = nil
    reply = nil
    run(callback) { try MangaDirectory().bind(root) }
  }

  private func run(_ result: @escaping FlutterResult, _ action: @escaping () throws -> Any?) {
    worker.async {
      do {
        let value = try action()
        DispatchQueue.main.async { result(value) }
      } catch MangaDirectory.Failure.conflict {
        let failure = FlutterError(code: "STORAGE_CONFLICT", message: "外部目录已有同名文件", details: nil)
        DispatchQueue.main.async { result(failure) }
      } catch MangaDirectory.Failure.notPublished {
        let failure = FlutterError(code: "STORAGE_NOT_PUBLISHED", message: "外部目录未写入", details: nil)
        DispatchQueue.main.async { result(failure) }
      } catch MangaDirectory.Failure.unconfirmed {
        let failure = FlutterError(code: "STORAGE_UNCONFIRMED", message: "请检查外部目录是否有额外副本", details: nil)
        DispatchQueue.main.async { result(failure) }
      } catch {
        let failure = FlutterError(code: "MANGA_STORAGE", message: "外部目录操作失败，请检查授权和文件", details: nil)
        DispatchQueue.main.async { result(failure) }
      }
    }
  }
}

private struct MangaDirectory {
  private struct Binding: Codable {
    let displayPath: String
    let bindingId: String
    let bookmark: Data? // JSONEncoder 以 Base64 编码。无书签时只认本应用的 Documents/Manga。
  }

  enum Failure: Error { case invalid, conflict, notPublished, unconfirmed }
  private let files = FileManager.default
  private let roots = ["local", "downloads", "autobackup"]
  private let maxBytes = 2 << 30
  private let maxDepth = 16
  private let maxEntries = 10_000

  private func system(_ kind: FileManager.SearchPathDirectory) throws -> URL {
    try files.url(for: kind, in: .userDomainMask, appropriateFor: nil, create: true)
  }

  private func support() throws -> URL {
    try directory(system(.applicationSupportDirectory), ["toolbox", "manga"])
  }

  private func location(_ binding: Binding?, available: Bool = true) -> [String: Any] {
    var value: [String: Any] = [
      "mode": binding == nil && available ? "private" : "external",
      "displayPath": binding?.displayPath ?? (available ? "" : "外部目录"),
      "available": available, "supportsCustomPicker": true, "supportsAppDocumentsShortcut": true
    ]
    if let binding { value["bindingId"] = binding.bindingId }
    if !available { value["error"] = "目录授权已失效，请重新选择" }
    return value
  }

  private func digest(_ string: String) -> String {
    SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private func readBinding(_ config: URL) throws -> Binding? {
    guard let info = try inspect(config) else { return nil }
    guard !info.folder, info.bytes >= 0, info.bytes <= 1 << 20 else { throw Failure.invalid }
    let binding = try JSONDecoder().decode(Binding.self, from: Data(contentsOf: config))
    guard binding.bindingId.count == 64, !binding.displayPath.isEmpty else { throw Failure.invalid }
    return binding
  }

  func bind(_ selection: URL?) throws -> [String: Any] {
    let root: URL
    if let selection {
      root = selection
    } else {
      root = try directory(system(.documentDirectory), ["Manga"])
    }
    return try access(root, scoped: selection != nil, write: true) { folder in
      let bookmark = try selection?.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      for name in roots { _ = try directory(folder, [name]) }
      let binding = Binding(
        displayPath: selection?.lastPathComponent ?? "我的 iPhone › SuperXD › Manga",
        bindingId: digest(selection.map { canonical($0.standardizedFileURL.path) } ?? "Documents/Manga"),
        bookmark: bookmark
      )
      // 确保整个目录可用后再切换。取消或初始化失败时原书签仍有效。
      let config = try support().appendingPathComponent("external_storage.json")
      try JSONEncoder().encode(binding).write(to: config, options: .atomic)
      return location(binding)
    }
  }

  private func access<T>(_ binding: Binding, write: Bool, item: [String] = [], _ body: (URL) throws -> T) throws -> T {
    let root: URL
    if let bookmark = binding.bookmark {
      var stale = false
      root = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
      guard !stale else { throw Failure.invalid }
    } else {
      // 仅在用户主动绑定时创建目录，避免将被移走的目录误判成空书库。
      guard binding.bindingId == digest("Documents/Manga") else { throw Failure.invalid }
      root = try system(.documentDirectory).appendingPathComponent("Manga", isDirectory: true)
    }
    return try access(root, scoped: binding.bookmark != nil, write: write, item: item, body)
  }

  private func access<T>(_ root: URL, scoped: Bool, write: Bool, item: [String] = [],
                         _ body: (URL) throws -> T) throws -> T {
    guard root.isFileURL, !scoped || root.startAccessingSecurityScopedResource() else { throw Failure.invalid }
    defer { if scoped { root.stopAccessingSecurityScopedResource() } }
    guard try inspect(root)?.folder == true,
          canonical(root.path) == canonical(root.resolvingSymlinksInPath().path) else { throw Failure.invalid }
    // 仅协调根目录并不能触发云端子文件下载，也无法排斥另一个进程对该文件的写入。
    let target: URL
    if item.isEmpty {
      target = root
    } else if let (url, _) = try resolve(root, item) {
      target = url
    } else {
      guard write else { throw Failure.invalid }
      target = root
    }
    let coordinator = NSFileCoordinator(filePresenter: nil)
    var failure: NSError?
    var result: Result<T, Error>?
    func perform(_ url: URL) throws -> T {
      guard canonical(url.path) == canonical(target.path), try inspect(root)?.folder == true,
            files.isReadableFile(atPath: root.path), files.isWritableFile(atPath: root.path) else {
        throw Failure.invalid
      }
      return try body(item.isEmpty ? url : root)
    }
    if write {
      coordinator.coordinate(writingItemAt: target, options: target == root ? [] : .forDeleting, error: &failure) { url in
        result = Result { try perform(url) }
      }
    } else {
      coordinator.coordinate(readingItemAt: target, options: [], error: &failure) { url in
        result = Result { try perform(url) }
      }
    }
    // 协调器的错误不能掩盖改名失败后已核定的发布结果。
    guard let result else { throw Failure.invalid }
    let value = try result.get()
    guard failure == nil else { throw Failure.invalid }
    return value
  }

  func handle(_ method: String, _ args: [String: Any]) throws -> Any? {
    // 书签解析、文件协调和暂存都可能先失败。只有发起独占改名后才可能丢失发布回执。
    var publicationStarted = false
    do {
      return try perform(method, args) { publicationStarted = true }
    } catch Failure.conflict {
      throw Failure.conflict
    } catch {
      if !publicationStarted && (method == "writeFile" || method == "writeDirectory") {
        throw Failure.notPublished
      }
      throw error
    }
  }

  private func perform(_ method: String, _ args: [String: Any], beginPublication: @escaping () -> Void) throws -> Any? {
    if method == "bindAppPublicDirectory" { return try bind(nil) }
    let config = try support().appendingPathComponent("external_storage.json")
    if method == "clearExternalDirectory" {
      // 书签只在每次访问期间生效，解绑只移除应用支持目录里的配置。
      if let info = try inspect(config) {
        guard !info.folder else { throw Failure.invalid }
        try files.removeItem(at: config)
      }
      return nil
    }
    if method == "currentLocation" {
      var current: Binding?
      do {
        current = try readBinding(config)
        guard let current else { return location(nil) }
        return try access(current, write: false) { _ in location(current) }
      } catch {
        return location(current, available: false)
      }
    }
    guard let path = args["relativePath"] as? [String], let first = path.first,
          roots.contains(first), path.count <= maxDepth, path.allSatisfy(valid),
          let binding = try readBinding(config) else { throw Failure.invalid }
    let write = ["writeFile", "writeDirectory", "deleteEntry"].contains(method)
    if write && path.count < 2 { throw Failure.invalid }
    if method == "deleteEntry" {
      guard first == "downloads" || first == "autobackup" else { throw Failure.invalid }
    }
    let item = method == "copyToCache" || method == "deleteEntry" ? path : []
    return try access(binding, write: write, item: item) { root -> Any? in
      switch method {
      case "exists":
        return try resolve(root, path) != nil
      case "statEntry":
        guard let (_, info) = try resolve(root, path) else { return nil }
        return info.entry(path)
      case "listEntries", "measureBytes":
        let measure = method == "measureBytes"
        let depth = measure ? maxDepth : (args["maxDepth"] as? Int ?? 3)
        guard (1...maxDepth).contains(depth) else { throw Failure.invalid }
        var entries = [[String: Any]]()
        var bytes = 0
        if let (folder, info) = try resolve(root, path) {
          guard info.folder else { throw Failure.invalid }
          try walk(folder, depth: depth) { _, parts, item in
            if measure {
              guard item.bytes >= 0 else { throw Failure.invalid }
              bytes += item.bytes
            } else {
              entries.append(item.entry(path + parts))
            }
          }
        }
        if measure { return bytes }
        return entries
      case "copyToCache":
        guard let (url, info) = try resolve(root, path), !info.folder else { throw Failure.invalid }
        return try materialize(url, info, path, binding.bindingId, args)
      case "writeFile", "writeDirectory":
        guard let source = args["sourcePath"] as? String, let name = path.last else { throw Failure.invalid }
        let isFolder = method == "writeDirectory"
        let origin = try privateSource(source, root: first, folder: isFolder)
        let parent = try directory(root, Array(path.dropLast()))
        let target = parent.appendingPathComponent(name, isDirectory: isFolder)
        try publish(origin, to: target, folder: isFolder, beginPublication: beginPublication)
        return nil
      case "deleteEntry":
        guard let (target, info) = try resolve(root, path) else { return nil }
        if info.folder {
          guard first == "downloads" else { throw Failure.invalid }
          try walk(target, depth: maxDepth, strict: true) { _, _, _ in }
        }
        try files.removeItem(at: target)
        if first == "downloads" {
          var parent = target.deletingLastPathComponent()
          // rmdir 只移除空目录，遇到其它章节或到达 downloads 根就停。
          for _ in path.dropFirst().dropLast() {
            if rmdir(parent.path) != 0 { break }
            parent.deleteLastPathComponent()
          }
        }
        return nil
      default:
        return FlutterMethodNotImplemented
      }
    }
  }

  private func valid(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.unicodeScalars.contains {
      $0.value == 0x2F || $0.value == 0x5C || $0.value < 32 || (127...159).contains($0.value)
    }
  }

  private struct Info: Equatable {
    let device: dev_t
    let inode: ino_t
    let folder: Bool
    let bytes: Int
    let modifiedMs: Int

    func entry(_ path: [String]) -> [String: Any] {
      ["relativePath": path, "name": path.last ?? "", "isDirectory": folder,
       "size": bytes, "modifiedMs": modifiedMs]
    }
  }

  // lstat 必须对目录本身操作，不能把末尾斜线传入而跟随符号链接。
  private func inspect(_ url: URL, skipLinks: Bool = false) throws -> Info? {
    var path = url.path
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    var item = stat()
    guard lstat(path, &item) == 0 else {
      if errno == ENOENT { return nil }
      throw Failure.invalid
    }
    let type = item.st_mode & mode_t(S_IFMT)
    if type == mode_t(S_IFLNK) && skipLinks { return nil }
    guard type == mode_t(S_IFDIR) || type == mode_t(S_IFREG) else { throw Failure.invalid }
    let time = item.st_mtimespec
    return Info(device: item.st_dev, inode: item.st_ino, folder: type == mode_t(S_IFDIR),
                bytes: type == mode_t(S_IFREG) ? max(-1, Int(item.st_size)) : 0,
                modifiedMs: time.tv_sec * 1000 + time.tv_nsec / 1_000_000)
  }

  private func directory(_ root: URL, _ names: [String]) throws -> URL {
    var folder = root
    for name in names {
      folder.appendPathComponent(name, isDirectory: true)
      if try inspect(folder) == nil {
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
      }
      guard try inspect(folder)?.folder == true else { throw Failure.invalid }
    }
    return folder
  }

  private func resolve(_ root: URL, _ path: [String]) throws -> (URL, Info)? {
    var current = root
    for (index, name) in path.enumerated() {
      current.appendPathComponent(name, isDirectory: false)
      guard let info = try inspect(current) else { return nil }
      if index == path.count - 1 { return (current, info) }
      guard info.folder else { throw Failure.invalid }
    }
    throw Failure.invalid
  }

  private func walk(_ root: URL, depth: Int, strict: Bool = false,
                    _ visit: (URL, [String], Info) throws -> Void) throws {
    var remaining = maxEntries
    func children(_ folder: URL, parts: [String]) throws {
      var failed = false
      guard let entries = files.enumerator(
        at: folder, includingPropertiesForKeys: [], options: [.skipsSubdirectoryDescendants],
        errorHandler: { _, _ in
          failed = true
          return false
        }
      ) else { throw Failure.invalid }
      for case let url as URL in entries {
        guard remaining > 0, parts.count < depth else { throw Failure.invalid }
        remaining -= 1
        let name = url.lastPathComponent
        guard valid(name), let info = try inspect(url, skipLinks: !strict) else {
          if strict { throw Failure.invalid }
          continue
        }
        let child = parts + [name]
        try visit(url, child, info)
        if info.folder && (child.count < depth || strict) { try children(url, parts: child) }
      }
      if failed { throw Failure.invalid }
    }
    try children(root, parts: [])
  }

  // 仅接受系统的 /var 与 /private/var 别名，不接收可变的父路径。
  private func canonical(_ path: String) -> String {
    var plain = path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    while plain.count > 1 && plain.hasSuffix("/") { plain.removeLast() }
    return plain
  }

  private func privateSource(_ source: String, root: String, folder: Bool) throws -> URL {
    let base = try support()
    let cache = try system(.cachesDirectory)
    let path = canonical(source)
    // 发布只认私有暂存、已验过的离线章与备份。绝不把数据库、插件或其它工具的文件交给外部目录。
    for parent in [base, cache] {
      let prefix = canonical(parent.path) + "/"
      guard path.hasPrefix(prefix) else { continue }
      let parts = String(path.dropFirst(prefix.count)).components(separatedBy: "/")
      guard parts.count >= 2, parts.allSatisfy(valid), let first = parts.first,
            let name = parts.last else { throw Failure.invalid }
      switch root {
      case "local":
        guard parent == base, first == "local_import" else { throw Failure.invalid }
      case "downloads":
        guard parent == base, first == "offline" || first == "staging" else { throw Failure.invalid }
      case "autobackup":
        guard !folder, parts.count == 2, name.hasSuffix(".tachibk"),
              (parent == base && first == "autobackup") || first.hasPrefix("manga_temp_") else { throw Failure.invalid }
      default:
        throw Failure.invalid
      }
      guard let (origin, info) = try resolve(parent, parts), info.folder == folder else { throw Failure.invalid }
      return origin
    }
    throw Failure.invalid
  }

  private func materialize(_ source: URL, _ info: Info, _ path: [String], _ id: String,
                           _ args: [String: Any]) throws -> String {
    let cache = try directory(system(.cachesDirectory), ["manga_ext_cache"])
    guard let requested = args["cachePath"] as? String,
          canonical((requested as NSString).deletingLastPathComponent) == canonical(cache.path),
          (0...maxBytes).contains(info.bytes) else { throw Failure.invalid }
    if let size = args["expectedSize"] as? Int, size != info.bytes { throw Failure.invalid }
    if let modified = args["expectedModifiedMs"] as? Int, modified != info.modifiedMs { throw Failure.invalid }
    let ext = source.pathExtension
    let suffix = ext.range(of: "^[A-Za-z0-9]{1,10}$", options: .regularExpression) == nil ? "" : "." + ext
    // 轮转前必须读取真实备份重新验散列，避免按缓存误删用户在同一位置换过的文件。
    let key = path.first == "autobackup" ? UUID().uuidString
      : "\(id):\(path.joined(separator: "/")):\(info.bytes):\(info.modifiedMs)"
    let target = cache.appendingPathComponent(digest(key) + suffix, isDirectory: false)
    if let cached = try inspect(target) {
      guard !cached.folder else { throw Failure.invalid }
      if cached.bytes == info.bytes { return target.path }
      try files.removeItem(at: target)
    }
    try publish(source, to: target, folder: false)
    return target.path
  }

  private func publish(_ source: URL, to target: URL, folder: Bool, beginPublication: (() -> Void)? = nil) throws {
    guard try inspect(target) == nil else {
      if beginPublication != nil { throw Failure.conflict }
      throw Failure.invalid
    }
    let temp = target.deletingLastPathComponent().appendingPathComponent(".superxd-\(UUID().uuidString)", isDirectory: folder)
    if folder {
      try files.createDirectory(at: temp, withIntermediateDirectories: false)
    } else {
      try copy(source, to: temp)
    }
    let staged: Info
    do {
      if folder {
        try walk(source, depth: maxDepth, strict: true) { url, parts, info in
          var out = temp
          for name in parts { out.appendPathComponent(name, isDirectory: false) }
          if info.folder {
            try files.createDirectory(at: out, withIntermediateDirectories: false)
          } else {
            try copy(url, to: out)
          }
        }
      }
      guard let beginPublication else {
        try files.moveItem(at: temp, to: target)
        return
      }
      // 判空后文件管理器仍可能抢先发布。同目录独占改名，绝不覆盖同名原件。
      guard let original = try inspect(temp), original.folder == folder else { throw Failure.invalid }
      staged = original
      beginPublication()
    } catch {
      try? files.removeItem(at: temp)
      throw error
    }
    if Darwin.renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
    let conflict = errno == EEXIST
    // 即使明确重名，暂存也可能留下完整的未加密副本。只回收原位同一项，失败时保留提醒。
    do {
      if !conflict {
        guard try inspect(target) == nil else { throw Failure.unconfirmed }
      }
      guard try inspect(temp) == staged else { throw Failure.unconfirmed }
      try files.removeItem(at: temp)
    } catch {
      throw Failure.unconfirmed
    }
    if conflict { throw Failure.conflict }
    throw Failure.notPublished
  }

  private func copy(_ source: URL, to target: URL) throws {
    guard let info = try inspect(source), !info.folder, (0...maxBytes).contains(info.bytes) else { throw Failure.invalid }
    let read = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW)
    guard read >= 0 else { throw Failure.invalid }
    let input = FileHandle(fileDescriptor: read, closeOnDealloc: true)
    defer { try? input.close() }
    let write = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard write >= 0 else { throw Failure.invalid }
    let output = FileHandle(fileDescriptor: write, closeOnDealloc: true)
    do {
      var remaining = info.bytes
      while remaining > 0 {
        try autoreleasepool {
          guard let data = try input.read(upToCount: min(remaining, 64 * 1024)), !data.isEmpty else {
            throw Failure.invalid
          }
          try output.write(contentsOf: data)
          remaining -= data.count
        }
      }
      try output.close()
      guard try inspect(source) == info else { throw Failure.invalid }
    } catch {
      try? output.close()
      try? files.removeItem(at: target)
      throw error
    }
  }
}
