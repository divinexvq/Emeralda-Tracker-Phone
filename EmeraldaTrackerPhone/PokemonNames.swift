import Foundation

// Turns a Pokémon name printed in Japanese, Korean, Chinese, French, German, Spanish or Italian into its
// English name, using Resources/PokemonNames.json (every species from PokeAPI's species name list).
// Also reads the National Pokédex number that newer cards print ("全国図鑑NO.0025", "NO. 0025").
// To support another owner or form, add a line to `owners` or `forms` below.

enum PokemonNames {
    private struct Table: Decodable {
        var english: [String]
        var names: [String: Int]
    }

    private static let table: Table? = Bundle.main.url(forResource: "PokemonNames", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }
        .flatMap { try? JSONDecoder().decode(Table.self, from: $0) }

    // Longest names first, so "ライチュウ" isn't found inside a longer name by mistake.
    private static let byLength: [(String, Int)] = (table?.names ?? [:])
        .filter { $0.key.count >= 2 }
        .sorted { $0.key.count > $1.key.count }

    // MARK: Owners ("Brock's Onix", "Team Rocket's Mewtwo ex")

    // Printed as name + の (Japanese), 의 (Korean) or 的 (Chinese). "Team Rocket" is spelled by era below.
    static let teamRocket = "Team Rocket"
    private static let owners: [(local: [String], english: String)] = [
        // Villain teams
        (["ロケット団", "ロケットだん", "로켓단", "火箭队", "火箭隊"], teamRocket),
        (["GR団", "ＧＲ団", "GR", "ＧＲ"], "Great Rocket"),
        (["ギンガ団", "갤럭시단", "银河队", "銀河隊"], "Team Galactic"),
        (["マグマ団", "마그마단", "熔岩队", "熔岩隊"], "Team Magma"),
        (["アクア団", "아쿠아단", "海洋队", "海洋隊"], "Team Aqua"),
        (["プラズマ団", "플라스마단", "等离子队", "等離子隊"], "Team Plasma"),
        (["フレア団", "플레어단", "闪焰队", "閃焰隊"], "Team Flare"),
        (["スカル団", "스컬단", "骷髅队", "骷髏隊"], "Team Skull"),
        (["エール団", "呐喊队", "吶喊隊"], "Team Yell"),
        (["スター団", "스타단", "天星队", "天星隊"], "Team Star"),
        // Gym Heroes and Gym Challenge leaders
        (["タケシ", "웅", "小刚", "小剛"], "Brock"),
        (["カスミ", "이슬", "小霞"], "Misty"),
        (["マチス", "마티스", "马志士", "馬志士"], "Lt. Surge"),
        (["エリカ", "민화", "莉佳"], "Erika"),
        (["ナツメ", "초련", "娜姿"], "Sabrina"),
        (["キョウ", "독수", "阿桔"], "Koga"),
        (["カツラ", "강연", "夏伯"], "Blaine"),
        (["サカキ", "비주기", "坂木"], "Giovanni"),
        // Trainer's Pokémon from other sets and promos
        (["シロナ", "난천", "竹兰", "竹蘭"], "Cynthia"),
        (["ダイゴ", "성호", "大吾"], "Steven"),
        (["リーリエ", "릴리에", "莉莉艾"], "Lillie"),
        (["ナンジャモ", "모야모", "奇树", "奇樹"], "Iono"),
        (["マリィ", "마리", "玛俐", "瑪俐"], "Marnie"),
        (["ホップ", "홉", "赫普"], "Hop"),
        (["N"], "N"),
        (["ヒビキ", "광휘", "阿响", "阿響"], "Ethan"),
        (["ペパー", "페퍼", "派帕"], "Arven"),
        (["ワタル", "목호", "阿渡"], "Lance"),
        (["サトシ", "지우", "小智"], "Ash"),
        (["レッド", "레드", "赤红", "赤紅"], "Red"),
        (["グリーン", "그린", "青绿", "青綠"], "Blue"),
        (["ネモ", "네모", "妮莫"], "Nemona"),
        (["ボタン", "모란", "牡丹"], "Penny"),
        (["カキ", "키아웨", "卡奇"], "Kiawe"),
        (["マオ", "마오", "玛奥", "瑪奧"], "Mallow"),
        (["スイレン", "수련", "水莲", "水蓮"], "Lana"),
        (["ホロン", "홀론"], "Holon"),
        (["イマクニ?", "イマクニ？", "イマクニ"], "Imakuni?")
    ]
    private static let possessives = ["の", "의", "的"]

    // MARK: Forms ("Dark Charizard", "Alolan Vulpix", "Rapid Strike Urshifu")

    private static let forms: [(local: [String], english: String)] = [
        (["わるい", "ダーク", "다크", "黑暗"], "Dark"),
        (["やさしい", "라이트"], "Light"),
        (["ひかる", "빛나는", "闪耀的", "閃耀的"], "Shining"),
        (["かがやく", "찬란한", "光辉", "光輝"], "Radiant"),
        (["メガ", "메가", "超级", "超級"], "Mega"),
        (["ゲンシ", "원시", "原始"], "Primal"),
        (["アローラ", "알로라", "阿罗拉", "阿羅拉"], "Alolan"),
        (["ガラル", "가라르", "伽勒尔", "伽勒爾"], "Galarian"),
        (["ヒスイ", "히스이", "洗翠"], "Hisuian"),
        (["パルデア", "팔데아", "帕底亚", "帕底亞"], "Paldean"),
        (["れんげき", "연격", "连击", "連擊"], "Rapid Strike"),
        (["いちげき", "일격", "一击", "一擊"], "Single Strike"),
        (["オリジン", "오리진", "起源"], "Origin Forme"),
        (["ブラック", "블랙", "暗黑"], "Black"),
        (["ホワイト", "화이트", "焰白"], "White"),
        (["ウルトラ", "울트라", "究极", "究極"], "Ultra"),
        (["アカツキ", "붉은달", "赫月"], "Bloodmoon"),
        (["いどのめん", "우물의가면", "水井面具"], "Wellspring Mask"),
        (["かまどのめん", "화덕의가면", "火灶面具"], "Hearthflame Mask"),
        (["いしずえのめん", "주춧돌의가면", "础石面具", "礎石面具"], "Cornerstone Mask"),
        (["なみのり", "파도타기", "冲浪"], "Surfing"),
        (["そらをとぶ", "공중날기", "飞翔", "飛翔"], "Flying"),
        (["名探偵", "명탐정", "大侦探", "大偵探"], "Detective")
    ]

    private static let suffixes = ["VMAX", "VSTAR", "V-UNION", "BREAK", "LV.X", "GX", "EX", "ex", "V", "δ", "☆", "◇", "Prism Star"]

    // MARK: Lookups

    static func english(dex: Int) -> String? {
        guard let table, table.english.indices.contains(dex), dex > 0 else { return nil }
        let name = table.english[dex]
        return name.isEmpty ? nil : name
    }

    static func dexNumber(in text: String) -> String? {
        guard let range = text.range(of: "(?:図鑑|NO|No|№)\\s*[.．:]?\\s*0*(\\d{1,4})(?!\\d)", options: .regularExpression) else { return nil }
        let digits = text[range].filter(\.isNumber)
        guard let value = Int(digits), english(dex: value) != nil else { return nil }
        return String(value)
    }

    /// English name for a printed name, keeping owners ("Brock's"), forms ("Alolan", "Mega") and suffixes ("ex").
    /// Team Rocket's Pokémon were "Rocket's" on cards before 2024 and "Team Rocket's" after.
    static func english(fromPrinted printed: String, copyrightYear: Int? = nil) -> String? {
        let compact = printed.replacingOccurrences(of: " ", with: "")
        let owner = findOwner(in: compact)
        let ownerRange = owner.flatMap { compact.range(of: $0.local) }
        guard let (local, dex) = byLength.first(where: { candidate in
                  guard let range = compact.range(of: candidate.0) else { return false }
                  return ownerRange.map { !$0.overlaps(range) } ?? true
              }),
              let base = english(dex: dex),
              let speciesRange = compact.range(of: local, range: ownerRange.map { $0.upperBound..<compact.endIndex }) ?? compact.range(of: local) else { return nil }
        let before = String(compact[..<speciesRange.lowerBound])
        var after = String(compact[speciesRange.upperBound...])

        var words: [String] = []
        if let owner {
            var name = owner.english
            if name == teamRocket, let year = copyrightYear, year < 2024 { name = "Rocket" }
            words.append(name + "'s")
        }
        let foundForms = forms.compactMap { form -> (Int, String)? in
            guard let hit = form.local.compactMap({ before.range(of: $0) }).first else { return nil }
            return (before.distance(from: before.startIndex, to: hit.lowerBound), form.english)
        }
        for (_, form) in foundForms.sorted(by: { $0.0 < $1.0 }) where !words.contains(form) {
            words.append(form)
        }
        words.append(base)
        if words.contains("Mega"), let form = after.first, form == "X" || form == "Y" {
            words.append(String(form))
            after.removeFirst()
        }
        if let suffix = suffixes.first(where: { after.hasPrefix($0) || after.hasPrefix($0.lowercased()) }) {
            words.append(suffix == "EX" && after.hasPrefix("ex") ? "ex" : suffix)
        }
        return words.joined(separator: " ")
    }

    // A short name like "N" or "웅" only counts with its possessive ("Nの"); longer names count either way,
    // since the の is easy to misread.
    private static func findOwner(in text: String) -> (local: String, english: String)? {
        var best: (local: String, english: String)?
        for owner in owners {
            for local in owner.local {
                let marked = possessives.map { local + $0 }.first { text.contains($0) }
                let found = marked ?? (local.count >= 3 && text.contains(local) ? local : nil)
                if let found, found.count > (best?.local.count ?? 0) {
                    best = (found, owner.english)
                }
            }
        }
        return best
    }

    static func fillEnglishName(_ reading: inout CardReading) {
        guard reading.isForeign || reading.name.unicodeScalars.contains(where: { $0.value > 0x2FFF }) else { return }
        if let name = english(fromPrinted: reading.name, copyrightYear: Int(reading.copyrightYear)) {
            reading.englishName = name
            reading.englishNameSource = "translated from “\(reading.name)”"
        } else if let dex = Int(reading.dexNumber), let name = english(dex: dex) {
            reading.englishName = name
            reading.englishNameSource = "from Pokédex number \(dex)"
        }
    }
}
