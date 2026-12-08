import Testing
@testable import SnapCore

@Suite struct SendFailureTests {
    @Test func serverRefusalsCarryTheirStatusAndAShortWord() {
        #expect(SendFailure.sign(.http(status: 401, text: "wrong secret"), .de) == "401 SECRET")
        #expect(SendFailure.sign(.http(status: 413, text: "over 12 MB"), .de) == "413 ZU GROSS")
        #expect(SendFailure.sign(.http(status: 413, text: "over 12 MB"), .en) == "413 TOO BIG")
        #expect(SendFailure.sign(.http(status: 405, text: ""), .en) == "405 HTTPS/POST")
        #expect(SendFailure.sign(.http(status: 500, text: ""), .de) == "500 SERVER")
    }

    @Test func aBadBodyIsToldApartByTheServersOwnText() {
        #expect(SendFailure.sign(.http(status: 400, text: "not a JPEG"), .en) == "400 NOT JPEG")
        #expect(SendFailure.sign(.http(status: 400, text: "bad filename"), .en) == "400 FILENAME")
        #expect(SendFailure.sign(.http(status: 400, text: ""), .en) == "400 REQUEST")
    }

    @Test func gitHubsOwnStatusRidesAlong() {
        #expect(SendFailure.sign(.http(status: 502, text: "GitHub answered 401"), .de) == "502·401 GITHUB")
        #expect(SendFailure.sign(.http(status: 502, text: "GitHub answered 403"), .en) == "502·403 GITHUB")
        #expect(SendFailure.sign(.http(status: 502, text: ""), .en) == "502 GITHUB")
    }

    @Test func anUnknownStatusStillShowsItsNumber() {
        #expect(SendFailure.sign(.http(status: 418, text: ""), .en) == "418 SERVER")
        #expect(SendFailure.sign(.http(status: 0, text: ""), .en) == "0 SERVER")
    }

    @Test func transportErrorsShowTheirCode() {
        #expect(SendFailure.sign(.transport(code: -1009), .de) == "-1009 KEIN NETZ")
        #expect(SendFailure.sign(.transport(code: -1009), .en) == "-1009 OFFLINE")
        #expect(SendFailure.sign(.transport(code: -1001), .de) == "-1001 TIMEOUT")
        #expect(SendFailure.sign(.transport(code: -1200), .en) == "-1200 NETWORK")
    }

    @Test func localFailuresHaveOwnNumbers() {
        #expect(SendFailure.sign(.noSecret, .en) == "E01 NO SECRET")
        #expect(SendFailure.sign(.saveFailed, .de) == "E02 SPEICHERN")
        #expect(SendFailure.sign(.badImage, .en) == "E03 IMAGE")
        #expect(SendFailure.sign(.other, .en) == "E00 ERROR")
    }

    @Test func noSignIsLongerThanTheLCDHas() {
        let signs = [SendFailure.sign(.http(status: 502, text: "GitHub answered 401"), .de),
                     SendFailure.sign(.http(status: 413, text: ""), .de),
                     SendFailure.sign(.transport(code: -1009), .de)]
        for s in signs { #expect(s.count <= 16) }
    }

    @Test func onlyGitHubsRefusalOfTheTokenOffersTheTokenPage() {
        #expect(SendFailure.isGitHubTokenRefused(.http(status: 502, text: "GitHub answered 401")))
        #expect(!SendFailure.isGitHubTokenRefused(.http(status: 502, text: "GitHub answered 403")))
        #expect(!SendFailure.isGitHubTokenRefused(.http(status: 401, text: "wrong secret")))
        #expect(!SendFailure.isGitHubTokenRefused(.http(status: 502, text: "")))
        #expect(!SendFailure.isGitHubTokenRefused(.transport(code: -1009)))
        #expect(!SendFailure.isGitHubTokenRefused(.other))
    }

    @Test func theTokenPromptSpeaksBothLanguagesAndPointsAtTheTokensPage() {
        let de = SendFailure.tokenPrompt(.de), en = SendFailure.tokenPrompt(.en)
        #expect(de.title != en.title && de.open != en.open && de.cancel != en.cancel)
        #expect(!de.message.isEmpty && !en.message.isEmpty)
        #expect(SendFailure.tokenPageURL.absoluteString == "https://github.com/settings/personal-access-tokens/18894029")
    }
}
