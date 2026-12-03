import Foundation
import NaturalLanguage

/// Supply a second editing pass with literal evidence for omissions in its
/// first pass. These excerpts guide generation; they never authorize an edit.
enum NaturalRevisionAnchors {
    static func excerpts(source: String, firstDraft: String) -> [String] {
        guard source.count <= 650, firstDraft.count <= 950 else { return [] }
        let segments = source.components(separatedBy: CharacterSet(charactersIn:"，,。；;？！!?\n"))
        var result: [String] = []
        for segment in segments where !segment.isEmpty && !firstDraft.contains(segment) {
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = segment
            tagger.setLanguage(.simplifiedChinese, range: segment.startIndex..<segment.endIndex)
            let tags = tagger.tags(in: segment.startIndex..<segment.endIndex, unit: .word, scheme: .lexicalClass)
            let discourse = ["事情","问题","意思","感觉","一下","这个","那个","两个","这两点","重要的是","主要","然后","怎么","知道","纠结","一个","想说","是","就是"]
            func absent(_ token: String) -> Bool {
                !discourse.contains(token) && !firstDraft.contains(token)
            }
            let salient = tags.contains { tag, span in
                let token = String(segment[span])
                if [.noun,.number,.adjective].contains(tag), absent(token) { return true }
                return ["别","没","不","先","再","刚","才","差点","几乎","可能","也许","好像","似乎","大概","昨天","今天","明天","只有","除非","如果","要是","谁","是否","还是","怕","已经","仍然","只","都","各"].contains(token) && absent(token)
            }
            if salient { result.append(segment) }
        }
        return Array(result.prefix(9))
    }
}
