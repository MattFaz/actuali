import Testing
@testable import Actuali

struct ReceiptImportViewTests {
    /// The tray stops at what one request is sized for, however the photos
    /// arrive.
    @Test func theTrayHoldsAtMostOneRequestsPhotos() {
        #expect(ReceiptImportView.room(besides: 0) == ReceiptPrompt.maxPhotos)
        #expect(ReceiptImportView.room(besides: ReceiptPrompt.maxPhotos - 3) == 3)
        #expect(ReceiptImportView.room(besides: ReceiptPrompt.maxPhotos) == 0)
        #expect(ReceiptImportView.room(besides: ReceiptPrompt.maxPhotos + 2) == 0)
    }
}
