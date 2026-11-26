import Foundation
import CoreServices

// All stream and monitor state belongs to one serial queue.
final class SessionWatcher {
    private let queue = DispatchQueue(label: "dragon.session-changes", qos: .utility)
    private let root: URL
    private var monitor: SessionMonitor
    private var stream: FSEventStreamRef?
    private var host: Date?
    private var generation = 0
    private var openFiles = [URL: DispatchSourceFileSystemObject]()
    private var pending = Set<URL>()
    private var flush: DispatchWorkItem?
    private var reviewExpiry: DispatchWorkItem?
    private var scheduledDeadline: Date?
    private var previousStatus = ""
    var deliver: ((Activity, Int) -> Void)?

    init(root: URL) {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        monitor = SessionMonitor(root: self.root)
    }

    func configure(host: Date?, generation: Int) {
        queue.async {
            self.stopStream()
            self.reviewExpiry?.cancel()
            self.reviewExpiry = nil
            self.scheduledDeadline = nil
            self.flush?.cancel()
            self.flush = nil
            self.pending.removeAll()
            for source in self.openFiles.values { source.cancel() }
            self.openFiles.removeAll()
            self.host = host
            self.generation = generation
            self.previousStatus = ""
            self.monitor = SessionMonitor(root: self.root)
            if host != nil { self.watch() }
            self.update(nil)
        }
    }

    private func update(_ changed: Set<URL>?) {
        let activity = monitor.poll(host: host, changed: changed)
        followOpenWriters()
        publish(activity)
    }

    private func publish(_ activity: Activity) {
        var a = activity
        if scheduledDeadline != a.reviewDeadline {
            reviewExpiry?.cancel()
            reviewExpiry = nil
            scheduledDeadline = a.reviewDeadline
            if let deadline = a.reviewDeadline {
                let epoch = generation
                let expiry = DispatchWorkItem { [weak self] in
                    guard let self, self.generation == epoch, self.scheduledDeadline == deadline else { return }
                    self.scheduledDeadline = nil
                    self.reviewExpiry = nil
                    self.publish(self.monitor.currentActivity())
                }
                reviewExpiry = expiry
                queue.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: expiry)
            }
        }
        if host != nil && stream == nil { a.status = "会话监听未连接" }
        guard a.status != previousStatus || a.began || a.ending != nil else { return }
        previousStatus = a.status
        let epoch = generation
        DispatchQueue.main.async { [weak self] in self?.deliver?(a, epoch) }
    }

    // Codex can hold a rollout open throughout a turn. Directory events may arrive
    // only after close; vnode notifications also see appends through that live descriptor.
    private func followOpenWriters() {
        let watched = monitor.filesToWatch
        for url in Set(openFiles.keys).subtracting(watched) {
            openFiles.removeValue(forKey: url)?.cancel()
        }
        for url in watched.subtracting(openFiles.keys) {
            let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write,.extend,.delete,.rename,.revoke], queue: queue)
            source.setEventHandler { [weak self] in
                guard let self, let current = self.openFiles[url], current.handle == UInt(fd) else { return }
                if !current.data.intersection([.delete,.rename,.revoke]).isEmpty {
                    self.openFiles.removeValue(forKey: url)?.cancel()
                }
                self.enqueue([url])
            }
            source.setCancelHandler { close(fd) }
            openFiles[url] = source
            source.resume()
        }
    }

    private func enqueue(_ urls: Set<URL>) {
        pending.formUnion(urls)
        guard flush == nil else { return }
        let epoch = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == epoch else { return }
            let paths = self.pending
            self.pending.removeAll()
            self.flush = nil
            if !paths.isEmpty { self.update(paths) }
        }
        flush = work
        queue.asyncAfter(deadline: .now() + .milliseconds(200), execute: work)
    }

    private func stopStream() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    private func watch() {
        var folder = root
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { stream, info, count, paths, flags, _ in
            guard let info else { return }
            let owner = Unmanaged<SessionWatcher>.fromOpaque(info).takeUnretainedValue()
            guard owner.stream == stream else { return }
            let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var changed = Set<URL>()
            var reconcile = false
            var reattach = false
            for i in 0..<count {
                let path = URL(fileURLWithPath: String(cString: names[i])).standardizedFileURL.path
                let flag = Int(flags[i])
                if flag & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagEventIdsWrapped) != 0 { reconcile = true }
                if flag & kFSEventStreamEventFlagRootChanged != 0 || path == owner.root.path || owner.root.path.hasPrefix(path + "/") { reattach = true; continue }
                guard path.hasPrefix(owner.root.path + "/") else { continue }
                if flag & kFSEventStreamEventFlagItemIsDir != 0 { reconcile = true }
                else if path.hasSuffix(".jsonl") { changed.insert(URL(fileURLWithPath: path)) }
            }
            if reattach {
                owner.stopStream()
                owner.watch()
            }
            if reconcile || reattach { owner.update(nil) }
            else if !changed.isEmpty { owner.enqueue(changed) }
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        stream = FSEventStreamCreate(nil, callback, &ctx, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.35, FSEventStreamCreateFlags(flags))
        if let s = stream {
            FSEventStreamSetDispatchQueue(s, queue)
            if !FSEventStreamStart(s) { FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
        }
    }
}
