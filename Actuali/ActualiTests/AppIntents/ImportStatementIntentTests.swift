import Foundation
import Testing
@testable import Actuali

struct ImportStatementIntentTests {
    @Test func stagePDFDataPreservesBytesAndEnsuresPDFExtension() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportStatementIntentTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = Data("%PDF-1.4 sample".utf8)
        let url = try ImportStatementIntent.stagePDFData(payload, filename: "nested/dir/march-statement", directory: dir)

        #expect(url.pathExtension == "pdf")
        #expect(url.lastPathComponent.hasSuffix("-march-statement.pdf"))
        #expect(try Data(contentsOf: url) == payload)
    }

    @Test func stagePDFDataDoesNotDuplicatePDFExtension() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportStatementIntentTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = Data("%PDF-1.4 sample".utf8)
        let url = try ImportStatementIntent.stagePDFData(payload, filename: "april.PDF", directory: dir)

        #expect(url.lastPathComponent.hasSuffix("-april.PDF"))
        #expect(!url.lastPathComponent.lowercased().hasSuffix(".pdf.pdf"))
    }
}
