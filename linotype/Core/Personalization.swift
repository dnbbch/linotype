import Foundation
import CryptoKit

/// Only keyed identifiers and bounded scores are persisted. The key stays local.
final class Personalization {
    #if INPUT_TESTS
    static let shared = Personalization(defaults: isolatedDefaults)
    #else
    static let shared = Personalization()
    #endif
    private struct Entry: Codable { var score: Int; var day: Int }
    private let defaults: UserDefaults
    private let now: () -> Date
    private let storage = "preferencesV2"
    private var entries: [String: Entry]
    private var key: SymmetricKey
    private var day: Int { Int(now().timeIntervalSince1970 / 86400) }

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        let data = defaults.data(forKey: "preferenceSalt") ?? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        defaults.set(data, forKey: "preferenceSalt")
        key = SymmetricKey(data: data)
        entries = defaults.data(forKey: storage).flatMap {
            try? JSONDecoder().decode([String: Entry].self, from: $0)
        } ?? [:]
        prune()
    }

    private func id(_ value: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(value.lowercased().utf8), using: key).prefix(16)).base64EncodedString()
    }

    private func score(_ k: String) -> Int {
        guard let item = entries[k] else { return 0 }
        let age = max(0, day - item.day)
        return age >= 90 ? 0 : item.score.signum() * max(0, abs(item.score) - age / 21)
    }

    private func prune() {
        let old = entries.count
        entries = entries.filter { score($0.key) != 0 }
        if entries.count > 2048 {
            for item in entries.sorted(by: { $0.value.day < $1.value.day }).prefix(entries.count - 1900) {
                entries[item.key] = nil
            }
        }
        if old != entries.count { save() }
    }

    private func save() { defaults.set(try? JSONEncoder().encode(entries), forKey: storage) }
    private func update(_ name: String, delta: Int) {
        let k = id(name)
        let prior = score(k)
        let adjusted = prior * delta < 0 ? prior / 2 : prior
        entries[k] = Entry(score: max(-5, min(5, adjusted + delta)), day: day)
    }

    func reset() {
        entries.removeAll()
        defaults.removeObject(forKey: storage)
        key = SymmetricKey(size: .bits256)
        defaults.set(key.withUnsafeBytes { Data($0) }, forKey: "preferenceSalt")
    }

    // Both physical spellings resolve to the Latin side of the same pair.
    func feedback(latin: String, prefer: Language, previous: String?, app: String, undo: Bool) {
        guard (2...40).contains(latin.count), TypingPolicy.script(latin) == .en,
              latin.contains(where: { $0.isLetter }) else { return }
        let sign = prefer == .en ? 1 : -1
        if let previous {
            update("pair|"+previous+"|"+latin, delta: 2 * sign)
        }
        // Repeated cancellations after the same word should stay local to it.
        if !undo || previous == nil { update("word|"+latin, delta: 2 * sign) }
        update("app|"+app, delta: sign)
        for n in 4...7 where n <= latin.count {
            update("prefix|"+String(latin.prefix(n)), delta: sign * 2)
        }
        prune()
        save()
    }

    func preference(_ latin: String, previous: String?) -> Language? {
        guard !entries.isEmpty else { return nil }
        if let previous {
            let local = score(id("pair|"+previous+"|"+latin))
            if abs(local) >= 3 { return local > 0 ? .en : .ru }
        }
        let global = score(id("word|"+latin))
        return abs(global) >= 3 ? (global > 0 ? .en : .ru) : nil
    }

    func protectPrefix(_ latin: String, current: Language) -> Bool {
        guard !entries.isEmpty else { return false }
        let value = score(id("prefix|"+latin))
        return current == .en ? value >= 2 : value <= -2
    }

    func bias(app: String, target: Language) -> Double {
        guard !entries.isEmpty else { return 0 }
        let value = score(id("app|"+app))
        return Double(value) * (target == .en ? -0.005 : 0.005)
    }
}
