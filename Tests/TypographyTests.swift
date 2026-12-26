import Foundation
@main struct TypographyTests {
    static func main() {
        let yo = Yoficator()
        for (raw, expected) in ["еще":"ещё", "Елка":"Ёлка", "ЕЛКА":"ЁЛКА", "самолет":"самолёт",
                                 "ребенок":"ребёнок", "зеленый":"зелёный", "актер":"актёр"] {
            precondition(yo.yoify(raw) == expected, raw)
        }
        for word in ["осел","все","берет","ёлка"] { precondition(yo.yoify(word) == nil) }
        for (raw, expected) in [
            #"He said "hello"."#: #"He said "hello"."#,
            #"Он сказал: "Привет". He said "Hi"."#: #"Он сказал: «Привет». He said "Hi"."#,
            #"Почта a@b.ru и "пример""#: "Почта a@b.ru и «пример»",
            #"Смотри https://example.com и "ответ""#: "Смотри https://example.com и «ответ»",
            #"Я посмотрел фильм "Interstellar"."#: "Я посмотрел фильм «Interstellar».",
            #"Я пишу "Нажмите "Download" для загрузки"."#: "Я пишу «Нажмите „Download“ для загрузки».",
            #"«хотя тут вроде всё норм» "Hello""#: #"«хотя тут вроде всё норм» "Hello""#,
            #"Он пишет print ("Hello world")"#: #"Он пишет print ("Hello world")"#,
            #"print("Привет, мир!")"#: #"print("Привет, мир!")"#,
            #"print("Hello")"#: #"print("Hello")"#,
            #""Привет""#: "«Привет»",
            #"Он сказал: "Привет""#: "Он сказал: «Привет»",
            #"Он сказал: "Я люблю "Маяк"""#: "Он сказал: «Я люблю „Маяк“»",
            #"«Компания "Маяк"»"#: "«Компания „Маяк“»",
            #"Экран 15""#: "Экран 15″",
            #"{"key":"value"}"#: #"{"key":"value"}"#
        ] { precondition(Typography.quoted(raw) == expected, raw) }
        precondition(Typography.quote(after:"«Я открыл „Example",russian:false) == "“")
        precondition(Typography.quote(after:"«Я открыл „Example“",russian:false) == "»")
        precondition(Typography.quote(after:"English ",russian:false) == "\"" )
        // Nesting depth drives the closing level: same-level closings however
        // many times the key repeats, no «/„ alternation (Task 2).
        precondition(Typography.quoteDepth("") == 0)
        precondition(Typography.quoteDepth("«Это") == 1)
        precondition(Typography.quoteDepth("«Компания „Маяк“»") == 0)
        for (prefix, expected) in [("«Это", "»"), ("«Это»", "»"), ("«Это»»", "»"),
                                   ("«Компания „Маяк", "“"), ("«Компания „Маяк“", "»")] {
            precondition(Typography.quote(after: prefix, russian: true) == Character(expected), prefix)
        }
        precondition(Typography.quote(after:"Он сказал: ",russian:true) == "«")
        precondition(Typography.quote(after:"Экран 15",russian:true) == "″")
        for (raw, expected) in ["Ну...":"…"," - ":"— ","5-9":"–9"] {
            let sub = Typography.substitution(raw,dashes:true,ellipsis:true)
            precondition(sub?.0 == (raw.hasSuffix("...") ? 2 : 1) && sub?.1 == expected)
            precondition(Typography.substitution(raw,dashes:false,ellipsis:false) == nil)
        }
        precondition(Typography.quote(after: "Он сказал: ", russian: false) == "\"")
        precondition(Typography.quote(after: "He replied ", russian: true) == "«")
        precondition(Typography.quote(after: "«Текст „" + String(repeating: "a", count: 800), russian: false) == "“")
        for prefix in ["print(", "Он пишет print (", "print(\"Hello world", "print(\"Привет, мир!", "let name = ", "{\"key\": "] {
            precondition(Typography.quote(after: prefix, russian: true) == "\"", prefix)
        }
        precondition(Typography.quote(after: "«хотя тут вроде всё норм» ", russian: false) == "\"")
        precondition(Typography.quote(after: "«Linotype", russian: false) == "»")
        precondition(Typography.quote(after: "\"Привет", russian: true) == "\"")
        for prefix in ["Мне нравится «Linotype", "«Привет Hello", "«123", "print(\"Привет", "«Нажми „Download", "\"Hello", "«Привет"] {
            precondition(Typography.decision(after: prefix, russian: true).edit == nil, prefix)
        }
        precondition(Typography.decision(after: "\"Привет", russian: false).edit?.result == "«Привет»")
        precondition(Typography.decision(after: "«How are you?", russian: true).edit?.result == "\"How are you?\"")
        precondition(Typography.quote(after: #"«Привет» "How are you?» "#, russian: true) == "«")
        let prefix = "🙂 \"Привет" as NSString
        let edit = Typography.decision(after: prefix as String, russian: true).edit!
        func verified(_ value: NSString, sameField: Bool = true, moved: Int = 0, length: Int = 0) -> NSRange? {
            edit.verifiedRange(in: value, sameField: sameField, originalCaret: prefix.length,
                               caret: prefix.length + moved, selectionLength: length)
        }
        precondition(verified(prefix) == NSRange(location: 3, length: 7))
        precondition(verified(prefix, sameField: false) == nil)
        precondition(verified(prefix, moved: -1) == nil)
        precondition(verified(prefix, length: 1) == nil)
        precondition(verified("🙂 \"Привед") == nil)
        print("Typography passed")
    }
}
