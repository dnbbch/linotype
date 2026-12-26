import Foundation

// Replay physical keys against the classifier and policy. AX, user defaults,
// system spelling and event delivery are intentionally outside this benchmark.
@main
struct Replay {
    static func main() throws {
        let c = try Classifier()
        var counts: [String:Int] = [:]
        func hit(_ key: String) { counts[key,default:0] += 1 }
        func replay(_ text: String, _ initial: Language, _ intended: Language) -> (String, Int) {
            var policy = TypingPolicy(), current = initial
            var token = "", output = "", early = 0, pending = false
            for key in text + " " {
                let ch = current == intended ? key : c.correct(word:String(key),targetLayout:current).first!
                policy.observe(ch)
                let boundary = TypingPolicy.isBoundary(ch)
                if boundary {
                    if token.count >= 2 && policy.permits(token) {
                        if let decision = c.decision(token, current:current, policy:policy, base:0.85),
                           decision.switchLayout {
                            token = decision.output
                            current = current.opposite
                        }
                    }
                    pending = token.count == 1 && ch == " "
                    output += token + String(ch)
                    policy.finish(word:token,separator:ch)
                    token = ""
                } else {
                    token.append(ch)
                    if !pending, policy.canTryEarly, (4...7).contains(token.count), policy.permits(token) {
                        let candidate = c.earlyCorrection(token,current:current,minimum:0.85,policy:policy)
                        guard let result = candidate else { continue }
                        early = token.count
                        token = result
                        current = current.opposite
                        policy.lockWord()
                    }
                }
            }
            return (String(output.dropLast()), early)
        }
        for file in ["words","phrases"] {
            let data = try String(contentsOfFile:"build/evaluation/"+file+".tsv",encoding:.utf8)
            var testedTypos: [String:Int] = [:]
            for line in data.split(separator:"\n") {
                let fields = line.split(separator:"\t")
                let lang: Language = fields[0] == "ru" ? .ru : .en
                let word = String(fields[1]), key = lang.short+" "+file
                hit(key+" total")
                let (out,early) = replay(word,lang.opposite,lang)
                if out == word { hit(key+" exact") }
                if early > 0 && early < word.count { hit(key+" early") }
                let native = replay(word,lang,lang)
                if native.0 != word { hit(key+" native changed") }
                if native.1 > 0 { hit(key+" native early") }
                if file == "words", testedTypos[key,default:0] < 5000 {
                    var letters = Array(word)
                    letters.swapAt(1,2)
                    let typo = String(letters)
                    if typo != word {
                        testedTypos[key,default:0] += 1
                        if replay(typo,lang,lang).0 != typo { hit(key+" typo changed") }
                        hit(key+" typos")
                    }
                }
            }
        }
        // Manually composed cases outside the corpus sampling procedure.
        for pair: (Language,String) in [
            (.ru,"привет, проверяю переключение снова"), (.ru,"жизнь."),
            (.ru,"хочу больше времени для себя"), (.ru,"любовь."),
            (.ru,"будет ли хорошо работать поиск"), (.ru,"также хочу попробовать"),
            (.en,"hello, testing this again"), (.en,"please switch this back"),
            (.en,"testing my new keyboard today"), (.en,"working with different inputs")] {
            let r = replay(pair.1,pair.0.opposite,pair.0)
            hit("handwritten total")
            if r.0 == pair.1 { hit("handwritten exact") } else { print("miss",pair.1,"=>",r.0) }
        }
        for i in 0..<1000 {
            for s in ["https://example.org/ghbdtn/\(i)", "user\(i)@example.org", "/tmp/file_\(i).txt", "fooBar\(i)()", "xY#\(i)_A!"] {
                if replay(s,.en,.en).0 != s { hit("technical changed") }
                hit("technical total")
            }
            for w in ["teст", "hellо", "cлово", "miхed", "заdача", "exampⅼe", "привeт", "тeст", "файl", "рауPal"] {
                let s = w + String(UnicodeScalar(97+i%26)!) + String(UnicodeScalar(97+i/26%26)!) + String(UnicodeScalar(97+i/676)!)
                if replay(s,.en,.en).0 != s { hit("mixed changed") }
                hit("mixed total")
            }
        }
        for key in counts.keys.sorted() { print(key, counts[key]!) }
    }
}
