import Foundation
import CoreGraphics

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
                label: String, note: String?, id: String?,
                fingerprint: String? = nil) -> [String: Any] {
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
        // A fingerprint that could not be taken this time keeps the last good
        // one: the note's position is right, only the camera was busy.
        if let fp = fingerprint, !fp.isEmpty {
            e["dhash"] = fp
            e["fp_v"] = "d1"
            e["fp_at"] = now
        }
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

    /// Replace one note's picture, leaving its name and position alone.
    func setFingerprint(id: String, fp: String) {
        guard !id.isEmpty, !fp.isEmpty else { return }
        lock.lock()
        guard var e = entries[id] else { lock.unlock(); return }
        e["dhash"] = fp
        e["fp_v"] = "d1"
        e["fp_at"] = Date().timeIntervalSince1970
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


/// A 64-bit picture of one control, and the little image work it needs.
///
/// Why it exists: a note filed by position alone dies the moment a tab bar is
/// rebuilt, a row is reordered, or the app is installed on a phone whose screen
/// is another size. The icon's PICTURE does not change when its position does,
/// so the picture is worth eight bytes.
///
/// dHash rather than template matching, for the reason a hash beats a template
/// on a phone: the input is reduced to a 32x32 greyscale of the control's own
/// rectangle (letterboxed on mid-grey, so an aspect-ratio change cannot distort
/// it), box-filtered down to 9x8, and encoded as one bit per horizontal pair —
/// "is this cell brighter than the one to its right". That gives 64 bits which
/// ignore brightness, contrast, colour and scale: two renderings of the same
/// glyph land within a few bits, two different glyphs land far apart.
///
/// Vertical order does not matter: the drawing lands upside down in the
/// context's y-up space, and every fingerprint is flipped the same way, so the
/// Hamming distance between two of them is unaffected. That is the only reason
/// this can skip a coordinate flip it would otherwise need.
enum IconFingerprint {
    /// The sampling grid: 9 columns give 8 differences per row, 8 rows give 64 bits.
    static let grid = 9
    static let rows = 8
    /// Side of the greyscale window the differences are sampled from.
    static let side = 32

    /// Greyscale of `rect` (in points) taken from a full-screen capture, fitted
    /// into a `side` x `side` box. Returns nil when the rectangle falls outside
    /// the capture — a control can be half off-screen, and a fingerprint of the
    /// half that shows is worse than none.
    static func gray(_ cg: CGImage, rect: CGRect, scale: Double, side: Int = side) -> [UInt8]? {
        guard scale > 0, rect.width >= 1, rect.height >= 1 else { return nil }
        let px = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                        width: rect.width * scale, height: rect.height * scale).integral
        guard px.minX >= 0, px.minY >= 0,
              px.maxX <= CGFloat(cg.width), px.maxY <= CGFloat(cg.height),
              let crop = cg.cropping(to: px), crop.width >= 1, crop.height >= 1 else { return nil }

        let fit = min(Double(side) / Double(crop.width), Double(side) / Double(crop.height))
        let dw = Double(crop.width) * fit, dh = Double(crop.height) * fit
        let ox = (Double(side) - dw) / 2, oy = (Double(side) - dh) / 2

        var buf = [UInt8](repeating: 0, count: side * side)
        let drawn = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 0.5, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            ctx.interpolationQuality = .high
            ctx.draw(crop, in: CGRect(x: ox, y: oy, width: dw, height: dh))
            return true
        }
        return drawn ? buf : nil
    }

    /// Box-filter the window down to 9x8, then one bit per horizontal pair.
    static func dhash(_ gray: [UInt8], side: Int = side) -> UInt64 {
        var cell = [Double](repeating: 0, count: grid * rows)
        for gy in 0..<rows {
            let y0 = gy * side / rows, y1 = max(y0 + 1, (gy + 1) * side / rows)
            for gx in 0..<grid {
                let x0 = gx * side / grid, x1 = max(x0 + 1, (gx + 1) * side / grid)
                var sum = 0.0, n = 0.0
                for y in y0..<y1 {
                    let row = y * side
                    for x in x0..<x1 {
                        sum += Double(gray[row + x])
                        n += 1
                    }
                }
                cell[gy * grid + gx] = n > 0 ? sum / n : 0
            }
        }
        var hash: UInt64 = 0
        for gy in 0..<rows {
            for gx in 0..<(grid - 1) {
                hash <<= 1
                if cell[gy * grid + gx] < cell[gy * grid + gx + 1] { hash |= 1 }
            }
        }
        return hash
    }

    static func hex(_ h: UInt64) -> String { String(format: "%016llx", h) }

    static func parse(_ s: String) -> UInt64? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.count == 16 else { return nil }
        return UInt64(t, radix: 16)
    }

    /// Bits that differ. Two renderings of one glyph sit around 0-6; two
    /// different glyphs sit past 16. 10 is the widest gap between those two
    /// populations that this writer saw on the phone's own tab bars.
    static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }
}
