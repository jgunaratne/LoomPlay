import AVFoundation
import Foundation
import Observation

/// Keeps Plex songs on this device. Transfers run in a system session, so they continue while the
/// phone is locked or the app is suspended.
@MainActor @Observable
final class Downloads {
  struct Item: Codable, Sendable {
    enum State: String, Codable, Sendable { case waiting, ready, failed }
    var song: Song
    var state = State.waiting
    /// Why the last attempt failed. Also set while an automatic retry is waiting.
    var problem: String?
    var attempts: Int?
  }

  nonisolated static let sessionID = "LoomPlay.downloads"
  nonisolated static let folder = URL.applicationSupportDirectory.appending(path: "Downloads")

  private(set) var items: [Song.ID: Item] = [:]
  /// How much of each running transfer has arrived, from 0 to 1. Kept apart from `items` because it
  /// changes constantly and only the progress rings need it.
  private(set) var progress: [Song.ID: Double] = [:]
  var usesCellular = UserDefaults.standard.object(forKey: "downloadOverCellular") as? Bool ?? true
  {
    didSet {
      UserDefaults.standard.set(usesCellular, forKey: "downloadOverCellular")
      if usesCellular != oldValue { restart() }
    }
  }
  /// Keeps streamed songs, using the data that playing them needs anyway.
  var savesWhilePlaying = UserDefaults.standard.object(forKey: "saveWhilePlaying") as? Bool ?? true
  {
    didSet { UserDefaults.standard.set(savesWhilePlaying, forKey: "saveWhilePlaying") }
  }
  /// Automatic saving must never be what fills up the phone.
  var canSaveWhilePlaying: Bool {
    guard savesWhilePlaying else { return false }
    let values = try? URL.applicationSupportDirectory.resourceValues(
      forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return (values?.volumeAvailableCapacityForImportantUsage ?? .max) > 2_000_000_000
  }
  @ObservationIgnored var onChange: () -> Void = {}
  @ObservationIgnored private var session: URLSession?
  @ObservationIgnored private var client: PlexClient?
  @ObservationIgnored private var backgroundCompletion: (() -> Void)?

  /// Songs that can play without a network, in title order.
  var songs: [Song] {
    items.values.filter { $0.state == .ready }.map(\.song)
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }
  var waitingCount: Int { items.values.count { $0.state == .waiting } }
  var failedCount: Int { items.values.count { $0.state == .failed } }

  /// Combined progress of the songs that were chosen for download.
  func fractionDone(of songs: [Song]) -> Double {
    Self.fractionDone(
      songs.compactMap { song in
        items[song.id].map { $0.state == .ready ? 1 : progress[song.id] ?? 0 }
      })
  }

  nonisolated static func fractionDone(_ parts: [Double]) -> Double {
    parts.isEmpty ? 0 : min(1, max(0, parts.reduce(0, +) / Double(parts.count)))
  }

  func file(for song: Song) -> URL? {
    items[song.id]?.state == .ready ? Self.fileURL(for: song) : nil
  }

  nonisolated static func fileURL(for song: Song) -> URL {
    folder.appending(path: "\(fileName(for: song)).\(song.format.rawValue)")
  }

  nonisolated static func coverURL(for song: Song) -> URL {
    folder.appending(path: "\(fileName(for: song)).cover")
  }

  /// Identifiers come from the server, so never let one choose a path.
  nonisolated static func fileName(for song: Song) -> String { safeName(song.id) }

  nonisolated static func safeName(_ text: String) -> String {
    String(text.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
  }

  // MARK: Lifecycle

  /// Restores saved downloads and picks up transfers that ran while the app was closed.
  func open() async {
    guard session == nil else { return }
    var folder = Self.folder
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
    if let data = try? Data(contentsOf: Self.manifest),
      let saved = try? JSONDecoder().decode([Item].self, from: data)
    {
      for var item in saved {
        let path = Self.fileURL(for: item.song).path
        if item.state == .ready && !FileManager.default.fileExists(atPath: path) {
          item.state = .failed
        }
        items[item.song.id] = item
      }
    }
    let (events, continuation) = AsyncStream.makeStream(of: DownloadEvent.self)
    let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
    configuration.httpMaximumConnectionsPerHost = 2
    configuration.sessionSendsLaunchEvents = true
    session = URLSession(
      configuration: configuration, delegate: DownloadReceiver(events: continuation),
      delegateQueue: nil)
    Task { [weak self] in
      for await event in events { await self?.receive(event) }
    }
    onChange()
  }

  /// Uses this server for waiting songs. Passing nil cancels them but keeps finished downloads.
  func use(_ client: PlexClient?) async {
    self.client = client
    guard let session else { return }
    let tasks = await session.allTasks
    if client == nil {
      for task in tasks { task.cancel() }
      items = items.filter { $0.value.state == .ready }
      progress.removeAll()
      save()
      return
    }
    // A transfer keeps the network rule it started with, so replace any that no longer match.
    // Resumed transfers may not report their request. Leave those alone rather than start over.
    let current = tasks.filter {
      ($0.originalRequest?.allowsCellularAccess ?? usesCellular) == usesCellular
    }
    for task in tasks where !current.contains(task) { task.cancel() }
    let running = Set(current.compactMap(\.taskDescription))
    // Earlier versions gave up too easily and kept no reason, so give those songs another chance.
    for item in items.values where item.state == .failed && item.problem == nil {
      items[item.song.id] = Item(song: item.song)
    }
    save()
    for item in items.values where item.state == .waiting && !running.contains(item.song.id) {
      transfer(item.song)
    }
  }

  func finishBackgroundEvents(_ completion: @escaping () -> Void) {
    backgroundCompletion = completion
  }

  // MARK: Actions

  func add(_ songs: [Song]) {
    for song in songs where song.isRemote {
      if let state = items[song.id]?.state, state != .failed { continue }
      items[song.id] = Item(song: song)
      transfer(song)
    }
    save()
  }

  /// Turns a complete streamed file into a download. Takes ownership of the file.
  func keep(_ song: Song, file: URL) async {
    defer { try? FileManager.default.removeItem(at: file) }
    guard await isPlayableAudio(file),
      savesWhilePlaying, items[song.id]?.state != .ready
    else { return }
    let destination = Self.fileURL(for: song)
    try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: destination)
    guard (try? FileManager.default.moveItem(at: file, to: destination)) != nil else { return }
    items[song.id] = Item(song: song, state: .ready)
    progress[song.id] = nil
    let id = song.id
    cancelTransfers { $0 == id }
    save()
    onChange()
    saveCover(for: song)
  }

  /// Songs saved earlier pick up corrected names from the server.
  func updateDetails(from songs: [Song]) {
    var changed = false
    for song in songs {
      guard let saved = items[song.id]?.song, saved != song, saved.format == song.format else {
        continue
      }
      items[song.id]?.song = song
      changed = true
    }
    if changed { save() }
  }

  func retryFailed() {
    add(items.values.filter { $0.state == .failed }.map(\.song))
  }

  func remove(_ songs: [Song]) {
    let removed = Set(songs.map(\.id)).intersection(items.keys)
    guard !removed.isEmpty else { return }
    for id in removed {
      progress[id] = nil
      guard let item = items.removeValue(forKey: id) else { continue }
      try? FileManager.default.removeItem(at: Self.fileURL(for: item.song))
      try? FileManager.default.removeItem(at: Self.coverURL(for: item.song))
    }
    cancelTransfers { removed.contains($0) }
    save()
    onChange()
  }

  func removeAll() { remove(items.values.map(\.song)) }

  func storageUsed() -> Int64 {
    items.values.reduce(0) { total, item in
      let values = try? Self.fileURL(for: item.song).resourceValues(forKeys: [.fileSizeKey])
      return total + Int64(values?.fileSize ?? 0)
    }
  }

  // MARK: Transfers

  private static var manifest: URL { folder.appending(path: "downloads.json") }

  private func save() {
    // A failed write only costs a repeat download; the audio files are separate.
    try? JSONEncoder().encode(Array(items.values)).write(to: Self.manifest, options: .atomic)
  }

  /// The clock starts when a song joins the queue, not when its turn comes, so allow a whole day.
  private static let patience: TimeInterval = 24 * 60 * 60

  private func transfer(_ song: Song, resuming data: Data? = nil, after delay: TimeInterval = 0) {
    // Without a server the song stays waiting until `use` supplies one.
    guard let session, let client, case .plex(let part, _) = song.source else { return }
    guard var request = try? client.server.request(path: part, accept: "*/*") else {
      items[song.id]?.state = .failed
      items[song.id]?.problem = DownloadProblem.unsupportedAddress.message
      return
    }
    request.allowsCellularAccess = usesCellular
    request.timeoutInterval = Self.patience
    let task =
      data.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request)
    if delay > 0 { task.earliestBeginDate = Date(timeIntervalSinceNow: delay) }
    task.taskDescription = song.id
    task.resume()
  }

  private func cancelTransfers(where matches: @escaping @Sendable (Song.ID) -> Bool) {
    guard let session else { return }
    Task {
      for task in await session.allTasks where matches(task.taskDescription ?? "") {
        task.cancel()
      }
    }
  }

  private func restart() {
    guard let session else { return }
    Task {
      for task in await session.allTasks { task.cancel() }
      progress.removeAll()
      for item in items.values where item.state == .waiting { transfer(item.song) }
    }
  }

  private func failed(_ id: Song.ID, _ problem: DownloadProblem, resumeData: Data? = nil) {
    guard let item = items[id], item.state == .waiting else { return }
    let attempts = (item.attempts ?? 0) + 1
    progress[id] = nil
    items[id]?.attempts = attempts
    items[id]?.problem = problem.message
    if problem.isTemporary && attempts < 6 {
      transfer(item.song, resuming: resumeData, after: Double(attempts * attempts) * 5)
    } else {
      items[id]?.state = .failed
    }
    save()
  }

  private func receive(_ event: DownloadEvent) async {
    switch event {
    case .progressed(let id, let fraction):
      if items[id]?.state == .waiting { progress[id] = fraction }
    case .finished(let id, let received, let status):
      defer { try? FileManager.default.removeItem(at: received) }
      guard let song = items[id]?.song, items[id]?.state != .ready else { return }
      // 206 is a complete file too: iOS continued it after the connection dropped.
      if let problem = DownloadProblem(status: status) {
        failed(id, problem)
        return
      }
      let destination = Self.fileURL(for: song)
      try? FileManager.default.removeItem(at: destination)
      do {
        try FileManager.default.moveItem(at: received, to: destination)
      } catch {
        failed(id, .storage(error.localizedDescription))
        return
      }
      // A proxy can answer 200 with a web page. Only keep something that plays.
      let ready = await isPlayableAudio(destination)
      guard items[id] != nil else {
        try? FileManager.default.removeItem(at: destination)
        return
      }
      guard ready else {
        try? FileManager.default.removeItem(at: destination)
        failed(id, .unplayable)
        return
      }
      items[id]?.state = .ready
      items[id]?.problem = nil
      items[id]?.attempts = nil
      progress[id] = nil
      save()
      onChange()
      saveCover(for: song)
    case .failed(let id, let problem, let resumeData):
      failed(id, problem, resumeData: resumeData)
    case .backgroundEventsDelivered:
      backgroundCompletion?()
      backgroundCompletion = nil
    }
  }

  private func saveCover(for song: Song) {
    let client = client
    Task {
      guard let data = try? await Artwork.shared.coverData(for: song, client: client),
        items[song.id] != nil
      else { return }
      try? data.write(to: Self.coverURL(for: song), options: .atomic)
    }
  }
}

enum DownloadProblem: Sendable, Equatable {
  case refused, missing
  case server(Int)
  case network(String, code: Int)
  case storage(String)
  case unplayable
  case unsupportedAddress

  /// Returns nil when the response carries the whole file.
  init?(status: Int) {
    switch status {
    case 200, 206: return nil
    case 401, 403: self = .refused
    case 404, 410: self = .missing
    default: self = .server(status)
    }
  }

  init(_ error: Error) {
    let code = (error as NSError).code
    if (error as NSError).domain == NSURLErrorDomain {
      let isStorage = [
        NSURLErrorCannotCreateFile, NSURLErrorCannotOpenFile, NSURLErrorCannotWriteToFile,
        NSURLErrorCannotCloseFile, NSURLErrorCannotMoveFile,
      ].contains(code)
      self =
        isStorage
        ? .storage(error.localizedDescription) : .network(error.localizedDescription, code: code)
    } else {
      self = .storage(error.localizedDescription)
    }
  }

  /// Trying again later could work without the user changing anything.
  var isTemporary: Bool {
    switch self {
    case .network: return true
    case .server(let status): return status >= 500 || status == 429 || status == 408
    case .refused, .missing, .storage, .unplayable, .unsupportedAddress: return false
    }
  }

  var message: String {
    switch self {
    case .refused:
      return String(
        localized:
          "Plex refused the download. Sign in again, or check that your account can download.")
    case .missing: return String(localized: "Plex can’t find this file. Refresh the library.")
    case .server(let status): return String(localized: "Plex had a problem (HTTP \(status)).")
    case .network(let detail, let code):
      return String(localized: "Connection problem: \(detail) (\(code))")
    case .storage(let detail):
      return String(localized: "Can’t save the file. Check your free space. \(detail)")
    case .unplayable: return String(localized: "Plex sent a file this iPhone can’t play.")
    case .unsupportedAddress: return String(localized: "Plex gave an unusable file address.")
    }
  }
}

private enum DownloadEvent: Sendable {
  case progressed(id: Song.ID, fraction: Double)
  case finished(id: Song.ID, file: URL, status: Int)
  case failed(id: Song.ID, problem: DownloadProblem, resumeData: Data?)
  case backgroundEventsDelivered
}

/// Runs on the session's own queue and forwards results in order.
private final class DownloadReceiver: NSObject, URLSessionDownloadDelegate, Sendable {
  private let events: AsyncStream<DownloadEvent>.Continuation

  init(events: AsyncStream<DownloadEvent>.Continuation) { self.events = events }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    guard let id = downloadTask.taskDescription else { return }
    // The system deletes its file when this method returns.
    let received = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    do {
      try FileManager.default.moveItem(at: location, to: received)
      let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
      events.yield(.finished(id: id, file: received, status: status))
    } catch {
      events.yield(
        .failed(id: id, problem: .storage(error.localizedDescription), resumeData: nil))
    }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    guard let id = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
    let total = Double(totalBytesExpectedToWrite)
    let before = Int(Double(totalBytesWritten - bytesWritten) / total * 100)
    let now = Double(totalBytesWritten) / total
    // This is called for every few kilobytes. Only whole percentages are worth drawing.
    if Int(now * 100) != before { events.yield(.progressed(id: id, fraction: now)) }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let error, (error as? URLError)?.code != .cancelled, let id = task.taskDescription
    else { return }
    events.yield(
      .failed(
        id: id, problem: DownloadProblem(error),
        resumeData: (error as? URLError)?.downloadTaskResumeData))
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    events.yield(.backgroundEventsDelivered)
  }
}
