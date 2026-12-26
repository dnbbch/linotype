import Foundation

// Input: language<TAB>word, one case per line. Never posts keyboard events.
@main
struct PrefixAudit {
    static func main() throws {
        let model = try Classifier()
        let policy = TypingPolicy()
        var counts = [String: Int]()
        var misses = [String: [String]]()
        func count(_ key: String, _ example: String? = nil) {
            counts[key, default: 0] += 1
            if let example, (misses[key]?.count ?? 0) < 5 { misses[key, default: []].append(example) }
        }
        func early(_ typed: String, _ current: Language) -> Int? {
            for n in 4...7 where n <= typed.count {
                let part = String(typed.prefix(n))
                if policy.permits(part), model.earlyCorrection(part, current: current, minimum: 0.85) != nil { return n }
            }
            return nil
        }
        while let line = readLine() {
            let fields = line.split(separator: "\t")
            guard fields.count == 2 else { continue }
            let word = String(fields[1])
            let target: Language = fields[0] == "ru" ? .ru : .en
            let key = target.short + " "
            count(key + "total")
            if early(word, target) != nil { count(key + "false early", word) }
            let (native, score) = try model.classify(word: word)
            if native != target && score >= policy.threshold(base: 0.85, length: word.count, target: native) {
                count(key + "native model above wrong threshold", word)
            }
            let typed = model.correct(word: word, targetLayout: target.opposite)
            if let n = early(typed, target.opposite) {
                count(key + (n < word.count ? "early before last" : "early on last"), word)
            }
            if typed.contains(where: { !$0.isLetter }) { count(key + "contains punctuation key", word) }
            let (predicted, confidence) = try model.classify(word: typed)
            if predicted != target { count(key + "wrong raw prediction", word) }
            else if confidence < policy.threshold(base: 0.85, length: word.count, target: target) {
                count(key + "below threshold", word)
            }
            if model.decision(typed, current: target.opposite, policy: policy, base: 0.85)?.switchLayout == true {
                count(key + "passes whole-word screen")
            }
        }
        for key in counts.keys.sorted() { print(key, counts[key]!, misses[key] ?? []) }
    }
}
