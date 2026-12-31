import Foundation

/// What a person said about a control that has no words on it.
///
/// A third-party tab bar, a toolbar strip, the floating "jump to newest" arrow
/// in a chat: the accessibility tree reports them as a Button with an empty
/// label, an empty identifier and no value. Reading is not weak there, it is
/// blind — `page_signature` skips those nodes outright (ident and label both
/// empty => `continue`), `find_element` has nothing to match on, and OCR has no
/// glyph to read. The one thing the tree does still say is where the control
/// is.
///
/// So the answer is one line of human knowledge: somebody looks at the
/// screenshot once, says what the button does, and that note is filed against
/// the screen it was seen on — bundle id, page signature, and the control's
/// rectangle as a FRACTION of the screen rather than in points, because the
/// same layout has to survive a different device size and a rebuilt view.
///
/// Deliberately not a tapper. A hit answers "this is the jump-to-newest arrow,
/// at 179,716"; the caller still decides whether to tap it. Auto-tapping a
/// remembered position is how one wrong note becomes one wrong action every
/// time that page opens, and a library that acts on its own cannot be trusted
/// with a corner of the screen it was never shown.
///
/// Persisted in the runner's UserDefaults beside app_cache: a few hundred small
/// dictionaries at most, so a flat plist costs nothing to load and needs no
/// directory, file handle, or write-failure path of its own.
final class IconMemory {

    static let shared = IconMemory()

    private static let defaultsKey = "zhangduo.iconMemory.v1"
    /// A page has a handful of these and an app a few dozen. Past the cap the
    /// least recently written note goes first, so a hoarded library cannot grow
    /// without bound and notes for screens that no longer exist age out on
    /// their own.
    private static let maxPerBundle = 120
    private static let maxTotal = 600

    private let lock = NSLock()
    /// Keyed by note id. The page+position identity lives in the "bucket" field
    /// instead, so re-annotating the same button rewrites one note rather than
    /// depending on a composite key that a signature change would orphan.
    private var entries: [String: [String: Any]]

    private init() {
        var byId: [String: [String: Any]] = [:]
        if let stored = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) {
            for (key, value) in stored {
                guard var e = value as? [String: Any] else { continue }
                if (e["id"] as? String)?.isEmpty ?? true { e["id"] = key }
                byId[key] = e
            }
        }
        entries = byId
    }

    // MARK: - Writing

    /// File one note.
    ///
    /// `id` rewrites an existing note in place (that is how a label gets
    /// corrected). Without an id the note is filed under page + position, so
    /// annotating the same button twice on the same screen updates one entry
    /// instead of piling up a second one that says nearly the same thing.
    @discardableResult
    func upsert(bundle: String, sig: String, type: String,
                x: Double, y: Double, w: Double, h: Double,
                screenW: Double, screenH: Double,
                label: String, note: String?, id: String?) -> [String: Any] {
        let cw = max(screenW, 1), ch = max(screenH, 1)
        // Quarter-percent grid: two reads of the same button land within a
        // point of each other, and exact float equality would file them twice.
        let qx = Int(((x / cw) * 400).rounded())
        let qy = Int(((y / ch) * 400).rounded())
        let bucket = "\(bundle)|\(sig)|\(qx),\(qy)"
        let now = Date().timeIntervalSince1970

        lock.lock()
        var key: String
        if let wanted = id, !wanted.isEmpty, entries[wanted] != nil {
            key = wanted
        } else if let existing = entries.first(where: { ($0.value["bucket"] as? String) == bucket })?.key {
            key = existing
        } else {
            key = Self.newId()
        }
        var e = entries[key] ?? ["id": key, "created_at": now, "hits": 0]
        e["bundle"] = bundle
        e["sig"] = sig
        e["bucket"] = bucket
        e["type"] = type
        // Points are kept for display only; every comparison uses the fractions
        // below, so a note taken on one screen size still lands on another.
        e["x"] = (x * 100).rounded() / 100
        e["y"] = (y * 100).rounded() / 100
        e["w"] = (w * 100).rounded() / 100
        e["h"] = (h * 100).rounded() / 100
        e["rx"] = (x / cw * 10000).rounded() / 10000
        e["ry"] = (y / ch * 10000).rounded() / 10000
        e["rw"] = (w / cw * 10000).rounded() / 10000
        e["rh"] = (h / ch * 10000).rounded() / 10000
        e["screen_w"] = (cw * 10).rounded() / 10
        e["screen_h"] = (ch * 10).rounded() / 10
        e["label"] = String(label.prefix(120))
        if let note = note, !note.isEmpty { e["note"] = String(note.prefix(200)) }
        e["updated_at"] = now
        entries[key] = e
        pruneLocked(bundle: bundle)
        UserDefaults.standard.set(entries, forKey: Self.defaultsKey)
        lock.unlock()
        return e
    }

    /// Drop one note by id, or every note on `bundle` whose label contains
    /// `label`. Returns what was removed, so the caller can say what it lost
    /// instead of guessing.
    func delete(id: String?, bundle: String?, label: String?) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        var removed: [[String: Any]] = []
        if let id = id, !id.isEmpty, let e = entries[id] {
            entries.removeValue(forKey: id)
            removed.append(e)
        } else if let needle = label?.lowercased(), !needle.isEmpty {
            var keep: [String: [String: Any]] = [:]
            for (k, e) in entries {
                let inBundle = bundle == nil || (e["bundle"] as? String) == bundle
                let hit = ((e["label"] as? String) ?? "").lowercased().contains(needle)
                if inBundle && hit { removed.append(e) } else { keep[k] = e }
            }
            entries = keep
        }
        if !removed.isEmpty { UserDefaults.standard.set(entries, forKey: Self.defaultsKey) }
        return removed
    }

    /// Wipe one app's notes, or the whole library when `bundle` is nil.
    func clear(bundle: String?) -> Int {
        lock.lock(); defer { lock.unlock() }
        var n = 0
        if let b = bundle, !b.isEmpty {
            let keep = entries.filter { ($0.value["bundle"] as? String) != b }
            n = entries.count - keep.count
            entries = keep
        } else {
            n = entries.count
            entries = [:]
        }
        if n > 0 { UserDefaults.standard.set(entries, forKey: Self.defaultsKey) }
        return n
    }

    /// Count a hit, so a note that keeps proving useful is visible as such and
    /// one that never matches can be found and dropped.
    func touch(id: String) {
        guard !id.isEmpty else { return }
        lock.lock()
        guard var e = entries[id] else { lock.unlock(); return }
        e["hits"] = ((e["hits"] as? Int) ?? 0) + 1
        e["last_hit"] = Date().timeIntervalSince1970
        entries[id] = e
        UserDefaults.standard.set(entries, forKey: Self.defaultsKey)
        lock.unlock()
    }

    // MARK: - Reading

    /// Every note filed for one app — the pool page_signature matches against.
    func all(bundle: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return entries.values.filter { ($0["bundle"] as? String) == bundle }
    }

    func list(bundle: String?, limit: Int) -> (total: Int, rows: [[String: Any]]) {
        lock.lock(); defer { lock.unlock() }
        let pool: [[String: Any]] = bundle.map { b in
            entries.values.filter { ($0["bundle"] as? String) == b }
        } ?? Array(entries.values)
        let sorted = pool.sorted { a, b in
            let at = (a["updated_at"] as? Double) ?? 0
            let bt = (b["updated_at"] as? Double) ?? 0
            if at != bt { return at > bt }
            return ((a["id"] as? String) ?? "") < ((b["id"] as? String) ?? "")
        }
        return (pool.count, Array(sorted.prefix(max(limit, 1))))
    }

    func count(bundle: String?) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard let b = bundle, !b.isEmpty else { return entries.count }
        return entries.values.filter { ($0["bundle"] as? String) == b }.count
    }

    // MARK: - Internals

    private func pruneLocked(bundle: String) {
        let mine = entries.filter { ($0.value["bundle"] as? String) == bundle }
        if mine.count > Self.maxPerBundle {
            let drop = mine
                .sorted { ((($0.value["updated_at"] as? Double) ?? 0) < (($1.value["updated_at"] as? Double) ?? 0)) }
                .prefix(mine.count - Self.maxPerBundle)
            for (k, _) in drop { entries.removeValue(forKey: k) }
        }
        if entries.count > Self.maxTotal {
            let drop = entries
                .sorted { ((($0.value["updated_at"] as? Double) ?? 0) < (($1.value["updated_at"] as? Double) ?? 0)) }
                .prefix(entries.count - Self.maxTotal)
            for (k, _) in drop { entries.removeValue(forKey: k) }
        }
    }

    /// Six hex digits: enough that a collision needs hundreds of notes to be
    /// likely at all, and short enough to read out and say back over a phone.
    /// A colliding id would overwrite one note, which is recoverable by
    /// re-annotating — not a corruption worth a locking lookup on every insert.
    private static func newId() -> String {
        String(format: "ic_%06x", UInt32.random(in: 0 ..< 0xFFFFFF))
    }
}
