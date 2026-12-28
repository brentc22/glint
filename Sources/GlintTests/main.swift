import CoreGraphics
import ImageIO
import Foundation
import Security
@testable import GlintCore

// Line-buffer stdout so CI logs show which test was running if one hangs.
setvbuf(stdout, nil, _IOLBF, 0)

func kinds(_ text: String) -> [SensitiveMatcher.Kind] { SensitiveMatcher.matches(in: text).map(\.kind) }
func matched(_ text: String) -> [String] { SensitiveMatcher.matches(in: text).map { String(text[$0.range]) } }

print("SensitiveMatcher")
T.test("email") {
    T.equal(matched("mail brent.c+test@vernast.be now"), ["brent.c+test@vernast.be"])
}
T.test("IBAN with valid checksum, spaced or compact") {
    T.equal(kinds("IBAN BE68 5390 0754 7034"), [.iban])
    T.equal(kinds("NL91ABNA0417164300"), [.iban])
}
T.test("IBAN with a wrong checksum is ignored") {
    T.equal(kinds("BE69 5390 0754 7034"), [])
}
T.test("card numbers need a valid Luhn checksum") {
    T.equal(kinds("card 4111 1111 1111 1111"), [.card])
    T.equal(kinds("order 4111 1111 1111 1112"), [])
}
T.test("phone numbers, international and local") {
    T.equal(matched("bel +32 470 12 34 56 of 0470/12.34.56"), ["+32 470 12 34 56", "0470/12.34.56"])
}
T.test("dates, times, prices and versions are not phone numbers") {
    T.equal(kinds("2026-09-24 15:04 € 1.429,57 v2.1.281 build 20312077"), [])
}
T.test("API keys and tokens") {
    T.equal(kinds("OPENAI=sk-proj-abcdEFGH1234ijklMNOP5678qrst"), [.apiKey])
    T.equal(kinds("ghp_abcdefghijklmnopqrstuvwxyz0123456789"), [.apiKey])
    T.equal(kinds("AKIAIOSFODNN7EXAMPLE"), [.apiKey])
    T.equal(kinds("sk_live_51HxYzAbCdEfGhIjKl"), [.apiKey])
}
T.test("JWT") {
    T.equal(kinds("Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NSJ9.abcdefghijklmnop"), [.jwt])
}
T.test("IP address, but not an out-of-range one") {
    T.equal(kinds("host 192.168.1.20"), [.ipAddress])
    T.equal(kinds("999.1.1.1"), [])
}
T.test("overlapping patterns report once") {
    T.equal(SensitiveMatcher.matches(in: "BE68 5390 0754 7034").count, 1)
}

T.test("custom terms: plain words case-insensitive, /regex/ as pattern") {
    let text = "Klant ACME-2291 van Vettenburg bv"
    T.equal(SensitiveMatcher.matches(in: text, customTerms: ["vettenburg"]).map { String(text[$0.range]) }, ["Vettenburg"])
    T.equal(SensitiveMatcher.matches(in: text, customTerms: ["/ACME-\\d+/"]).map { String(text[$0.range]) }, ["ACME-2291"])
    T.equal(SensitiveMatcher.matches(in: text, kinds: [.email], customTerms: ["Vettenburg"]).count, 0, "custom off:")
    T.equal(SensitiveMatcher.matches(in: text, customTerms: ["/[/", "  "]).count, 0, "broken regex and blanks ignored:")
}

T.test("IBAN followed by other text on the line") {
    T.equal(matched("BE68 5390 0754 7034 BIC GKCCBEBB"), ["BE68 5390 0754 7034"])
    T.equal(matched("BE68 5390 0754 7034 KBC"), ["BE68 5390 0754 7034"])
    T.equal(matched("BE68 5390 0754 7034 NL91 ABNA 0417 1643 00"), ["BE68 5390 0754 7034", "NL91 ABNA 0417 1643 00"])
    T.equal(matched("DE89 3704 0044 0532 0130 00 BIC COBADEFF"), ["DE89 3704 0044 0532 0130 00"])
}
T.test("card number followed by its expiry date or CVV") {
    T.equal(matched("4111 1111 1111 1111 12/27"), ["4111 1111 1111 1111"])
    T.equal(matched("4111 1111 1111 1111 123"), ["4111 1111 1111 1111"])
    T.equal(matched("3782 822463 10005 12/27"), ["3782 822463 10005"])
    T.equal(matched("1 5555 5555 5555 4444 12/27"), ["5555 5555 5555 4444"])
}
T.test("a wrong number stays uncovered with text after it, too") {
    T.equal(matched("BE69 5390 0754 7034 BIC GKCCBEBB"), [])
    T.equal(matched("order 4111 1111 1111 1112 12/27"), [])
}
T.test("a labelled password or secret: the value is covered, the label isn't") {
    T.equal(matched("password: hunter2secret"), ["hunter2secret"])
    T.equal(matched("Wachtwoord: geheim!"), ["geheim!"])
    T.equal(matched("DB_PASSWORD=\"two words\""), ["\"two words\""])
    T.equal(matched("AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"), ["wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"])
}
T.test("labelled secrets the way code and forms write them") {
    for (line, value) in [("dbPassword: Xk9mQ2zT7", "Xk9mQ2zT7"), ("PGPASSWORD=Xk9mQ2zT7", "Xk9mQ2zT7"),
                          ("\"accessToken\": \"9f8a7b6c5d4e\"", "\"9f8a7b6c5d4e\""), ("SECRET_KEY_BASE=9f8a7b6c5d4e", "9f8a7b6c5d4e"),
                          ("Authorization: Bearer 9f8a7b6c5d4e", "9f8a7b6c5d4e"), ("\"password\".\"Xk9mQ2zT7\"", "\"Xk9mQ2zT7\""),
                          ("APL_KEY=9f8a7b6c5d4e", "9f8a7b6c5d4e"), ("Password: my dog Rex 2019", "my dog Rex 2019"),
                          ("Password: correct horse battery", "correct horse battery"),
                          ("Password Xk9mQ2zT7", "Xk9mQ2zT7"), ("Secret API key 9f8a7b6c5d4e", "9f8a7b6c5d4e")] {
        T.equal(matched(line), [value], line)
    }
}
T.test("an IBAN from a country without a known length needs only the checksum") {
    T.equal(kinds("HN88CABF00000000000250005469"), [.iban])
}
T.test("ordinary text about passwords and tokens is left alone") {
    T.equal(matched("Forgot your password? Token: expired. Secret: optional-field"), [])
    T.equal(matched("Reset password now"), [])
    T.equal(matched("API key created"), [])
}
T.test("a custom word inside a match doesn't leave the rest readable") {
    let text = "mail jan@acme.com"
    T.equal(SensitiveMatcher.matches(in: text, customTerms: ["acme"]).map { String(text[$0.range]) }, ["jan@acme.com"])
    T.equal(SensitiveMatcher.matches(in: text, customTerms: ["mail jan"]).map { String(text[$0.range]) }, ["mail jan@acme.com"])
}

print("Document")
let white = Renderer.draw(size: CGSize(width: 400, height: 200)) { ctx in
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
}!
T.test("undo and redo restore whole states") {
    var doc = Document(image: white)
    doc.add(Annotation(.rectangle(CGRect(x: 10, y: 10, width: 50, height: 50))))
    doc.add(Annotation(.counter(1, at: CGPoint(x: 100, y: 100))))
    T.equal(doc.annotations.count, 2)
    doc.undo()
    T.equal(doc.annotations.count, 1)
    doc.redo()
    T.equal(doc.annotations.count, 2)
    doc.undo(); doc.undo()
    T.equal(doc.canUndo, false)
    doc.add(Annotation(.line(from: .zero, to: CGPoint(x: 5, y: 5))))
    T.equal(doc.canRedo, false, "a new edit clears redo:")
}
T.test("a no-op change doesn't create an undo step") {
    var doc = Document(image: white)
    doc.apply { _ in }
    T.equal(doc.canUndo, false)
}
T.test("counter numbers continue from the highest") {
    var doc = Document(image: white)
    T.equal(doc.nextCounter, 1)
    doc.add(Annotation(.counter(1, at: .zero)))
    doc.add(Annotation(.counter(4, at: .zero)))
    T.equal(doc.nextCounter, 5)
}
T.test("hit-testing picks the topmost annotation") {
    var doc = Document(image: white)
    let bottom = Annotation(.rectangle(CGRect(x: 0, y: 0, width: 100, height: 100)))
    let top = Annotation(.ellipse(CGRect(x: 20, y: 20, width: 40, height: 40)))
    doc.add(bottom); doc.add(top)
    T.equal(doc.hit(CGPoint(x: 30, y: 30))?.id, top.id)
    T.equal(doc.hit(CGPoint(x: 90, y: 90))?.id, bottom.id)
    T.expect(doc.hit(CGPoint(x: 300, y: 150)) == nil, "empty spot hits nothing")
}
T.test("moving an annotation shifts all of its geometry") {
    let a = Annotation(.arrow(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 3, y: 4))).offset(by: CGSize(width: 10, height: 20))
    T.equal(a.kind, .arrow(from: CGPoint(x: 11, y: 22), to: CGPoint(x: 13, y: 24)))
}

print("Renderer")
func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    var data = [UInt8](repeating: 0, count: 4)
    let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // y-down → CGContext's y-up.
    ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return data
}
T.test("filled rectangle lands where it was drawn, top-left origin") {
    let out = Renderer.render(white, annotations: [Annotation(.filledRectangle(CGRect(x: 0, y: 0, width: 50, height: 20)), color: .black)])!
    T.equal(pixel(out, 10, 10)[0] < 50, true, "inside is black:")
    T.equal(pixel(out, 10, 150)[0], 255, "below is still white:")
}
T.test("the default redaction keeps nothing of what's underneath") {
    // Two different secrets, a box on half pixels: the exports must be identical.
    let area = CGRect(x: 20.5, y: 20.5, width: 300.3, height: 60.4)
    let exports = ["4111 1111", "9876 5432"].map { secret -> CGImage in
        let shot = Renderer.render(white, annotations: [Annotation(.text(secret, at: CGPoint(x: 40, y: 30), size: 30), color: .black)])!
        return Renderer.render(shot, annotations: [RedactStyle.default.annotation(covering: area)])!
    }
    T.equal(RedactStyle.default, .solid)
    T.expect(exports[0].dataProvider?.data == exports[1].dataProvider?.data, "the hidden text changes the export")
}
T.test("pixelate and blur over a solid box show the box, not what it hides") {
    let box = CGRect(x: 20, y: 20, width: 300, height: 60), over = CGRect(x: 0, y: 0, width: 360, height: 100)
    for kind in [Annotation.Kind.pixelate(over), .blur(over)] {
        let exports = ["4111 1111", "9876 5432"].map { secret -> CGImage in
            let shot = Renderer.render(white, annotations: [Annotation(.text(secret, at: CGPoint(x: 40, y: 30), size: 30), color: .black)])!
            return Renderer.render(shot, annotations: [RedactStyle.solid.annotation(covering: box), Annotation(kind)])!
        }
        T.expect(exports[0].dataProvider?.data == exports[1].dataProvider?.data, "\(kind) shows the hidden text")
        T.expect(pixel(exports[0], 150, 50)[0] < 200, "the box still shows (\(pixel(exports[0], 150, 50)[0]))")
        T.equal(pixel(exports[0], 150, 150)[0], 255, "outside is untouched:")
    }
}
T.test("pixelate replaces detail with blocks") {
    // Checkerboard of 2px squares; pixelating averages it to flat grey.
    let checker = Renderer.draw(size: CGSize(width: 100, height: 100)) { ctx in
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        for x in stride(from: 0, to: 100, by: 2) { for y in stride(from: 0, to: 100, by: 2) where (x + y) % 4 == 0 {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
        } }
    }!
    let out = Renderer.render(checker, annotations: [Annotation(.pixelate(CGRect(x: 0, y: 0, width: 100, height: 100)))])!
    let a = pixel(out, 10, 10)[0], b = pixel(out, 11, 10)[0]
    T.equal(a, b, "neighbouring pixels in one block are equal:")
    T.expect(a > 40 && a < 215, "block is a mix, not pure black/white (\(a))")
}
T.test("blur is soft, stays inside its box, and carries no more than the block averages") {
    let checker = Renderer.draw(size: CGSize(width: 200, height: 100)) { ctx in
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        for x in stride(from: 0, to: 200, by: 2) { for y in stride(from: 0, to: 100, by: 2) where (x + y) % 4 == 0 {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
        } }
    }!
    let box = CGRect(x: 0, y: 0, width: 100, height: 100)
    let out = Renderer.render(checker, annotations: [Annotation(.blur(box))])!
    let a = pixel(out, 40, 40)[0], b = pixel(out, 41, 40)[0]
    T.expect(abs(Int(a) - Int(b)) <= 2, "neighbours are smooth (\(a) vs \(b))")
    T.expect(a > 40 && a < 215, "a mix, not the checker (\(a))")
    T.equal(pixel(out, 150, 40), pixel(checker, 150, 40), "outside the box is untouched:")
    // Two sources with the same block averages blur to the same pixels: nothing else gets through.
    let flat = Renderer.draw(size: CGSize(width: 200, height: 100)) { ctx in
        let grid = BlockGrid(checker, box)!
        for row in 0..<grid.rows { for col in 0..<grid.cols {
            let v = CGFloat(grid.cells[(row * grid.cols + col) * 4]) / 255
            ctx.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: 1)); ctx.fill(grid.cellRect(col, row))
        } }
    }!
    let same = Renderer.render(flat, annotations: [Annotation(.blur(box))])!
    T.expect(abs(Int(pixel(same, 40, 40)[0]) - Int(a)) <= 2, "blur of the averages matches the blur of the original (\(pixel(same, 40, 40)[0]) vs \(a))")
}
T.test("spotlight dims outside its box, and two spotlights don't dim each other") {
    let spots = [Annotation(.spotlight(CGRect(x: 10, y: 10, width: 80, height: 80))),
                 Annotation(.spotlight(CGRect(x: 60, y: 60, width: 80, height: 80)))]
    let out = Renderer.render(white, annotations: spots)!
    T.equal(pixel(out, 50, 50)[0], 255, "inside the first:")
    T.equal(pixel(out, 120, 120)[0], 255, "inside the second:")
    T.expect(pixel(out, 300, 150)[0] < 140, "outside is dimmed (\(pixel(out, 300, 150)[0]))")
    let arrowOnTop = Renderer.render(white, annotations: [Annotation(.line(from: CGPoint(x: 290, y: 110), to: CGPoint(x: 330, y: 110)), color: .white, lineWidth: 10)] + spots)!
    T.equal(pixel(arrowOnTop, 310, 110)[0], 255, "marks stay bright over the dim, whatever their order:")
    let redacted = Renderer.render(white, annotations: spots + [Annotation(.pixelate(CGRect(x: 300, y: 100, width: 40, height: 40)))])!
    T.expect(pixel(redacted, 310, 110)[0] < 140, "a redaction outside the spotlight is dimmed too")
    let covered = Renderer.render(white, annotations: [Annotation(.text("secret", at: CGPoint(x: 200, y: 20), size: 40), color: .red),
                                                       Annotation(.filledRectangle(CGRect(x: 190, y: 10, width: 200, height: 70)), color: .black)])!
    T.expect(pixel(covered, 220, 40)[0] < 40, "a black-out drawn over a label still hides it")
    let clear = Renderer.draw(size: CGSize(width: 100, height: 100)) { $0.setFillColor(.white); $0.fill(CGRect(x: 20, y: 20, width: 60, height: 60)) }!
    let lit = Renderer.render(clear, annotations: [Annotation(.spotlight(CGRect(x: 30, y: 30, width: 20, height: 20)))])!
    T.equal(pixel(lit, 5, 5)[3], 0, "transparent margin stays transparent:")
    T.expect(pixel(lit, 70, 70)[0] < 140, "the window itself is dimmed")
}
T.test("crop and backdrop change the output size") {
    let cropped = Renderer.render(white, annotations: [], crop: CGRect(x: 10, y: 10, width: 100, height: 50))!
    T.equal([cropped.width, cropped.height], [100, 50])
    let framed = Renderer.render(white, annotations: [], backdrop: Backdrop(from: .red, to: .blue, padding: 40))!
    T.equal([framed.width, framed.height], [480, 280])
}
T.test("window shadow falls below the window, on a transparent margin") {
    let window = Renderer.draw(size: CGSize(width: 200, height: 100)) { $0.setFillColor(.white); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 100)) }!
    let out = Renderer.windowShadow(window, scale: 1)
    T.equal([out.width, out.height], [296, 196])
    let top = Int(48 * 0.7), below = top + 100
    T.equal(pixel(out, 1, 1)[3], 0, "corner stays transparent:")
    T.equal(pixel(out, 148, top + 50)[0], 255, "window itself is untouched:")
    let above = pixel(out, 148, top - 8)[3], under = pixel(out, 148, below + 8)[3]
    T.expect(under > above, "shadow is heavier below (\(under)) than above (\(above))")
    T.expect(pixel(out, 148, 195)[3] < 20, "and fades out before the bottom edge")
}
T.test("window shadow keeps Display P3") {
    let p3 = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    T.equal(Renderer.windowShadow(p3, scale: 1).colorSpace?.name, CGColorSpace.displayP3)
}
T.test("a backdrop replaces the window shadow instead of stacking on it") {
    let doc = Document(image: white, scale: 1, windowShadow: true)
    T.equal(doc.render()!.width, 496)
    var framed = doc
    framed.apply { $0.backdrop = Backdrop(from: .red, to: .blue, padding: 40) }
    T.equal(framed.render()!.width, 480)
}
T.test("crop copies the pixels instead of keeping the whole source alive") {
    let big = Renderer.draw(size: CGSize(width: 2000, height: 1000)) { $0.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); $0.fill(CGRect(x: 100, y: 100, width: 50, height: 50)) }!
    let base = CFGetRetainCount(big)
    let copy = autoreleasepool { Renderer.crop(big, to: CGRect(x: 100, y: 100, width: 50, height: 50))! }
    T.equal(CFGetRetainCount(big), base, "the source isn't retained by the crop:")
    T.equal([copy.width, copy.height], [50, 50])
    T.equal(pixel(copy, 25, 25), pixel(big, 125, 125), "same pixels as the source:")
}
T.test("crop keeps the source's pixel format, and a full-size crop is the image itself") {
    // ScreenCaptureKit's layout: 8-bit BGRA, no alpha, Display P3.
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    let ctx = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: info)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
    let shot = ctx.makeImage()!
    let piece = Renderer.crop(shot, to: CGRect(x: 8, y: 4, width: 16, height: 8))!
    T.equal(piece.bitmapInfo, shot.bitmapInfo)
    T.equal(piece.colorSpace?.name, CGColorSpace.displayP3)
    T.equal(pixel(piece, 3, 3), pixel(shot, 11, 7), "pixels are exact:")
    T.expect(Renderer.crop(shot, to: CGRect(x: 0, y: 0, width: 64, height: 32)) === shot, "full-size crop returns the image")
}
T.test("arrow shape ends at its tip") {
    let path = Renderer.arrowPath(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 200, y: 0), width: 6)
    T.expect(path.contains(CGPoint(x: 195, y: 0)), "near the tip is filled")
    T.expect(!path.contains(CGPoint(x: 205, y: 0)), "past the tip is empty")
}

print("Stitcher (scrolling capture)")
/// A deterministic "web page": rows of text-like dashes, varying per row.
func page(width: Int, height: Int, seed: UInt64) -> CGImage {
    var rng = seed
    func next() -> UInt64 { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return rng >> 33 }
    return Renderer.draw(size: CGSize(width: width, height: height)) { ctx in
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for y in stride(from: 0, to: height, by: 3) where next() % 3 != 0 {
            var x = Int(next() % 20)
            while x < width - 10 {
                let w = 4 + Int(next() % 40)
                ctx.setFillColor(CGColor(gray: CGFloat(next() % 180) / 255, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: w, height: 2))
                x += w + 3 + Int(next() % 12)
            }
        }
    }!
}
/// What the screen shows with the page scrolled to `offset`, under a sticky header and footer.
func viewport(_ page: CGImage, offset: Int, width: Int, height: Int, header: Int, footer: Int) -> CGImage {
    Renderer.draw(size: CGSize(width: width, height: height)) { ctx in
        let band = page.cropping(to: CGRect(x: 0, y: offset, width: width, height: height - header - footer))!
        Renderer.drawImage(band, in: CGRect(x: 0, y: header, width: width, height: height - header - footer), ctx)
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: header))
        ctx.setFillColor(CGColor(gray: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: height - footer, width: width, height: footer))
        if header > 0 { ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 20, y: 18, width: 90, height: 12)) }  // "logo"
    }!
}
func bytes(_ image: CGImage) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let ctx = CGContext(data: &b, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return b
}
T.test("stitches a page under a sticky header and footer, pixel for pixel") {
    let (w, h, header, footer) = (400, 600, 60, 40)
    let full = page(width: w, height: 3000, seed: 7)
    var stitcher = Stitcher(width: w, height: h)
    var outcomes: [Stitcher.Outcome] = []
    for offset in [0, 0, 120, 260, 400, 555, 700, 701, 900] {
        outcomes.append(stitcher.add(viewport(full, offset: offset, width: w, height: h, header: header, footer: footer)))
    }
    T.equal(outcomes, [.appended(600), .unchanged, .appended(120), .appended(140), .appended(140), .appended(155),
                       .appended(145), .appended(1), .appended(199)])
    let band = h - header - footer
    let expected = viewport(full, offset: 0, width: w, height: 900 + band + header + footer, header: header, footer: footer)
    // Build the expectation from real content: header + page[0 ..< 900+band] + footer.
    let want = Renderer.draw(size: CGSize(width: w, height: header + 900 + band + footer)) { ctx in
        Renderer.drawImage(viewport(full, offset: 0, width: w, height: h, header: header, footer: footer).cropping(to: CGRect(x: 0, y: 0, width: w, height: header))!,
                           in: CGRect(x: 0, y: 0, width: w, height: header), ctx)
        Renderer.drawImage(full.cropping(to: CGRect(x: 0, y: 0, width: w, height: 900 + band))!, in: CGRect(x: 0, y: header, width: w, height: 900 + band), ctx)
        Renderer.drawImage(expected.cropping(to: CGRect(x: 0, y: expected.height - footer, width: w, height: footer))!,
                           in: CGRect(x: 0, y: header + 900 + band, width: w, height: footer), ctx)
    }!
    let got = stitcher.image()!
    T.equal(got.height, header + 900 + band + footer, "height:")
    T.expect(bytes(got) == bytes(want), "stitched pixels differ from the real page")
}
T.test("repetitive lines (logs, tables) stitch at the true offset") {
    // 200 identical "lines" except a small unique mark on the left — like numbered log lines.
    let (w, h, lineHeight) = (500, 400, 20)
    let doc = Renderer.draw(size: CGSize(width: w, height: 200 * lineHeight)) { ctx in
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: 200 * lineHeight))
        for line in 0..<200 {
            let y = line * lineHeight + 6
            for bit in 0..<8 where (line >> bit) & 1 == 1 {   // the "line number": 8 small blocks
                ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 8 + bit * 5, y: y, width: 4, height: 8))
            }
            ctx.setFillColor(CGColor(gray: 0.3, alpha: 1)); ctx.fill(CGRect(x: 60, y: y, width: 400, height: 8))  // same text every line
        }
    }!
    var st = Stitcher(width: w, height: h)
    var offset = 0
    st.add(viewport(doc, offset: 0, width: w, height: h, header: 0, footer: 0))
    for step in [170, 170, 170, 170, 170, 170] {
        offset += step
        T.equal(st.add(viewport(doc, offset: offset, width: w, height: h, header: 0, footer: 0)), .appended(step), "at \(offset):")
    }
    let got = st.image()!
    T.expect(bytes(got) == bytes(doc.cropping(to: CGRect(x: 0, y: 0, width: w, height: offset + h))!), "stitched pixels differ")
}
T.test("a floating button over the content doesn't break matching") {
    let (w, h) = (300, 400)
    let full = page(width: w, height: 3000, seed: 3)
    func frame(_ offset: Int) -> CGImage {
        Renderer.draw(size: CGSize(width: w, height: h)) { ctx in
            Renderer.drawImage(viewport(full, offset: offset, width: w, height: h, header: 0, footer: 0), in: CGRect(x: 0, y: 0, width: w, height: h), ctx)
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.3, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: w - 60, y: h - 70, width: 44, height: 44))
        }!
    }
    var st = Stitcher(width: w, height: h)
    st.add(frame(100))
    T.equal(st.add(frame(250)), .appended(150))
    T.equal(st.add(frame(390)), .appended(140))
}
T.test("scrolling back up or jumping too far is skipped, not glued on") {
    let (w, h) = (300, 400)
    let full = page(width: w, height: 3000, seed: 3)
    var stitcher = Stitcher(width: w, height: h)
    stitcher.add(viewport(full, offset: 0, width: w, height: h, header: 0, footer: 0))
    T.equal(stitcher.add(viewport(full, offset: 100, width: w, height: h, header: 0, footer: 0)), .appended(100))
    T.equal(stitcher.add(viewport(full, offset: 40, width: w, height: h, header: 0, footer: 0)), .lost, "up:")
    T.equal(stitcher.add(viewport(full, offset: 1500, width: w, height: h, header: 0, footer: 0)), .lost, "too far:")
    T.equal(stitcher.add(viewport(full, offset: 250, width: w, height: h, header: 0, footer: 0)), .appended(150), "recovers:")
    T.equal(stitcher.totalHeight, 650)
}

print("TextRecognizer (Vision, on-device)")
T.test("finds an email in rendered text and returns its box") {
    let big = Renderer.draw(size: CGSize(width: 900, height: 200)) { ctx in
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 200))
    }!
    let image = Renderer.render(big, annotations: [
        Annotation(.text("Contact: jan.peeters@example.com", at: CGPoint(x: 40, y: 60), size: 40), color: .black)
    ])!
    let sema = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var regions: [CGRect] = []
    nonisolated(unsafe) var text = ""
    Task.detached {
        text = (try? await TextRecognizer.text(in: image)) ?? ""
        regions = (try? await TextRecognizer.sensitiveRegions(in: image)) ?? []
        sema.signal()
    }
    sema.wait()
    T.expect(text.contains("jan.peeters@example.com"), "OCR read: \(text)")
    T.equal(regions.count, 1)
    if let r = regions.first {
        // The email starts after "Contact: ", so the box must not cover the label.
        T.expect(r.minX > 150 && r.maxX > 500 && r.minY < 110 && r.maxY > 70, "box \(r)")
    }
}

T.test("redacts exactly the six sensitive values on the demo screen") {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../docs/demo-input.png").standardizedFileURL
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return T.expect(false, "missing \(url.path)")
    }
    let sema = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var regions: [CGRect] = []
    Task.detached { regions = (try? await TextRecognizer.sensitiveRegions(in: image)) ?? []; sema.signal() }
    sema.wait()
    // email, phone, IBAN, card, API key, IP — not the name, the plan or the labels.
    T.equal(regions.count, 6)
    // Every value sits in the right-hand column (x ≥ 1100 px at 2×).
    T.expect(regions.allSatisfy { $0.minX > 1000 }, "a label got redacted: \(regions)")
}

T.test("a password in its own column is covered, buttons and headers next to a label aren't") {
    func values(_ row: [(String, CGFloat)]) -> [String] {
        let lines = row.map { TextRecognizer.Line(text: $0.0, frame: CGRect(x: $0.1, y: 100, width: 80, height: 20)) }
        return TextRecognizer.labelledValues(lines).sorted().map { lines[$0].text }
    }
    T.equal(values([("Password", 0), ("hunter2secret", 300)]), ["hunter2secret"])
    T.equal(values([("Wachtwoord:", 0), ("geheim", 300), ("Wijzigen", 500)]), ["geheim"])
    T.equal(values([("Secret API key", 0), ("Xa81kQpL0zR4", 300)]), ["Xa81kQpL0zR4"])
    T.equal(values([("Password", 0), ("Change", 300)]), [], "a button:")
    T.equal(values([("Token", 0), ("Created", 300)]), [], "a table header:")
    T.equal(values([("hunter2secret", 0), ("Password", 300)]), [], "left of the label:")
}
T.test("a password in its own column, read from an image") {
    let image = Renderer.render(Renderer.draw(size: CGSize(width: 1200, height: 200)) { ctx in
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 200))
    }!, annotations: [
        Annotation(.text("Password", at: CGPoint(x: 40, y: 70), size: 36), color: .black),
        Annotation(.text("hunter2secret", at: CGPoint(x: 700, y: 70), size: 36), color: .black),
    ])!
    let sema = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var regions: [CGRect] = []
    Task.detached { regions = (try? await TextRecognizer.sensitiveRegions(in: image)) ?? []; sema.signal() }
    sema.wait()
    T.equal(regions.count, 1)
    T.expect(regions.allSatisfy { $0.minX > 600 }, "covers the value, not the label: \(regions)")
}

print("GIFEncoder")
T.test("encodes a looping GIF with every frame") {
    let frames = (0..<3).map { i in Renderer.draw(size: CGSize(width: 40, height: 30)) { ctx in
        ctx.setFillColor(CGColor(gray: CGFloat(i) / 3, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
    }! }
    guard let data = GIFEncoder.encode(frames, delay: 0.1), let source = CGImageSourceCreateWithData(data as CFData, nil) else {
        return T.expect(false, "no GIF")
    }
    T.equal(CGImageSourceGetCount(source), 3)
    let props = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
    let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
    T.equal(gif?[kCGImagePropertyGIFLoopCount] as? Int, 0, "loops forever:")
    T.expect(GIFEncoder.encode([], delay: 0.1) == nil, "no frames, no GIF")
}

T.test("pieces of one line are joined left to right") {
    let pieces = [
        TextRecognizer.Line(text: "value", frame: CGRect(x: 200, y: 10, width: 80, height: 20)),
        TextRecognizer.Line(text: "Label", frame: CGRect(x: 10, y: 12, width: 60, height: 18)),
        TextRecognizer.Line(text: "Next line", frame: CGRect(x: 10, y: 50, width: 90, height: 20)),
    ]
    T.equal(TextRecognizer.joinRows(pieces), "Label value\nNext line")
}
T.test("tall images are read in overlapping tiles") {
    T.equal(TextRecognizer.tiles(width: 800, height: 900).count, 1)
    let tiles = TextRecognizer.tiles(width: 800, height: 5000)
    T.equal(tiles.first?.minY, 0)
    T.equal(tiles.last?.maxY, 5000, "reaches the bottom:")
    T.expect(zip(tiles, tiles.dropFirst()).allSatisfy { $0.maxY - $1.minY == 80 }, "80 px overlaps")
}

print("HistorySearch")
T.test("text of a redacted or deleted screenshot is forgotten") {
    let (old, new) = (Date(timeIntervalSince1970: 100.1), Date(timeIntervalSince1970: 100.4))
    let texts = [HistorySearch.key(path: "/a.png", modified: old): "secret",
                 HistorySearch.key(path: "/gone.png", modified: old): "secret",
                 HistorySearch.key(path: "/b.png", modified: old): "kept"]
    T.equal(Array(HistorySearch.pruned(texts, files: [("/a.png", new), ("/b.png", old)]).values), ["kept"])
}
T.test("every word must match the name or the text, ignoring case and accents") {
    T.expect(HistorySearch.matches("factuur acme", name: "Glint 2026-09-24.png", text: "Factuur 2291\nACME bv"), "words on two lines")
    T.expect(HistorySearch.matches("cafe", name: "x.png", text: "Café Central"), "accents")
    T.expect(HistorySearch.matches("2026-09", name: "Glint 2026-09-24 at 13.04.12.png", text: nil), "file name, no text yet")
    T.expect(!HistorySearch.matches("factuur zeta", name: "x.png", text: "Factuur 2291"), "one word missing")
    T.expect(HistorySearch.matches("   ", name: "x.png", text: nil), "blank query shows all")
}
T.test("a file edited after capture gets a new cache key") {
    let path = "/tmp/a.png"
    T.expect(HistorySearch.key(path: path, modified: Date(timeIntervalSince1970: 100))
             != HistorySearch.key(path: path, modified: Date(timeIntervalSince1970: 200)), "keys differ")
    T.expect(HistorySearch.key(path: path, modified: Date(timeIntervalSince1970: 100.1))
             != HistorySearch.key(path: path, modified: Date(timeIntervalSince1970: 100.4)), "also within one second")
}

print("Keystroke (recordings)")
T.test("shortcuts and special keys show, typing doesn't") {
    T.equal(Keystroke.label(keyCode: 40, characters: "k", modifiers: [.command, .shift]), "⇧⌘K")
    T.equal(Keystroke.label(keyCode: 8, characters: "c", modifiers: [.control, .option]), "⌃⌥C")
    T.equal(Keystroke.label(keyCode: 36, characters: "\r", modifiers: []), "↩")
    T.equal(Keystroke.label(keyCode: 53, characters: nil, modifiers: []), "esc")
    T.equal(Keystroke.label(keyCode: 49, characters: " ", modifiers: [.command]), "⌘Space")
    T.equal(Keystroke.label(keyCode: 0, characters: "a", modifiers: []), nil, "plain letter:")
    T.equal(Keystroke.label(keyCode: 0, characters: "a", modifiers: [.shift]), nil, "capital letter:")
    T.equal(Keystroke.label(keyCode: 14, characters: "e", modifiers: [.option]), nil, "⌥ for an accent:")
    T.equal(Keystroke.label(keyCode: 49, characters: " ", modifiers: []), nil, "space while typing:")
}

print("S3Signer (upload)")
T.test("matches the AWS SigV4 test suite: get-vanilla") {
    let signer = S3Signer(accessKey: "AKIDEXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
                          region: "us-east-1", service: "service")
    let date = ISO8601DateFormatter().date(from: "2015-08-30T12:36:00Z")!
    let headers = signer.sign(method: "GET", url: URL(string: "https://example.amazonaws.com/")!,
                              payloadHash: S3Signer.sha256Hex(Data()), date: date)
    T.equal(headers["Authorization"], "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, "
            + "SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
}
T.test("matches the S3 documentation example: GET object with a range") {
    let signer = S3Signer(accessKey: "AKIAIOSFODNN7EXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1")
    let date = ISO8601DateFormatter().date(from: "2013-05-24T00:00:00Z")!
    let headers = signer.sign(method: "GET", url: URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!,
                              headers: ["Range": "bytes=0-9"], payloadHash: S3Signer.sha256Hex(Data()), date: date)
    T.expect(headers["Authorization"]?.hasSuffix("SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
             + "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41") == true, headers["Authorization"] ?? "none")
}
T.test("paths with spaces are encoded once") {
    T.equal(S3Signer.canonicalPath(URL(string: "https://x.test/bucket/My%20Shot.png")!), "/bucket/My%20Shot.png")
}
T.test("upload keys are random and don't count up") {
    let a = UploadKey.make(ext: "png"), b = UploadKey.make(ext: "png")
    T.expect(a != b, "two keys differ")
    T.expect(a.hasSuffix(".png") && a.split(separator: "/").last!.count == 20, a)
}

print("FileNaming")
T.test("dated name and unique suffix") {
    let date = ISO8601DateFormatter().date(from: "2026-09-24T13:04:12Z")!
    T.expect(FileNaming.name(for: date).hasPrefix("Glint 2026-09-24 at "), FileNaming.name(for: date))
    T.expect(FileNaming.name(for: date, prefix: "").hasPrefix("2026-09-24 at "), "empty prefix")
    T.expect(FileNaming.name(for: date, prefix: "Bug: login/2").hasPrefix("Bug- login-2 2026"), "unsafe characters replaced")
    let dir = URL(fileURLWithPath: "/tmp/x")
    let taken: Set<String> = ["/tmp/x/a.png", "/tmp/x/a 2.png"]
    T.equal(FileNaming.unique("a.png", in: dir) { taken.contains($0.path) }.lastPathComponent, "a 3.png")
}

print("Updates")
let updateTmp = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("glint-update-tests-\(UUID().uuidString)").resolvingSymlinksInPath()

T.test("versions: tags parse and compare numerically") {
    T.equal(AppVersion("v0.4.0")?.description, "0.4.0")
    T.equal(AppVersion("0.4")?.description, "0.4.0", "missing parts count as 0:")
    T.expect(AppVersion("1.10.0")! > AppVersion("1.9.9")!, "1.10.0 > 1.9.9")
    T.expect(AppVersion("0.5.0")! > AppVersion("0.4.9")!, "0.5.0 > 0.4.9")
    T.expect(AppVersion("0.4.0") == AppVersion("v0.4"), "0.4.0 == v0.4")
    T.equal(AppVersion("2.0.0-beta.1")?.description, "2.0.0", "pre-release suffix dropped:")
}

T.test("versions: what isn't a version is refused") {
    T.expect(AppVersion("latest") == nil, "latest")
    T.expect(AppVersion("1.2.3.4") == nil, "four parts")
    T.expect(AppVersion("1..2") == nil, "empty part")
    T.expect(AppVersion("") == nil, "empty")
}

func releaseJSON(tag: String, prerelease: Bool = false, assets: [String] = ["Glint.zip"]) -> Data {
    let list = assets.map { #"{"name":"\#($0)","browser_download_url":"https://github.com/brentc22/glint/releases/download/v0.5.0/\#($0)"}"# }
    return Data(#"""
    {"tag_name":"\#(tag)","html_url":"https://github.com/brentc22/glint/releases/tag/\#(tag)",
     "body":"- New icon","draft":false,"prerelease":\#(prerelease),"assets":[\#(list.joined(separator: ","))],
     "author":{"login":"brentc22"}}
    """#.utf8)
}

T.test("release: decodes GitHub's releases/latest and finds the zip") {
    let release = try Release.decode(releaseJSON(tag: "v0.5.0", assets: ["checksums.txt", "Glint.zip"]))
    T.equal(release.version, AppVersion("0.5.0"))
    T.equal(release.body, "- New icon")
    T.equal(release.zipURL(appName: "Glint")?.lastPathComponent, "Glint.zip")
    T.expect(release.zipURL(appName: "Stash") == nil, "another app's zip isn't ours")
}

T.test("update policy: only newer, unskipped, final releases") {
    let current = AppVersion("0.4.0")!
    let newer = try Release.decode(releaseJSON(tag: "v0.5.0"))
    let same = try Release.decode(releaseJSON(tag: "v0.4.0"))
    let beta = try Release.decode(releaseJSON(tag: "v0.6.0", prerelease: true))
    T.expect(UpdatePolicy.shouldOffer(newer, current: current, skipped: nil, userInitiated: false), "newer")
    T.expect(!UpdatePolicy.shouldOffer(same, current: current, skipped: nil, userInitiated: true), "same version")
    T.expect(!UpdatePolicy.shouldOffer(beta, current: current, skipped: nil, userInitiated: true), "prerelease")
    T.expect(!UpdatePolicy.shouldOffer(newer, current: current, skipped: "0.5.0", userInitiated: false),
             "a skipped version stays quiet on automatic checks")
    T.expect(UpdatePolicy.shouldOffer(newer, current: current, skipped: "0.5.0", userInitiated: true),
             "but shows when you check yourself")
    T.expect(UpdatePolicy.shouldOffer(newer, current: current, skipped: "0.4.5", userInitiated: false),
             "an older skipped version doesn't hide a newer one")
}

T.test("update policy: only a check you asked for shows an alert") {
    let current = AppVersion("0.4.0")!
    let newer = try Release.decode(releaseJSON(tag: "v0.5.0"))
    let same = try Release.decode(releaseJSON(tag: "v0.4.0"))
    T.equal(UpdatePolicy.outcome(newer, current: current, skipped: nil, userInitiated: false), .surface)
    T.equal(UpdatePolicy.outcome(newer, current: current, skipped: "0.5.0", userInitiated: false), .quiet)
    T.equal(UpdatePolicy.outcome(same, current: current, skipped: nil, userInitiated: false), .quiet)
    T.equal(UpdatePolicy.outcome(newer, current: current, skipped: nil, userInitiated: true), .offer)
    T.equal(UpdatePolicy.outcome(newer, current: current, skipped: "0.5.0", userInitiated: true), .offer)
    T.equal(UpdatePolicy.outcome(same, current: current, skipped: nil, userInitiated: true), .upToDate)
}

T.test("update policy: at most one check a day") {
    let now = Date()
    T.expect(UpdatePolicy.isCheckDue(lastCheck: nil, now: now), "never checked")
    T.expect(!UpdatePolicy.isCheckDue(lastCheck: now.addingTimeInterval(-3600), now: now), "an hour ago")
    T.expect(UpdatePolicy.isCheckDue(lastCheck: now.addingTimeInterval(-25 * 3600), now: now), "25 hours ago")
}

T.test("download URLs: only https on GitHub's hosts") {
    func ok(_ s: String) -> Bool {
        let json = Data(#"{"tag_name":"v1.0.0","html_url":"https://github.com/brentc22/glint","body":null,"draft":false,"prerelease":false,"assets":[{"name":"Glint.zip","browser_download_url":"\#(s)"}]}"#.utf8)
        return (try? Release.decode(json))?.zipURL(appName: "Glint") != nil
    }
    T.expect(ok("https://github.com/brentc22/glint/releases/download/v1/Glint.zip"), "github.com")
    T.expect(ok("https://objects.githubusercontent.com/x/Glint.zip"), "objects host")
    T.expect(!ok("http://github.com/brentc22/glint/releases/download/v1/Glint.zip"), "plain http")
    T.expect(!ok("https://evil.example.com/Glint.zip"), "another host")
    T.expect(!ok("https://github.com.evil.example.com/Glint.zip"), "look-alike host")
    T.expect(!ok("file:///tmp/Glint.zip"), "file URL")
}

/// The designated requirement of any signed code, ad-hoc included (the installer itself
/// only ever uses the running app's certificate-based one).
func anyRequirement(of app: URL) -> SecRequirement? {
    var code: SecStaticCode?
    var req: SecRequirement?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
          SecCodeCopyDesignatedRequirement(code, [], &req) == errSecSuccess else { return nil }
    return req
}

let glintID = "com.brentc22.Glint"
/// A well-formed requirement for Glint's bundle id but a certificate nobody has.
func otherIdentity() -> SecRequirement {
    UpdateInstaller.requirement(fromText: "identifier \"\(glintID)\" and certificate leaf = H\"0123456789abcdef0123456789abcdef01234567\"")!
}

T.test("requirements: built from text, certificate-based only for the running app") {
    T.expect(UpdateInstaller.requirement(fromText: "garbage ((") == nil, "invalid text")
    T.expect(UpdateInstaller.requirementText(otherIdentity())?.contains("certificate leaf") == true, "round trip")
    // The test binary is ad-hoc or unsigned, so there is no certificate to compare against.
    T.expect(UpdateInstaller.runningRequirement() == nil, "an ad-hoc running copy has no usable requirement")
}

/// Builds an ad-hoc signed fake app and zips it the way a release zip is made.
func fakeRelease(in dir: URL, bundleID: String = glintID, version: String = "0.5.0",
                 tamper: Bool = false, appName: String = "Glint.app") throws -> (zip: URL, app: URL) {
    let fm = FileManager.default
    try? fm.removeItem(at: dir)
    let app = dir.appendingPathComponent("build").appendingPathComponent(appName)
    try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    try fm.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/MacOS/Glint").path)
    let info: NSDictionary = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version,
                              "CFBundleExecutable": "Glint", "CFBundlePackageType": "APPL"]
    info.write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
    try UpdateInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    if tamper {
        try Data("tampered".utf8).write(to: app.appendingPathComponent("Contents/MacOS/Glint"))
    }
    let zip = dir.appendingPathComponent("Glint.zip")
    try UpdateInstaller.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path])
    return (zip, app)
}

let updateDir = updateTmp.appendingPathComponent("update")

/// Runs `prepare` on `release`; without `requirement` it requires the fake app's own
/// (ad-hoc) designated requirement, i.e. "the same build".
func prepareError(requirement: SecRequirement? = nil, _ release: () throws -> (zip: URL, app: URL)) -> UpdateError? {
    do {
        let built = try release()
        guard let required = requirement ?? anyRequirement(of: built.app) else { return .command("requirement", status: -1) }
        _ = try UpdateInstaller.prepare(zip: built.zip, in: updateDir, bundleID: glintID,
                                        version: AppVersion("0.5.0")!, requiredRequirement: required)
        return nil
    } catch { return error as? UpdateError }
}

T.test("installer: a signed app with the right id, version and identity is accepted") {
    let built = try fakeRelease(in: updateDir)
    guard let required = anyRequirement(of: built.app) else { T.expect(false, "no requirement"); return }
    let app = try UpdateInstaller.prepare(zip: built.zip, in: updateDir, bundleID: glintID,
                                          version: AppVersion("0.5.0")!, requiredRequirement: required)
    T.equal(app.lastPathComponent, "Glint.app")
}

T.test("installer: another app, another version or a broken signature is refused") {
    T.equal(prepareError { try fakeRelease(in: updateDir, bundleID: "com.example.Evil") },
            .wrongApp(bundleID: "com.example.Evil"))
    T.equal(prepareError { try fakeRelease(in: updateDir, version: "0.4.9") },
            .wrongVersion(found: "0.4.9", expected: "0.5.0"))
    let tampered = prepareError(requirement: otherIdentity()) { try fakeRelease(in: updateDir, tamper: true) }
    if case .invalidSignature = tampered { T.expect(true, "") } else { T.expect(false, "got \(String(describing: tampered))") }
}

T.test("installer: an app signed by a different identity is refused") {
    T.equal(prepareError(requirement: otherIdentity()) { try fakeRelease(in: updateDir) },
            .invalidSignature("signed by a different identity"))
}

/// Zips the entries (a directory each, or a symlink to the given target) as one archive.
func zipOf(_ dirName: String, entries: [String: String?]) throws -> URL {
    let fm = FileManager.default
    let dir = updateTmp.appendingPathComponent(dirName)
    try? fm.removeItem(at: dir)
    let root = dir.appendingPathComponent("root")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    for (name, link) in entries {
        if let link {
            try fm.createSymbolicLink(atPath: root.appendingPathComponent(name).path, withDestinationPath: link)
        } else {
            try fm.createDirectory(at: root.appendingPathComponent(name).appendingPathComponent("Contents"),
                                   withIntermediateDirectories: true)
        }
    }
    let zip = dir.appendingPathComponent("a.zip")
    try UpdateInstaller.run("/usr/bin/ditto", ["-c", "-k", root.path, zip.path])
    return zip
}

func prepareArchiveError(_ zip: URL) -> UpdateError? {
    do {
        _ = try UpdateInstaller.prepare(zip: zip, in: updateTmp.appendingPathComponent("arch"), bundleID: glintID,
                                        version: AppVersion("0.5.0")!, requiredRequirement: otherIdentity())
        return nil
    } catch { return error as? UpdateError }
}

T.test("installer: the archive must hold exactly one real directory named Glint.app") {
    T.equal(prepareArchiveError(try zipOf("a1", entries: ["Other.app": nil])), .noAppInArchive)
    T.equal(prepareArchiveError(try zipOf("a2", entries: ["Glint.app": nil, "Other.app": nil])), .noAppInArchive)
    T.equal(prepareArchiveError(try zipOf("a3", entries: ["Glint.app": "/Applications/Safari.app"])), .noAppInArchive)
    T.equal(prepareArchiveError(try zipOf("a4", entries: ["stuff.txt": "/etc/hosts"])), .noAppInArchive)
}

T.test("installer: an app whose name carries a forged requirement line is refused (regression)") {
    // A check that grepped `codesign -d -r-` output could be fooled by a bundle whose name
    // contains a newline and a `designated => …` line. prepare never reads tool output.
    let legit = try fakeRelease(in: updateDir.appendingPathComponent("legit"))
    guard let required = anyRequirement(of: legit.app), let text = UpdateInstaller.requirementText(required) else {
        T.expect(false, "no requirement"); return
    }
    let evilName = "X\ndesignated => \(text)\nY.app"
    let evil = prepareError(requirement: required) {
        try fakeRelease(in: updateDir.appendingPathComponent("evil"), appName: evilName)
    }
    T.equal(evil, .noAppInArchive)
    // And with the name check out of the picture, validation is Security.framework's call:
    let forged = prepareError(requirement: otherIdentity()) { try fakeRelease(in: updateDir.appendingPathComponent("forged")) }
    T.equal(forged, .invalidSignature("signed by a different identity"))
}

T.test("installer: a failed swap restores and relaunches the old app") {
    let fm = FileManager.default
    let dir = updateTmp.appendingPathComponent("failswap")
    try? fm.removeItem(at: dir)
    let installed = dir.appendingPathComponent("Applications/Glint.app")
    let missing = dir.appendingPathComponent("work/Glint.app")   // never created: the second mv fails
    try fm.createDirectory(at: installed, withIntermediateDirectories: true)
    try fm.createDirectory(at: missing.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: installed.appendingPathComponent("marker"))
    let finished = Process()
    finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try finished.run(); finished.waitUntilExit()
    let script = UpdateInstaller.swapScript(pid: finished.processIdentifier, newApp: missing,
                                            destination: installed, relaunch: false)
    do { try UpdateInstaller.run("/bin/sh", ["-c", script]); T.expect(false, "the script should fail") } catch {}
    T.equal(try String(contentsOf: installed.appendingPathComponent("marker"), encoding: .utf8), "old")
    let real = UpdateInstaller.swapScript(pid: 1, newApp: missing, destination: installed)
    T.equal(real.components(separatedBy: "open '").count - 1, 3, "relaunches after success and after both failures:")
    T.equal(real.components(separatedBy: "--after-update").count - 1, 1, "only the new copy hears it was updated:")
}

T.test("installer: the swap script replaces the app once the old process is gone") {
    let fm = FileManager.default
    let dir = updateTmp.appendingPathComponent("swap it's here")  // a quote in the path, on purpose
    try? fm.removeItem(at: dir)
    let installed = dir.appendingPathComponent("Applications/Glint.app")
    let fresh = dir.appendingPathComponent("work/Glint.app")
    try fm.createDirectory(at: installed, withIntermediateDirectories: true)
    try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: installed.appendingPathComponent("marker"))
    try Data("new".utf8).write(to: fresh.appendingPathComponent("marker"))

    let finished = Process()
    finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try finished.run()
    finished.waitUntilExit()
    let script = UpdateInstaller.swapScript(pid: finished.processIdentifier, newApp: fresh,
                                            destination: installed, relaunch: false)
    try UpdateInstaller.run("/bin/sh", ["-c", script])

    T.equal(try String(contentsOf: installed.appendingPathComponent("marker"), encoding: .utf8), "new")
    T.expect(!fm.fileExists(atPath: fresh.path), "new copy moved, not copied")
    T.expect(!fm.fileExists(atPath: dir.appendingPathComponent("work/previous.app").path), "backup cleaned up")
    T.expect(UpdateInstaller.swapScript(pid: 1, newApp: fresh, destination: installed)
                .contains("--args --after-update"), "relaunch says an update just happened")
}

try? FileManager.default.removeItem(at: updateTmp)

T.finish()
