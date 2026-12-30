import CoreGraphics
import CoreText
import Foundation

// Writes the picture-only figure fixture (#4587): our own words and shapes, so captures of it can be public.
let url = URL(fileURLWithPath: CommandLine.arguments[1])
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let info = [kCGPDFContextTitle as String: "Two pictures without labels"] as CFDictionary
let context = CGContext(url as CFURL, mediaBox: &box, info)!
let font = CTFontCreateWithName("Times-Roman" as CFString, 12, nil)

func line(_ text: String, _ y: CGFloat, justified: Bool = false) {
    let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    context.textPosition = CGPoint(x: 72, y: y)
    let set = CTLineCreateWithAttributedString(attributed)
    CTLineDraw(justified ? (CTLineCreateJustifiedLine(set, 1, 468) ?? set) : set, context)
}

let sentences = [
    "A short story was read aloud to every person in the study that evening.",
    "Half of them slept at home and half of them stayed awake until morning.",
    "We asked each of them to tell the story again after breakfast was over.",
    "People who had slept remembered more of the names and the small events.",
    "The difference was the same for younger readers and for older readers.",
    "Nobody was told in advance that they would be asked about the story.",
    "Each telling was written down and scored by two people who worked apart.",
    "Their scores agreed closely, so we report the average of the two here.",
]

func paragraph(from top: CGFloat, lines count: Int, offset: Int) {
    for index in 0..<count { line(sentences[(index + offset) % sentences.count], top - CGFloat(index) * 16, justified: true) }
}

func picture(_ rect: CGRect) {
    context.setFillColor(gray: 0.55, alpha: 1)
    context.fill(rect)
    context.setFillColor(gray: 0.2, alpha: 1)
    for step in 0..<4 {
        context.fillEllipse(in: CGRect(x: rect.minX + 30 + CGFloat(step) * 105, y: rect.midY - 35 + CGFloat(step % 2) * 25, width: 60, height: 60))
    }
    context.setFillColor(gray: 0, alpha: 1)
}

// Page 1: a picture at the top of the page, its caption under it.
context.beginPDFPage(nil)
picture(CGRect(x: 72, y: 480, width: 468, height: 250))
line("Figure 1. The room where the story was read.", 455)
paragraph(from: 415, lines: 22, offset: 0)
context.endPDFPage()

// Page 2: a caption above a picture at the bottom of the page.
context.beginPDFPage(nil)
paragraph(from: 720, lines: 20, offset: 3)
line("Figure 2. The cards used to prompt each telling.", 370)
picture(CGRect(x: 72, y: 100, width: 468, height: 240))
context.endPDFPage()

// Two pages of text, which give the document its text area.
for page in 0..<2 {
    context.beginPDFPage(nil)
    paragraph(from: 720, lines: 40, offset: page * 5 + 1)
    context.endPDFPage()
}
context.closePDF()
