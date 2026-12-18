import Foundation

/// Claude Code's own advisory locks, so a switch never interleaves with Claude Code renewing its
/// login or rewriting `~/.claude.json`.
///
/// Claude Code uses the npm `proper-lockfile` package: a lock is a **directory** (creating it is
/// the mutex), the holder touches its modification date every 5 s, and a lock whose date is older
/// than the stale limit is taken over. Renewal takes `~/.claude/.oauth_refresh.lock`, then the
/// legacy `~/.claude.lock` (stale after 60 s); writes to `~/.claude.json` take
/// `~/.claude.json.lock` (stale after 10 s). Claude Code retries a held credential lock a few
/// times with 1–2 s pauses, so holding it briefly is cooperative.
struct LockSpec: Equatable {
    let path: URL
    let staleAfter: TimeInterval
}

enum LockError: Error, Equatable {
    case timedOut(String)
}

final class HeldLocks {
    private var paths: [URL]
    private var toucher: DispatchSourceTimer?

    fileprivate init(paths: [URL]) {
        self.paths = paths
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 3, repeating: 3)
        timer.setEventHandler { [paths] in
            // Keep them fresh, as Claude Code does, so nobody judges them stale while held.
            for path in paths { utimes(path.path, nil) }
        }
        timer.resume()
        toucher = timer
    }

    func release() {
        toucher?.cancel()
        toucher = nil
        // Reverse order of acquisition.
        for path in paths.reversed() { rmdir(path.path) }
        paths = []
    }

    deinit { release() }
}

enum ClaudeLocks {
    static func credentialLocks(home: URL) -> [LockSpec] {
        [LockSpec(path: home.appendingPathComponent(".claude/.oauth_refresh.lock"), staleAfter: 60),
         LockSpec(path: home.appendingPathComponent(".claude.lock"), staleAfter: 60)]
    }

    static func configLock(home: URL) -> LockSpec {
        LockSpec(path: home.appendingPathComponent(".claude.json.lock"), staleAfter: 10)
    }

    /// Credential locks, then the config lock: the order a switch must use.
    static func switchLocks(home: URL) -> [LockSpec] {
        credentialLocks(home: home) + [configLock(home: home)]
    }

    /// Takes every lock in order, waiting up to `timeout` for each. On failure, releases those
    /// already taken and throws. Blocks: call it off the main thread.
    static func acquire(_ specs: [LockSpec], timeout: TimeInterval = 9, now: () -> Date = Date.init) throws -> HeldLocks {
        var taken: [URL] = []
        for spec in specs {
            do {
                try acquireOne(spec, timeout: timeout, now: now)
                taken.append(spec.path)
            } catch {
                for path in taken.reversed() { rmdir(path.path) }
                throw error
            }
        }
        return HeldLocks(paths: taken)
    }

    private static func acquireOne(_ spec: LockSpec, timeout: TimeInterval, now: () -> Date) throws {
        let deadline = now().addingTimeInterval(timeout)
        while true {
            if mkdir(spec.path.path, 0o755) == 0 { return }
            guard errno == EEXIST else {
                // The parent folder may not exist yet (Claude Code never ran): nothing to lock against.
                if errno == ENOENT { return }
                throw LockError.timedOut(spec.path.path)
            }
            if let modified = (try? FileManager.default.attributesOfItem(atPath: spec.path.path))?[.modificationDate] as? Date,
               now().timeIntervalSince(modified) > spec.staleAfter {
                // Its holder is gone: take it over.
                rmdir(spec.path.path)
                continue
            }
            if now() >= deadline { throw LockError.timedOut(spec.path.path) }
            usleep(UInt32.random(in: 100_000...300_000))
        }
    }
}
