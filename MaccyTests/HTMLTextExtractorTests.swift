import Darwin
import Foundation
import Testing
@testable import Maccy

struct HTMLTextExtractorTests {
  @Test("Extracts plain text, links, and inline elements")
  func plainTextLinksAndInline() {
    #expect(extract("foo") == "foo")
    #expect(extract("<a href='#'>foo</a>") == "foo")
    #expect(extract("<span>foo</span><span>bar</span>") == "foobar")
    #expect(extract("<b>hello</b> <i>world</i>") == "hello world")
  }

  @Test("Skips unreachable remote image and keeps surrounding text")
  func unreachableRemoteImage() {
    let onlyImage = #"<meta charset="utf-8"><img src="https://192.0.2.1/x.png">"#
    let imageText = extract(onlyImage)
    #expect(imageText == "")
    #expect(imageText?.contains("\u{FFFC}") == false)

    let withText = #"<meta charset="utf-8"><img src="https://192.0.2.1/x.png"><p>hello</p>"#
    let extracted = extract(withText)
    #expect(extracted == "hello")
    #expect(extracted?.contains("\u{FFFC}") == false)
  }

  @Test("Makes zero TCP connections to loopback resources")
  func noNetworkConnections() throws {
    let serverFD = socket(AF_INET, SOCK_STREAM, 0)
    try #require(serverFD >= 0)
    defer { close(serverFD) }

    var reuse: Int32 = 1
    setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")

    let bindResult = withUnsafePointer(to: &addr) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
        bind(serverFD, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    try #require(bindResult == 0)
    try #require(listen(serverFD, 4) == 0)

    var boundAddr = sockaddr_in()
    var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &boundAddr) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
        getsockname(serverFD, sockaddrPointer, &addrLen)
      }
    }
    try #require(nameResult == 0)
    let port = UInt16(bigEndian: boundAddr.sin_port)

    let html = """
      <meta charset="utf-8">
      <link rel="stylesheet" href="http://127.0.0.1:\(port)/a.css">
      <img src="http://127.0.0.1:\(port)/x.png">
      <p>offline</p>
      """

    let start = ContinuousClock.now
    let extracted = extract(html)
    let elapsed = ContinuousClock.now - start

    #expect(extracted == "offline")
    #expect(elapsed < .seconds(1))

    var descriptor = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
    let pollResult = poll(&descriptor, 1, 50)
    #expect(pollResult == 0)
    if pollResult > 0 {
      let accepted = accept(serverFD, nil, nil)
      if accepted >= 0 {
        close(accepted)
      }
    }
  }

  @Test("Returns empty string for Confluence macro HTML without object replacement")
  func confluenceMacroHTML() {
    let html = """
      <meta charset="utf-8">
      <img class="editor-inline-macro" src="https://192.0.2.1/plugins/servlet/confluence/placeholder/macro" \
      data-macro-name="toc" data-macro-id="abc-123" alt="toc">
      """
    let extracted = extract(html)
    #expect(extracted == "")
    #expect(extracted?.contains("\u{FFFC}") == false)
  }

  @Test("Skips ignored elements and HTML comments")
  func skipsIgnoredElementsAndComments() {
    let html = """
      <head><title>Page Title</title><style>.a { color: red; }</style></head>
      <body>
        <!-- secret comment -->
        <script>console.log("nope")</script>
        <noscript>enable js</noscript>
        <template><div>hidden</div></template>
        <p>visible</p>
      </body>
      """
    #expect(extract(html) == "visible")
  }

  @Test("Formats blocks, line breaks, table cells, and preformatted text")
  func layoutFormatting() {
    #expect(extract("<p>one</p><p>two</p>") == "one\ntwo")
    #expect(extract("<div>a</div><div>b</div>") == "a\nb")
    #expect(extract("line1 <br> line2") == "line1\nline2")
    #expect(extract("<table><tr><th>H1</th><th>H2</th></tr><tr><td>A</td><td>B</td></tr></table>") == "H1\tH2\nA\tB")
    let prettyTable = """
      <table>
        <tr>
          <td>A</td>
          <td>B</td>
        </tr>
        <tr>
          <td>C</td>
          <td>D</td>
        </tr>
      </table>
      """
    #expect(extract(prettyTable) == "A\tB\nC\tD")
    #expect(extract("<pre>  a\n    b</pre>") == "  a\n    b")
    #expect(extract("<p>  foo   bar  </p>") == "foo bar")
  }

  @Test("Decodes HTML entities and preserves non-breaking spaces")
  func entities() {
    #expect(extract("&amp; &lt; &gt; &#x1F600;") == "& < > 😀")
    #expect(extract("a&nbsp;b") == "a\u{00A0}b")
  }

  @Test("Handles UTF-8 without meta charset, explicit iso-8859-1, and UTF-16 BOM")
  func encodings() throws {
    #expect(extract("<p>안녕하세요 🚀</p>") == "안녕하세요 🚀")

    let latin1 = try #require(#"<meta charset="iso-8859-1"><p>café</p>"#.data(using: .isoLatin1))
    #expect(HTMLTextExtractor.extractText(from: latin1) == "café")

    let utf16LEPayload = try #require("<p>hello</p>".data(using: .utf16LittleEndian))
    let utf16LE = Data([0xFF, 0xFE]) + utf16LEPayload
    #expect(HTMLTextExtractor.extractText(from: utf16LE) == "hello")

    let utf16BEPayload = try #require("<p>world</p>".data(using: .utf16BigEndian))
    let utf16BE = Data([0xFE, 0xFF]) + utf16BEPayload
    #expect(HTMLTextExtractor.extractText(from: utf16BE) == "world")
  }

  @Test("Handles empty data and deeply nested elements without crashing")
  func emptyAndDeepNesting() {
    #expect(HTMLTextExtractor.extractText(from: Data()) == nil)

    // libxml2 enforces a default parser nesting limit (~256) without HTML_PARSE_HUGE,
    // so 500 levels must not crash or overflow the stack; 200 levels preserves text.
    let safeDepth = 200
    let safeHTML = String(repeating: "<div>", count: safeDepth)
      + "deep"
      + String(repeating: "</div>", count: safeDepth)
    #expect(extract(safeHTML) == "deep")

    let extremeDepth = 500
    let extremeHTML = String(repeating: "<div>", count: extremeDepth)
      + "deep"
      + String(repeating: "</div>", count: extremeDepth)
    let extremeResult = extract(extremeHTML)
    #expect(extremeResult != nil)
    #expect(extremeResult == "" || extremeResult == "deep")
  }

  private func extract(_ html: String) -> String? {
    guard let data = html.data(using: .utf8) else {
      return nil
    }
    return HTMLTextExtractor.extractText(from: data)
  }
}
