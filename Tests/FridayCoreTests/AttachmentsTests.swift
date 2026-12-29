import Foundation
import Testing

@testable import FridayCore

@Test func fileMentionFormattingMatchesHostGrammar() {
  #expect(FileMention.format("/Users/jaye/.dsh/mobile-inbox/s1/report.pdf") == "@/Users/jaye/.dsh/mobile-inbox/s1/report.pdf")
  #expect(FileMention.format("/Users/jaye/my dir/report final.pdf") == "@\"/Users/jaye/my dir/report final.pdf\"")
  #expect(FileMention.format("lib/ui", directory: true) == "@lib/ui/")
  #expect(FileMention.format("my dir", directory: true) == "@\"my dir/")
  #expect(FileMention.format("bad\"name.pdf") == nil)
  #expect(FileMention.format("bad\nname.pdf") == nil)
  #expect(FileMention.format("") == nil)
}

@Test func fileMentionComposeAndExtractRoundTrip() {
  let paths = [
    "/Users/jaye/.dsh/mobile-inbox/s1/report.pdf",
    "/Users/jaye/.dsh/mobile-inbox/s1/meeting notes.docx",
  ]
  let composed = FileMention.compose(text: "帮我总结这两份文件", filePaths: paths)
  #expect(
    composed == """
      @/Users/jaye/.dsh/mobile-inbox/s1/report.pdf
      @"/Users/jaye/.dsh/mobile-inbox/s1/meeting notes.docx"
      帮我总结这两份文件
      """)
  let extracted = FileMention.extractLeadingFileReferences(from: composed)
  #expect(extracted.paths == paths)
  #expect(extracted.body == "帮我总结这两份文件")

  let filesOnly = FileMention.compose(text: "   ", filePaths: [paths[0]])
  #expect(filesOnly == "@/Users/jaye/.dsh/mobile-inbox/s1/report.pdf")
  let filesOnlyExtracted = FileMention.extractLeadingFileReferences(from: filesOnly)
  #expect(filesOnlyExtracted.paths == [paths[0]])
  #expect(filesOnlyExtracted.body.isEmpty)

  let plain = FileMention.extractLeadingFileReferences(from: "普通消息 @lib/main.dart")
  #expect(plain.paths.isEmpty)
  #expect(plain.body == "普通消息 @lib/main.dart")
}

@Test func localImageRefParsing() {
  let full = LocalImageRef.parse(from: "dsh-local-image:img_abc123?w=1200&h=800")
  #expect(full?.id == "img_abc123")
  #expect(full?.width == 1200)
  #expect(full?.height == 800)
  #expect(full?.aspectRatio == 1.5)

  let noDims = LocalImageRef.parse(from: "dsh-local-image:xyz")
  #expect(noDims?.id == "xyz")
  #expect(noDims?.aspectRatio == nil)

  #expect(LocalImageRef.parse(from: "https://example.com/a.png") == nil)
  #expect(LocalImageRef.parse(from: "dsh-local-image:") == nil)
}

@Test func chatMessageDecodesImagesAndUnavailableImages() throws {
  let json = #"""
    {
      "id": "m1",
      "seq": 10,
      "role": "user",
      "text": "帮我看下截图",
      "images": [
        {
          "mediaType": "image/jpeg",
          "attachmentId": "att-1",
          "name": "photo.jpg",
          "width": 1080,
          "height": 1440,
          "bytes": 123456
        }
      ],
      "unavailableImages": [
        {
          "attachmentId": "att-2",
          "mediaType": "image/png",
          "name": "old.png"
        }
      ]
    }
    """#
  let msg = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
  #expect(msg.images?.count == 1)
  #expect(msg.images?.first?.attachmentId == "att-1")
  #expect(msg.images?.first?.aspectRatio == 0.75)
  #expect(msg.unavailableImages?.count == 1)
  #expect(msg.unavailableImages?.first?.name == "old.png")
}

@Test func markdownParsesStandaloneImageAndRejectsMultiImageLine() {
  let source = """
    下面是一张图：

    ![架构图](dsh-local-image:abc123?w=800&h=600)

    ![a](https://example.com/a.png) and ![b](https://example.com/b.png)
    """
  let blocks = MarkdownBlock.parse(source)
  #expect(
    blocks == [
      .line("下面是一张图："),
      .image(alt: "架构图", url: "dsh-local-image:abc123?w=800&h=600"),
      .line("![a](https://example.com/a.png) and ![b](https://example.com/b.png)"),
    ])
}

@Test func uploadProgressFractionClampsProperly() {
  #expect(UploadProgress(sentBytes: 0, totalBytes: 0).fraction == 1)
  #expect(UploadProgress(sentBytes: 50, totalBytes: 200).fraction == 0.25)
  #expect(UploadProgress(sentBytes: 300, totalBytes: 200).fraction == 1)
}
