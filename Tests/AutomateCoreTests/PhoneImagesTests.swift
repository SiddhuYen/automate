import XCTest
@testable import AutomateCore

final class PhoneImagesTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("phone-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("shots"), withIntermediateDirectories: true)
        for name in ["home.png", "shots/menu.jpg", "with space.png", "notes.txt"] {
            try Data([1, 2, 3]).write(to: dir.appendingPathComponent(name))
        }
        try Data().write(to: dir.appendingPathComponent("empty.png"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func url(_ name: String) -> URL { dir.appendingPathComponent(name).resolvingSymlinksInPath() }

    func testAbsoluteAndRelativeImagesAreTakenOut() {
        let md = """
        Here's the new header.

        ![Home, phone width](\(dir.path)/home.png)

        And the menu: ![menu](shots/menu.jpg "open") looks tighter now.
        """
        let (text, images) = PhoneImages.extract(from: md, base: dir)
        XCTAssertEqual(images, [url("home.png"), url("shots/menu.jpg")])
        XCTAssertEqual(text, "Here's the new header.\n\nAnd the menu:  looks tighter now.")
    }

    func testOnlyExistingLocalImageFilesAreSent() {
        let md = """
        ![web](https://example.com/a.png) ![missing](\(dir.path)/nope.png) ![text](\(dir.path)/notes.txt)
        ![empty](\(dir.path)/empty.png) ![data](data:image/png;base64,AAAA) ![rel](home.png)
        """
        let (text, images) = PhoneImages.extract(from: md, base: nil)
        XCTAssertEqual(images, [])
        XCTAssertEqual(text, md) // untouched when nothing is sent
    }

    func testSpacesFileURLsAndRepeats() {
        let md = "![a](<\(dir.path)/with space.png>) ![b](file://\(dir.path)/home.png) ![c](\(dir.path)/home.png)"
        let (_, images) = PhoneImages.extract(from: md, base: nil)
        XCTAssertEqual(images, [url("with space.png"), url("home.png")])
    }

    func testAtMostMaxCount() throws {
        var md = ""
        for i in 0..<(PhoneImages.maxCount + 3) {
            try Data([1]).write(to: dir.appendingPathComponent("s\(i).png"))
            md += "![s](s\(i).png)\n"
        }
        XCTAssertEqual(PhoneImages.extract(from: md, base: dir).images.count, PhoneImages.maxCount)
    }

    func testPhotonAttachmentRequests() {
        let upload = Protobuf.fields(PhotonClient.uploadRequest(Data([9, 8, 7]), fileName: "home.png"))
        XCTAssertEqual(upload.string(1), "home.png")
        XCTAssertEqual(upload.message(2), Data([9, 8, 7]))

        let send = Protobuf.fields(PhotonClient.sendAttachmentRequest(attachmentGuid: "spc-att-1", chatGuid: "any;-;+1555", replyTo: "orig"))
        XCTAssertEqual(send.string(1), "any;-;+1555")
        XCTAssertEqual(send.message(2).flatMap { Protobuf.fields($0).string(2) }, "spc-att-1")
        XCTAssertEqual(send.message(3).flatMap { Protobuf.fields($0).string(1) }, "orig")
        XCTAssertNil(Protobuf.fields(PhotonClient.sendAttachmentRequest(attachmentGuid: "g", chatGuid: "c", replyTo: nil)).message(3))
    }

    func testTelegramMultipartBody() {
        let body = TelegramClient.multipartBody(boundary: "B", fields: ["chat_id": "42"], fileField: "photo",
                                                data: Data("PNG".utf8), fileName: "a\"b.png", mimeType: "image/png")
        XCTAssertEqual(String(decoding: body, as: UTF8.self), """
        --B\r\nContent-Disposition: form-data; name="chat_id"\r\n\r\n42\r\n\
        --B\r\nContent-Disposition: form-data; name="photo"; filename="ab.png"\r\n\
        Content-Type: image/png\r\n\r\nPNG\r\n--B--\r\n
        """)
    }
}
