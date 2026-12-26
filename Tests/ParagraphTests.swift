import Foundation

@main struct ParagraphTests {
    static func main() {
        let suite = "Linotype.ReviewTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        precondition(settings.typographyMode == .live && settings.liveYo)
        settings.typographyMode = .afterPause
        precondition(SettingsStore(defaults: defaults).typographyMode == .afterPause && !settings.liveYo)
        let formatter = ParagraphFormatter()
        func format(_ text: String) -> String { formatter.format(text, rules: .init(settings)) }
        for (raw, expected) in [
            (#""Привет" "How are you?" "Привет""#, #"«Привет» "How are you?" «Привет»"#),
            (#"Мне нравится "Linotype""#, "Мне нравится «Linotype»"),
            (#"Он сказал: "Нажми "Download"""#, "Он сказал: «Нажми „Download“»"),
            (#"Он сказал: "елка" - это еще 5-10 минут..."#, "Он сказал: «ёлка» — это ещё 5–10 минут…"),
            ("Температура -5 °C, 7 - 2", "Температура −5\u{A0}°C, 7 − 2"),
            ("5-10, 5 - 10, -5", "5–10, 5 − 10, −5"),
            ("Привет  мир ! Я в лесу.", "Привет мир! Я в\u{A0}лесу."),
            ("2026-12-22, 12-10-2026", "2026-12-22, 12-10-2026"),
            ("1990-2000", "1990–2000"),
            ("+7 999 123-45-67", "+7 999 123-45-67"),
            ("5-10...", "5–10…"),
            ("все", "все"),
            (#"print("Hello world")"#, #"print("Hello world")"#),
            (#"print ("елка - 5-10...")"#, #"print ("елка - 5-10...")"#),
            (#"{"елка": "еще..."}"#, #"{"елка": "еще..."}"#),
            ("https://example.com/5-10... еще", "https://example.com/5-10... ещё"),
            ("hello@example.com", "hello@example.com")
        ] {
            let actual = format(raw)
            precondition(actual == expected, "\(raw) → \(actual) expected \(expected)")
            precondition(format(actual) == actual, "non-idempotent: \(actual)")
        }
        let value = "🙂\nЕлка...  еще\nКонец" as NSString
        let paragraph = ReviewParagraph(value, selection: NSRange(location: 12, length: 0))!
        precondition(paragraph.text == "Елка...  еще" && paragraph.range.location == 3)
        precondition(paragraph.mappedCaret(in: format(paragraph.text)) == 9)
        precondition(ReviewParagraph(value, selection: NSRange(location: 4, length: 1)) == nil)
        precondition(ReviewParagraph(value, selection: NSRange(location: 400, length: 0)) == nil)
        settings.smartQuotes = false
        settings.smartDashes = false
        settings.smartEllipsis = false
        settings.smartYo = false
        settings.reviewSpacing = false
        let raw = #""елка"  - еще 1-3..."#
        precondition(format(raw) == raw)
        print("Paragraph rules, protected fragments, caret mapping and preferences passed")
    }
}
