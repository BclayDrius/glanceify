import XCTest
import SwiftUI
@testable import Glanceify

nonisolated final class ClockFacesTests: XCTestCase {
    @MainActor
    private func sentence(_ hour: Int, _ minute: Int, spanish: Bool) -> String {
        let grid = WordClockFace.rows(spanish: spanish)
        return WordClockFace.litCells(hour: hour, minute: minute, spanish: spanish).sorted()
            .map { String(grid[$0 / 11][$0 % 11]) }
            .joined()
    }

    @MainActor
    func testWordClockSentencesSpanish() {
        XCTAssertEqual(sentence(9, 22, spanish: true), "SONLASNUEVEYVEINTE")
        XCTAssertEqual(sentence(1, 45, spanish: true), "SONLASDOSMENOSCUARTO")
        XCTAssertEqual(sentence(12, 40, spanish: true), "ESLAUNAMENOSVEINTE")
        XCTAssertEqual(sentence(10, 35, spanish: true), "SONLASONCEMENOSVEINTICINCO")
        XCTAssertEqual(sentence(1, 0, spanish: true), "ESLAUNA")
        XCTAssertEqual(sentence(12, 30, spanish: true), "SONLASDOCEYMEDIA")
        XCTAssertEqual(sentence(4, 5, spanish: true), "SONLASCUATROYCINCO")
        XCTAssertEqual(sentence(5, 59, spanish: true), "SONLASSEISMENOSCINCO")
    }

    @MainActor
    func testWordClockSentencesEnglish() {
        XCTAssertEqual(WordClockFace.rows(spanish: false).count, 10)
        XCTAssertTrue(WordClockFace.rows(spanish: false).allSatisfy { $0.count == 11 })
        XCTAssertEqual(sentence(9, 22, spanish: false), "ITISTWENTYPASTNINE")
        XCTAssertEqual(sentence(1, 45, spanish: false), "ITISAQUARTERTOTWO")
        XCTAssertEqual(sentence(12, 0, spanish: false), "ITISTWELVEOCLOCK")
        XCTAssertEqual(sentence(10, 35, spanish: false), "ITISTWENTYFIVETOELEVEN")
        XCTAssertEqual(sentence(4, 30, spanish: false), "ITISHALFPASTFOUR")
        XCTAssertEqual(sentence(11, 55, spanish: false), "ITISFIVETOTWELVE")
        XCTAssertEqual(sentence(6, 10, spanish: false), "ITISTENPASTSIX")
        XCTAssertEqual(sentence(10, 2, spanish: false), "ITISTENOCLOCK")
    }

    func testClockConfigSanitize() throws {
        let json = #"{"widgets":{"clock":{"face":"nope","rotateMinutes":0,"rotation":["flip","x","digital"]}}}"#
        let config = try ConfigCodec.decode(Data(json.utf8))
        XCTAssertEqual(config.widgets.clock.face, "digital")
        XCTAssertEqual(config.general.language, "en")
        XCTAssertEqual(try ConfigCodec.decode(Data(#"{"general":{"language":"fr"}}"#.utf8)).general.language, "en")
        XCTAssertEqual(try ConfigCodec.decode(Data(#"{"general":{"language":"es"}}"#.utf8)).general.language, "es")
        XCTAssertEqual(config.widgets.clock.rotateMinutes, 1)
        XCTAssertEqual(config.widgets.clock.rotation, ["digital", "flip"])
        XCTAssertEqual(try ConfigCodec.decode(Data("{}".utf8)).widgets.clock.rotation.count, ClockFaceID.allCases.count)
    }

    /// Writes a PNG of every face when CLOCK_FACE_RENDER_DIR is set (glass is not drawn offscreen).
    @MainActor
    func testRenderFacesForReview() throws {
        guard let dir = ProcessInfo.processInfo.environment["CLOCK_FACE_RENDER_DIR"] else { return }
        ClockFaceKit.drawsGlass = false
        let savedConfig = AppState.shared.config
        AppState.shared.config.widgets.clock.rotate = false
        AppState.shared.config.widgets.clock.face = ClockFaceID.digital.rawValue
        defer {
            ClockFaceKit.drawsGlass = true
            AppState.shared.config = savedConfig
        }
        let sizes: [(String, CGSize, Bool)] = [
            ("escalera", CGSize(width: 1120, height: 344), false),
            ("arco", CGSize(width: 893, height: 433), false),
            ("bento", CGSize(width: 691, height: 558), false),
            ("central", CGSize(width: 369, height: 1039), true),
        ]
        for face in ClockFaceID.allCases {
            for (tag, size, vertical) in sizes {
                let view = Group {
                    switch face {
                    case .burbujas: BubbleClockFace(size: size, vertical: vertical || size.height > size.width * 1.1)
                    case .analogico: GlassAnalogFace(size: size, vertical: vertical)
                    case .palabras: WordClockFace(size: size, vertical: vertical)
                    case .flip: FlipClockFace(size: size, vertical: vertical)
                    case .anillos: RingsClockFace(size: size, vertical: vertical)
                    case .digital:
                        let slot = SlotContext()
                        let _ = slot.variant = vertical ? "vertical" : nil
                        ClockWidget(slot: slot)
                    }
                }
                .frame(width: size.width, height: size.height)
                .background(Color(white: 0.12))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                    XCTFail("render failed for \(face)")
                    continue
                }
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(face.rawValue)-\(tag).png"))
            }
        }
    }
}
