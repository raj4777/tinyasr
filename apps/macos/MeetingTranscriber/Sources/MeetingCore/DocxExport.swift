import Foundation

public enum DocxExport {
    public static func write(_ meeting: MeetingRecord, to url: URL) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mt-docx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("word/_rels"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("_rels"), withIntermediateDirectories: true)
        try contentTypes.write(to: tmp.appendingPathComponent("[Content_Types].xml"), atomically: true, encoding: .utf8)
        try rels.write(to: tmp.appendingPathComponent("_rels/.rels"), atomically: true, encoding: .utf8)
        try documentRels.write(to: tmp.appendingPathComponent("word/_rels/document.xml.rels"), atomically: true, encoding: .utf8)
        try documentXML(meeting).write(to: tmp.appendingPathComponent("word/document.xml"), atomically: true, encoding: .utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.arguments = ["-qry", url.path, "."]
        proc.currentDirectoryURL = tmp
        try proc.run()
        proc.waitUntilExit()
        try? FileManager.default.removeItem(at: tmp)
        if proc.terminationStatus != 0 {
            throw NSError(domain: "DocxExport", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "Could not write .docx"])
        }
    }

    private static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
      <Default Extension="xml" ContentType="application/xml"/>
      <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
    </Types>
    """

    private static let rels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
    </Relationships>
    """

    private static let documentRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>
    """

    private static func documentXML(_ meeting: MeetingRecord) -> String {
        var paras = "<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>\(xml(meeting.title))</w:t></w:r></w:p>"
        if !meeting.highlights.isEmpty {
            paras += "<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Highlights</w:t></w:r></w:p>"
            for h in meeting.highlights {
                var text = "\(h.kind.title): \(h.snippet)"
                if !h.note.isEmpty { text += " — \(h.note)" }
                paras += "<w:p><w:r><w:t>\(xml(text))</w:t></w:r></w:p>"
            }
        }
        for line in meeting.renamedLines() {
            paras += "<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>\(xml("\(TranscriptExport.stamp(line.start))  \(line.speaker)  \(line.language)"))</w:t></w:r></w:p>"
            paras += "<w:p>\(docxRuns(line, meeting: meeting))</w:p>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>\(paras)</w:body>
        </w:document>
        """
    }

    private static func docxRuns(_ line: TranscriptLine, meeting: MeetingRecord) -> String {
        let marks = meeting.highlights.filter { $0.lineID == line.id }.sorted { $0.startOffset < $1.startOffset }
        if marks.isEmpty {
            return "<w:r><w:t>\(xml(line.text))</w:t></w:r>"
        }
        let chars = Array(line.text)
        var out = ""
        var i = 0
        for mark in marks {
            let s = max(0, min(chars.count, mark.startOffset))
            let e = max(s, min(chars.count, mark.endOffset))
            if i < s {
                out += "<w:r><w:t>\(xml(String(chars[i..<s])))</w:t></w:r>"
            }
            let color = mark.kind == .important ? "yellow" : (mark.kind == .action ? "green" : "cyan")
            out += "<w:r><w:rPr><w:b/><w:highlight w:val=\"\(color)\"/></w:rPr><w:t>\(xml(String(chars[s..<e])))</w:t></w:r>"
            i = e
        }
        if i < chars.count {
            out += "<w:r><w:t>\(xml(String(chars[i...])))</w:t></w:r>"
        }
        return out
    }

    private static func xml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
