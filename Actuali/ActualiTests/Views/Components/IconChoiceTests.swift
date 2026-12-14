import Testing
import UIKit
@testable import Actuali

struct IconChoiceTests {
    @Test func acceptsASingleEmojiIncludingComposedCharacters() {
        for value in ["🎁", "❤️", "👩🏽‍💻", "🇨🇦", "1️⃣", "#️⃣", "✍🏽"] {
            #expect(IconChoice.isEmoji(value))
        }
        for value in ["", "a", "1", "1\u{301}", "1\u{FE0F}", "©\u{301}", "🎁🎁", "gift", "lucide:gift"] {
            #expect(!IconChoice.isEmoji(value))
        }
        #expect(IconChoice.emoji.allSatisfy(IconChoice.isEmoji))
    }

    @Test func searchMatchesWordsAcrossNamesAndKeywords() {
        let icons = [(name: "credit-card", keywords: "payment"), (name: "gift.fill", keywords: "present")]
        #expect(IconChoice.matching(icons, query: "CARD cred") == ["credit-card"])
        #expect(IconChoice.matching(icons, query: "present gift") == ["gift.fill"])
        #expect(IconChoice.matching(icons, query: "gift card").isEmpty)
        #expect(IconChoice.matching(icons, query: "").count == 2)
    }

    @Test func catalogsContainUniqueNamesAndBundledImages() {
        let symbols = SymbolIconSet.icons.map(\.name)
        let lucide = LucideIconSet.icons.map(\.name)
        #expect(Set(IconChoice.labels.keys).isSubset(of: symbols))
        #expect(Set(symbols).count == symbols.count)
        #expect(Set(lucide).count == lucide.count)
        for name in symbols {
            #expect(UIImage(systemName: name) != nil, "Missing \(name)")
        }
        for name in lucide {
            let key = IconChoice.lucidePrefix + name
            #expect(String(localized: String.LocalizationValue(key)) != key, "Missing label for \(name)")
            #expect(UIImage(named: "Lucide/\(name)") != nil, "Missing \(name)")
        }
    }
}
