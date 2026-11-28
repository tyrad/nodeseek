import Testing
import Foundation
@testable import nodeseek

@MainActor
struct SeekMailWebsiteTests {
    @Test func systemFoldersUseTheWebsiteQueries() {
        #expect(SeekMailDestination.standard.count == 8)
        for folder in SeekMailDestination.standard {
            let query = folder.query(mailbox: 8, offset: 40, search: "example")
            #expect(query["offset"] == "40")
            #expect(query["mailbox_id"] == "8")
            if folder == .sent || folder == .drafts { #expect(query["folder"] == nil) }
            else { #expect(query["folder"] != nil) }
        }
        #expect(SeekMailDestination.sent.path == "sent")
        #expect(SeekMailDestination.drafts.path == "drafts")
        #expect(SeekMailDestination.flagged.query(mailbox: nil, offset: 0, search: "")["folder"] == "flagged")
        #expect(SeekMailDestination.folder(4, "A").query(mailbox: nil, offset: 0, search: "")["folder_id"] == "4")
        #expect(SeekMailDestination.tag(4, "A").query(mailbox: nil, offset: 0, search: "")["tag_id"] == "4")
    }

    @Test func emptyAndUnexpectedResponsesRemainDistinct() throws {
        #expect(try SeekMailSiteSession.records(NSNull()).isEmpty)
        #expect(try SeekMailSiteSession.records(["requests": NSNull()], key: "requests").isEmpty)
        #expect(throws: URLError.self) { try SeekMailSiteSession.records(["error": "unexpected"], key: "requests") }
    }

    @Test func transferUsesSelectedRecipientAndMinutes() {
        let body = SeekMailTransferForm.payload(mailbox: 8, recipient: 21, withMail: false, minutes: 60, reason: "test")
        #expect(body["mailboxId"] as? Int64 == 8)
        #expect(body["toUserId"] as? Int64 == 21)
        #expect(body["transferType"] as? String == "without_mails")
        #expect(body["coolingHours"] as? Int == 60)
        #expect(body["reason"] as? String == "test")
    }
}
