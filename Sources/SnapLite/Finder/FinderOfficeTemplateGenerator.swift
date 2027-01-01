import Foundation

/// 零第三方依赖的新建文件与最小合规 OOXML (.docx / .xlsx) 生成器
enum FinderOfficeTemplateGenerator {

    static var templatesDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = appSupport
            .appendingPathComponent("SnapLite", isDirectory: true)
            .appendingPathComponent("FinderTemplates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 扫描用户自定义模板文件夹（忽略隐藏文件与子文件夹）
    static func scanCustomTemplates() -> [FinderCustomTemplate] {
        let dir = templatesDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries.compactMap { url -> FinderCustomTemplate? in
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { return nil }
            let fileName = url.lastPathComponent
            let ext = url.pathExtension
            let stem = url.deletingPathExtension().lastPathComponent
            return FinderCustomTemplate(
                displayName: stem.isEmpty ? fileName : stem,
                fileName: fileName,
                fileExtension: ext
            )
        }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    static func uniqueURL(in directory: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var index = 1
        while true {
            let candidateName = (index == 1) ? baseName : "\(baseName) \(index)"
            let url = ext.isEmpty
                ? directory.appendingPathComponent(candidateName)
                : directory.appendingPathComponent(candidateName).appendingPathExtension(ext)
            if !fm.fileExists(atPath: url.path) {
                return url
            }
            index += 1
        }
    }

    static func createBuiltin(_ template: FinderBuiltinTemplate, in directory: URL) throws -> URL {
        let target = uniqueURL(in: directory, baseName: "未命名", ext: template.rawValue)
        switch template {
        case .txt:
            try Data().write(to: target, options: .withoutOverwriting)
            return target
        case .md:
            let content = "# 未命名\n\n"
            try Data(content.utf8).write(to: target, options: .withoutOverwriting)
            return target
        case .json:
            let content = "{\n  \n}\n"
            try Data(content.utf8).write(to: target, options: .withoutOverwriting)
            return target
        case .docx:
            try createMinimalDocx(at: target)
            return target
        case .xlsx:
            try createMinimalXlsx(at: target)
            return target
        }
    }

    static func createFromCustomTemplate(fileName: String, in directory: URL) throws -> URL {
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        let source = templatesDirectory.appendingPathComponent(safeName)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw NSError(
                domain: "SnapLiteFinder",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "找不到自定义模板文件：\(safeName)"]
            )
        }
        let stem = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        let target = uniqueURL(in: directory, baseName: stem.isEmpty ? "未命名" : stem, ext: ext)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    // MARK: - 最小标准 OOXML 打包（兼容 Word / Excel / WPS / Pages / Numbers）

    private static func createMinimalDocx(at destination: URL) throws {
        let files: [String: String] = [
            "[Content_Types].xml": """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>
""",
            "_rels/.rels": """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>
""",
            "word/document.xml": """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    <w:p/>
    <w:sectPr/>
  </w:body>
</w:document>
"""
        ]
        try buildZipArchive(entries: files, to: destination)
    }

    private static func createMinimalXlsx(at destination: URL) throws {
        let files: [String: String] = [
            "[Content_Types].xml": """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
</Types>
""",
            "_rels/.rels": """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>
""",
            "xl/workbook.xml": """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="Sheet1" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>
""",
            "xl/_rels/workbook.xml.rels": """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
</Relationships>
""",
            "xl/worksheets/sheet1.xml": """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData/>
</worksheet>
"""
        ]
        try buildZipArchive(entries: files, to: destination)
    }

    private static func buildZipArchive(entries: [String: String], to destination: URL) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("snaplite-ooxml-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        for (relativePath, content) in entries {
            let fileURL = staging.appendingPathComponent(relativePath)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: fileURL)
        }

        let tempZip = fm.temporaryDirectory.appendingPathComponent("snaplite-doc-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: tempZip) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = staging
        process.arguments = ["-q", "-X", "-r", tempZip.path, "."]
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0, fm.fileExists(atPath: tempZip.path) else {
            throw NSError(
                domain: "SnapLiteFinder",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "生成文档模板失败"]
            )
        }

        try fm.moveItem(at: tempZip, to: destination)
    }
}
