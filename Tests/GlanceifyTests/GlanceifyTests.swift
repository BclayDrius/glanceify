import XCTest
import SQLite3
@testable import Glanceify

nonisolated final class GlanceifyTests: XCTestCase {
    @MainActor
    func testLayoutEngineResolveAndNotchCutout() {
        let template = LayoutTemplate(
            id: "test",
            name: "Test",
            order: 1,
            grid: [100, 100],
            background: LayoutTemplate.Background(kind: "grid"),
            areas: [
                LayoutTemplate.Area(widget: "clock", rect: [0, 0, 100, 40], shape: nil, variant: nil),
                LayoutTemplate.Area(widget: "todos", rect: [0, 42, 100, 58], shape: nil, variant: nil),
            ]
        )
        let bounds = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let notch = CGRect(x: 700, y: 0, width: 200, height: 32)
        let resolved = LayoutEngine.resolve(template, in: bounds, safeTop: 32, notchRect: notch, pinned: [:])

        guard let clock = resolved[.clock], let todos = resolved[.todos] else {
            return XCTFail("Expected clock and todos widgets to resolve")
        }
        XCTAssertGreaterThanOrEqual(clock.frame.minY, 32)
        XCTAssertGreaterThan(clock.insetTop, 0, "Expected top widget spanning notch to get a notch recess inset")
        XCTAssertEqual(todos.insetTop, 0)
        XCTAssertGreaterThan(todos.frame.height, 100)
    }

    @MainActor
    func testSQLiteReaderReadsAndRejectsWrites() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gfy-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(tempURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let setupSQL = """
        CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);
        INSERT INTO notes (id, body) VALUES (1, 'hola mundo');
        """
        XCTAssertEqual(sqlite3_exec(db, setupSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        db = nil

        let reader = try SQLiteReader(path: tempURL.path)
        XCTAssertTrue(reader.columns(of: "notes").contains("body"))

        let rows = reader.rows("SELECT id, body FROM notes WHERE id = ?", [1])
        XCTAssertEqual(rows?.count, 1)
        XCTAssertEqual(rows?.first?["id"]?.int, 1)
        XCTAssertEqual(rows?.first?["body"]?.string, "hola mundo")

        // Ensure mutating statements are strictly rejected.
        XCTAssertNil(reader.rows("INSERT INTO notes (id, body) VALUES (2, 'blocked')"))
        XCTAssertNil(reader.rows("DROP TABLE notes"))
    }

    @MainActor
    func testClockModelConversionsAndTimeZone() {
        defer { ClockModel.configuredTimeZoneIdentifier = nil }

        ClockModel.configuredTimeZoneIdentifier = nil
        XCTAssertEqual(ClockModel.timeZone, TimeZone.current)

        ClockModel.configuredTimeZoneIdentifier = "America/New_York"
        XCTAssertEqual(ClockModel.timeZone.identifier, "America/New_York")

        let model = ClockModel.shared
        XCTAssertTrue((1...12).contains(model.hour))
        XCTAssertTrue((0..<60).contains(model.minute))
        XCTAssertTrue(model.period == "AM" || model.period == "PM")
        ClockModel.language = "es"
        XCTAssertTrue(model.period == "a.\u{00A0}m." || model.period == "p.\u{00A0}m.")
        ClockModel.language = "en"
        XCTAssertFalse(model.dateLine.isEmpty)
    }

    @MainActor
    func testAISuggestionEventKeyConsistency() {
        let keyA = AIAgentStore.suggestionEventKey(
            title: "Reunión Técnica",
            dateISO: "2026-11-15T14:30:00-05:00"
        )
        let keyB = AIAgentStore.suggestionEventKey(
            title: "reunion tecnica",
            dateISO: "2026-11-15T14:30:59Z"
        )
        XCTAssertEqual(keyA, keyB)
        XCTAssertFalse(keyA.isEmpty)
    }

    func testLRCParsingAndActiveIndex() {
        let sample = """
        [ar:Queen]
        [ti:Bohemian Rhapsody]
        [00:00.42] Is this the real life?
        [00:04.03][00:12.50] Is this just fantasy?
        [00:07.58] Caught in a landslide
        """
        let lines = MediaStore.parseLRC(sample)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0].text, "Is this the real life?")
        XCTAssertEqual(lines[0].time ?? -1, 0.42, accuracy: 0.01)
        XCTAssertEqual(lines[1].text, "Is this just fantasy?")
        XCTAssertEqual(lines[2].text, "Caught in a landslide")
        XCTAssertEqual(lines[3].time ?? -1, 12.50, accuracy: 0.01)

        let lyrics = TrackLyrics(trackKey: "yt:test", lines: lines, isSynced: true, source: "LRCLIB", duration: 60)
        XCTAssertNil(lyrics.activeIndex(at: 0.0))
        XCTAssertEqual(lyrics.activeIndex(at: 0.45), 0)
        XCTAssertEqual(lyrics.activeIndex(at: 5.0), 1)
        XCTAssertEqual(lyrics.activeIndex(at: 8.0), 2)
        XCTAssertEqual(lyrics.activeIndex(at: 13.0), 3)
    }

    func testPlainLyricsDivisionAndActiveLookup() {
        let plain = """
        Primera línea corta
        Segunda línea un poco más larga para ponderar
        Tercera línea final
        """
        let lines = MediaStore.dividePlainLyrics(plain, duration: 100.0)
        XCTAssertEqual(lines.count, 3)
        XCTAssertNotNil(lines[0].time)
        XCTAssertLessThan(lines[0].time!, lines[1].time!)
        XCTAssertLessThan(lines[1].time!, lines[2].time!)

        let lyrics = TrackLyrics(trackKey: "track:test", lines: lines, isSynced: false, source: "YouTube Music", duration: 100.0)
        XCTAssertNil(lyrics.activeIndex(at: 0.5))
        XCTAssertEqual(lyrics.activeIndex(at: lines[1].time! + 0.1), 1)
        XCTAssertEqual(lyrics.activeIndex(at: 98.0), 2)
    }

    func testCleanTrackMetadataForYouTubeTitles() {
        let touhou = MediaStore.cleanTrackMetadata(
            title: "【東方ボーカル】 Yonder Voice - 決別の旅 【Subbed】",
            artist: "Mayumi Sugihara"
        )
        XCTAssertEqual(touhou.title, "決別の旅")
        XCTAssertEqual(touhou.artist, "Yonder Voice")

        let mv = MediaStore.cleanTrackMetadata(
            title: "OHO・SHI・KA・TSU(Vo:あやぽんず＊,あよ)/森羅万象 (BSフジ『二次元領域拡大通信』)【Music Video】",
            artist: "森羅万象/Shinra-Bansho"
        )
        XCTAssertEqual(mv.title, "OHO・SHI・KA・TSU")
        XCTAssertEqual(mv.artist, "森羅万象")
    }

    func testStrictSameTrackAndFormatDuration() {
        XCTAssertFalse(MediaStore.strictSameTrack(
            "【東方】 Touhou PV - Song One (Music Video)",
            "【東方】 Touhou PV - End of Daylight PV Compilation"
        ))
        XCTAssertTrue(MediaStore.strictSameTrack(
            "Bohemian Rhapsody",
            "Bohemian Rhapsody (Remastered 2011)"
        ))
        XCTAssertEqual(MediaStore.formatDuration(0), "0:00")
        XCTAssertEqual(MediaStore.formatDuration(125), "2:05")
        XCTAssertEqual(MediaStore.formatDuration(3661), "1:01:01")
    }

    func testIntelligentCleaningCreditsFilteringAndTimeAdaptation() {
        let touhouPV = MediaStore.cleanTrackMetadata(
            title: "【東方】 Touhou PV - End of Daylight PV Compilation (with English Subs and Lyrics)",
            artist: "RagnarokDS"
        )
        XCTAssertEqual(touhouPV.title, "End of Daylight")
        XCTAssertFalse(MediaStore.titlesRoughlyMatch(touhouPV.title, "Till the End of Time (Acoustic Version)"))
        XCTAssertTrue(MediaStore.titlesRoughlyMatch(touhouPV.title, "END OF DAYLIGHT"))

        let bracketDuo = MediaStore.cleanTrackMetadata(
            title: "【幽閉サテライト】 【Daichi ni Saku MERODII】",
            artist: "Thanh Phong"
        )
        XCTAssertEqual(bracketDuo.artist, "幽閉サテライト")
        XCTAssertEqual(bracketDuo.title, "Daichi ni Saku MERODII")

        let lrcWithCredits = """
        [00:00.000] 作词 : Haruka
        [00:01.000] 作曲 : ZUN
        [00:30.000] 日が沈む 全て終わる
        [01:00.000] この先は 闇の力
        """
        let parsed = MediaStore.parseLRC(lrcWithCredits)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].text, "日が沈む 全て終わる")

        let adapted = MediaStore.adaptLyricsTiming(parsed, sourceDuration: 200.0, targetDuration: 220.0)
        XCTAssertEqual(adapted[0].time ?? 0, 33.0, accuracy: 0.01)
        XCTAssertEqual(adapted[1].time ?? 0, 66.0, accuracy: 0.01)
    }

    func testTodoTagStrippingAndPriorityDetection() {
        XCTAssertTrue(AIAgentStore.isIATagged("[IA] Revisar correo"))
        XCTAssertTrue(AIAgentStore.isIATagged("[PRIORITARIO] [IA] Revisar correo"))
        XCTAssertFalse(AIAgentStore.isIATagged("Comprar leche"))

        XCTAssertTrue(AIAgentStore.isPriorityTagged("[PRIORITARIO] Pagar servidor"))
        XCTAssertTrue(AIAgentStore.isPriorityTagged("[IA] [prioritario] Pagar servidor"))
        XCTAssertFalse(AIAgentStore.isPriorityTagged("[IA] Organizar descargas"))

        XCTAssertEqual(AIAgentStore.stripIATag("[IA] Hacer deploy"), "Hacer deploy")
        XCTAssertEqual(AIAgentStore.stripIATag("ia: Hacer deploy"), "Hacer deploy")
        XCTAssertEqual(AIAgentStore.stripPriorityTag("[IA] [PRIORITARIO] Pagar servidor"), "[IA] Pagar servidor")
        XCTAssertEqual(AIAgentStore.cleanTodoTitle("[IA] [PRIORITARIO] Pagar servidor"), "Pagar servidor")
    }

    func testTodoSimilarityAndTokenExtraction() {
        let tokens = AIAgentStore.significantTokens("[IA] Revisar cambios en PR de glanceify")
        XCTAssertTrue(tokens.contains("cambios"))
        XCTAssertTrue(tokens.contains("pr"))
        XCTAssertTrue(tokens.contains("dashboard"))
        XCTAssertFalse(tokens.contains("ia"))
        XCTAssertFalse(tokens.contains("revisar"))

        XCTAssertTrue(AIAgentStore.areTodosSimilar(
            titleA: "Revisar PR de glanceify",
            titleB: "[IA] Revisar cambios en PR glanceify"
        ))
        XCTAssertTrue(AIAgentStore.areTodosSimilar(
            titleA: "Enviar factura a Carlos",
            titleB: "Mandar factura pendiente a Carlos"
        ))
        XCTAssertFalse(AIAgentStore.areTodosSimilar(
            titleA: "Llamar al doctor",
            titleB: "Llamar al dentista"
        ))
    }

    func testTodoFulfilledByGitRepos() {
        let cleanRepo = [
            "glanceify [main...origin/main]: limpio · últimos commits: feat: agregar letras sincronizadas (5 minutes ago) | fix hover (2 hours ago)"
        ]
        let dirtyRepo = [
            "glanceify [main]: 3 cambios sin commit (M Sources/App.swift) · últimos commits: init (2 days ago)"
        ]

        XCTAssertTrue(AIAgentStore.isTodoFulfilledByGitRepos(
            title: "[IA] Hacer commit de cambios en glanceify",
            gitRepos: cleanRepo
        ))
        XCTAssertFalse(AIAgentStore.isTodoFulfilledByGitRepos(
            title: "[IA] Hacer commit de cambios en glanceify",
            gitRepos: dirtyRepo
        ))
        XCTAssertTrue(AIAgentStore.isTodoFulfilledByGitRepos(
            title: "[IA] Agregar letras sincronizadas en glanceify",
            gitRepos: cleanRepo
        ))
        XCTAssertFalse(AIAgentStore.isTodoFulfilledByGitRepos(
            title: "[IA] Configurar OAuth de Gmail en glanceify",
            gitRepos: cleanRepo
        ))
    }

    func testTodoPriorityEscalationTimeframeAndRules() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        // Normal reminder without due date must NEVER escalate to priority just for sitting unattended.
        for hours in [1.0, 24.0, 72.0] {
            let normal = TodoItem(
                id: "n-\(hours)",
                title: "Comprar café en grano",
                due: nil,
                notes: nil,
                isCompleted: false,
                completionDate: nil,
                isPriority: false,
                createdAt: now.addingTimeInterval(-hours * 3600),
                isReviewed: false
            )
            XCTAssertFalse(
                TodoCurator.shouldEscalateToPriority(normal, now: now, sightings: 5),
                "Normal reminder at \(hours)h should stay normal priority"
            )
        }

        // Imminent due date (<= 24h) should escalate; far due date (72h) should wait.
        let dueSoon = TodoItem(
            id: "d-soon",
            title: "Enviar declaración mensual",
            due: now.addingTimeInterval(20 * 3600),
            createdAt: now.addingTimeInterval(-3600)
        )
        let dueLater = TodoItem(
            id: "d-later",
            title: "Enviar declaración mensual",
            due: now.addingTimeInterval(72 * 3600),
            createdAt: now.addingTimeInterval(-3600)
        )
        XCTAssertTrue(TodoCurator.shouldEscalateToPriority(dueSoon, now: now, sightings: 1))
        XCTAssertFalse(TodoCurator.shouldEscalateToPriority(dueLater, now: now, sightings: 1))

        // Urgent keyword without due date requires both age >= 48h AND sightings >= 3.
        let urgentYoung = TodoItem(
            id: "u-12",
            title: "Pagar factura pendiente",
            createdAt: now.addingTimeInterval(-12 * 3600)
        )
        let urgentMature = TodoItem(
            id: "u-48",
            title: "Pagar factura pendiente",
            createdAt: now.addingTimeInterval(-49 * 3600)
        )
        XCTAssertFalse(TodoCurator.shouldEscalateToPriority(urgentYoung, now: now, sightings: 4))
        XCTAssertFalse(TodoCurator.shouldEscalateToPriority(urgentMature, now: now, sightings: 2))
        XCTAssertTrue(TodoCurator.shouldEscalateToPriority(urgentMature, now: now, sightings: 3))

        // Reviewed reminders must not be escalated automatically.
        var reviewed = urgentMature
        reviewed.isReviewed = true
        XCTAssertFalse(TodoCurator.shouldEscalateToPriority(reviewed, now: now, sightings: 5))
    }

    func testBrowserPlayingTabMatchesNowPlayingOverSelected() {
        let pausedSelected = BrowserTabCandidate(
            id: "tab:1",
            url: "https://www.youtube.com/watch?v=paused",
            title: "Podcast Paused",
            artist: "Channel A",
            source: "YouTube",
            isVideo: true,
            windowIndex: 1,
            tabIndex: 1,
            isSelected: true,
            lastAccessed: 100
        )
        let playingBackground = BrowserTabCandidate(
            id: "tab:2",
            url: "https://music.youtube.com/watch?v=rhapsody",
            title: "Bohemian Rhapsody",
            artist: "Queen",
            source: "YouTube Music",
            isVideo: false,
            windowIndex: 1,
            tabIndex: 2,
            isSelected: false,
            lastAccessed: 90
        )
        let tabs = [pausedSelected, playingBackground]

        XCTAssertEqual(
            BrowserTabProber.playingTabIndex(in: tabs, nowPlayingTitle: "Queen - Bohemian Rhapsody", isAudioActive: true),
            1
        )
        XCTAssertEqual(
            BrowserTabProber.playingTabIndex(in: tabs, nowPlayingTitle: "Unrelated Stream", isAudioActive: true),
            0
        )
        XCTAssertNil(
            BrowserTabProber.playingTabIndex(in: tabs, nowPlayingTitle: "Queen - Bohemian Rhapsody", isAudioActive: false)
        )
    }

    func testFirefoxStorageUnsnappyAndStructuredCloneDecode() throws {
        // Test Snappy literal + copy backreference: "abcdabcd"
        let snappyBackref = Data([0x08, (3 << 2) | 0, 0x61, 0x62, 0x63, 0x64, ((4 - 4) << 2) | 1, 0x04])
        XCTAssertEqual(try FirefoxStorage.unsnappy(snappyBackref), Data("abcdabcd".utf8))

        // Test malformed Snappy backreference throws
        XCTAssertThrowsError(try FirefoxStorage.unsnappy(Data([0x08, 0x01, 0x10])))

        // Construct SpiderMonkey structured clone object { "msg": "hola" } (48 bytes = 6 x 8-byte words)
        func le64(low: UInt32, high: UInt32) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 8)
            for i in 0..<4 { bytes[i] = UInt8((low >> (8 * i)) & 0xFF) }
            for i in 0..<4 { bytes[4 + i] = UInt8((high >> (8 * i)) & 0xFF) }
            return bytes
        }
        var raw = Data()
        raw.append(contentsOf: le64(low: 0, high: 0xFFFF_0008))                  // JS object start
        raw.append(contentsOf: le64(low: 0x8000_0003, high: 0xFFFF_0004))        // Latin1 string len 3
        raw.append(contentsOf: Array("msg".utf8) + [0, 0, 0, 0, 0])              // padded to 8 bytes
        raw.append(contentsOf: le64(low: 0x8000_0004, high: 0xFFFF_0004))        // Latin1 string len 4
        raw.append(contentsOf: Array("hola".utf8) + [0, 0, 0, 0])                // padded to 8 bytes
        raw.append(contentsOf: le64(low: 0, high: 0xFFFF_0013))                  // JS object end

        var compressed = Data([UInt8(raw.count), UInt8(((raw.count - 1) << 2) | 0)])
        compressed.append(raw)

        let decompressed = try FirefoxStorage.unsnappy(compressed)
        XCTAssertEqual(decompressed, raw)
        let decoded = try FirefoxStorage.decode(decompressed)
        XCTAssertEqual(decoded["msg"]?.string, "hola")
    }

    func testTypedStreamFirstStringExtraction() {
        var shortBlob = Data([0x04, 0x0B])
        shortBlob.append(Data("streamtyped".utf8))
        shortBlob.append(Data("NSString".utf8))
        shortBlob.append(contentsOf: [0x2B, 0x04])
        shortBlob.append(Data("Hola".utf8))
        XCTAssertEqual(TypedStream.firstString(in: shortBlob), "Hola")

        let payload = String(repeating: "a", count: 144)
        var longBlob = Data([0x04, 0x0B])
        longBlob.append(Data("streamtyped".utf8))
        longBlob.append(Data("NSMutableString".utf8))
        longBlob.append(contentsOf: [0x01, 0x2B, 0x81, 0x90, 0x00])
        longBlob.append(Data(payload.utf8))
        XCTAssertEqual(TypedStream.firstString(in: longBlob), payload)

        XCTAssertNil(TypedStream.firstString(in: Data("not-a-stream".utf8)))
    }

    func testConfigCodecMigrationAndSanitize() throws {
        let legacyJSON = """
        {
          "version": 1,
          "widgets": {
            "enabled": ["clock"],
            "metrics": { "sampleSeconds": 0.05 }
          },
          "appearance": {
            "cardOpacity": 5.0,
            "background": { "fps": 999 }
          }
        }
        """
        let decoded = try ConfigCodec.decode(Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.version, 2)
        XCTAssertTrue(decoded.widgets.enabled.contains("clock"))
        XCTAssertTrue(decoded.widgets.enabled.contains("media"))
        XCTAssertEqual(decoded.widgets.metrics.sampleSeconds, 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded.appearance.cardOpacity, 0.95, accuracy: 0.001)
        XCTAssertEqual(decoded.appearance.background.fps, 120, accuracy: 0.001)
    }

    func testCulpritTrackerStableAndRisingAttribution() {
        let tracker = CulpritTracker()
        let cool = tracker.record(time: 0, duration: 5, cpuTemperature: 45, apps: [("com.apple.Finder", 0.5)]) { $0 }
        XCTAssertEqual(cool, .stable)

        _ = tracker.record(time: 10, duration: 10, cpuTemperature: 55, apps: [("com.heavy.app", 40.0), ("com.other", 5.0)]) { $0 }
        _ = tracker.record(time: 20, duration: 10, cpuTemperature: 66, apps: [("com.heavy.app", 45.0), ("com.other", 5.0)]) { $0 }
        let trend = tracker.record(
            time: 30,
            duration: 10,
            cpuTemperature: 76,
            apps: [("com.heavy.app", 50.0), ("com.other", 5.0)]
        ) { key in
            key == "com.heavy.app" ? "HeavyApp" : key
        }

        if case .rising(let culprit) = trend {
            XCTAssertEqual(culprit.app.key, "com.heavy.app")
            XCTAssertEqual(culprit.app.name, "HeavyApp")
            XCTAssertGreaterThanOrEqual(culprit.share, 0.8)
            XCTAssertGreaterThan(culprit.app.value, 1.5)
        } else {
            XCTFail("Expected .rising thermal trend, got \(trend)")
        }
    }

    func testMessagesChatKeyUsesHandleAndDeductsLocalReads() {
        let now = Date()
        let carlosWork = UnreadMessage(
            id: "m1",
            service: .whatsapp,
            sender: "Carlos",
            group: nil,
            text: "Revisión",
            handle: "15551110001@s.whatsapp.net",
            date: now,
            unreadInChat: 4
        )
        let carlosPersonal = UnreadMessage(
            id: "m2",
            service: .whatsapp,
            sender: "Carlos",
            group: nil,
            text: "Cena",
            handle: "15551110002@s.whatsapp.net",
            date: now,
            unreadInChat: 2
        )
        let carlosWorkSecond = UnreadMessage(
            id: "m3",
            service: .whatsapp,
            sender: "Carlos",
            group: nil,
            text: "Adjunto",
            handle: "15551110001@s.whatsapp.net",
            date: now.addingTimeInterval(1),
            unreadInChat: 4
        )

        XCTAssertNotEqual(MessagesStore.chatKey(for: carlosWork), MessagesStore.chatKey(for: carlosPersonal))
        XCTAssertEqual(MessagesStore.chatKey(for: carlosWork), MessagesStore.chatKey(for: carlosWorkSecond))

        let locallyReadIDs: Set<String> = ["m1", "m2"]
        let count = MessagesStore.computeUnreadCount(
            allMessages: [carlosWork, carlosWorkSecond, carlosPersonal],
            service: .whatsapp
        ) { msg in
            !locallyReadIDs.contains(msg.id)
        }
        // carlosPersonal ("m2") has 0 visible -> 0; carlosWork has 2 total, 1 locally read, unreadInChat=4 -> 4 - 1 = 3.
        XCTAssertEqual(count, 3)
    }

    @MainActor
    func testJarvisSpeechSentenceParsing() {
        let speaker = JarvisSpeaker(onSpeakingChange: { _ in })
        speaker.speak("Good morning, sir. Systems are online. You have 2 pending items.")
        XCTAssertEqual(speaker.currentSentences.count, 3)
        XCTAssertEqual(speaker.currentSentences[0].text, "Good morning, sir.")
        XCTAssertTrue(speaker.currentSentences[0].words.contains("morning"))
        XCTAssertFalse(speaker.currentSentences[0].wordRanges.isEmpty)
        speaker.stop()
    }

    @MainActor
    func testJarvisBriefingKindAndAutoReturnState() {
        let ai = AIAgentStore.shared
        XCTAssertEqual(ai.activeBriefingKind, .dailyBriefing)
        ai.cancelAutoReturn()
        XCTAssertEqual(ai.autoReturnSecondsRemaining, 0)
    }

    func testCalendarMetadataEncodingAndParsing() {
        // 1. Unapproved normal suggestion round-trip
        let sugTitle = CalendarIntelligence.encodeTitle("Revisión de diseño", isAISuggestion: true)
        let sugNotes = CalendarIntelligence.encodeNotes("Confirmar horarios por correo", isAIAdded: true, isAISuggestion: true, isPriority: false, source: "correo")
        XCTAssertEqual(sugTitle, "[Sugerencia IA] Revisión de diseño")
        let parsedSug = CalendarIntelligence.parseEventMetadata(title: sugTitle, notes: sugNotes)
        XCTAssertEqual(parsedSug.displayTitle, "Revisión de diseño")
        XCTAssertEqual(parsedSug.displayNotes, "Confirmar horarios por correo")
        XCTAssertTrue(parsedSug.isAISuggestion)
        XCTAssertTrue(parsedSug.isAIAdded)
        XCTAssertFalse(parsedSug.isPriority)
        XCTAssertEqual(parsedSug.source, "correo")

        // 2. Unapproved priority suggestion round-trip
        let prioSugTitle = CalendarIntelligence.encodeTitle("Entrega final contrato", isAISuggestion: true)
        let prioSugNotes = CalendarIntelligence.encodeNotes("Fecha límite antes de las 5pm", isAIAdded: true, isAISuggestion: true, isPriority: true, source: "mensajes")
        let parsedPrioSug = CalendarIntelligence.parseEventMetadata(title: prioSugTitle, notes: prioSugNotes)
        XCTAssertEqual(parsedPrioSug.displayTitle, "Entrega final contrato")
        XCTAssertEqual(parsedPrioSug.displayNotes, "Fecha límite antes de las 5pm")
        XCTAssertTrue(parsedPrioSug.isAISuggestion)
        XCTAssertTrue(parsedPrioSug.isAIAdded)
        XCTAssertTrue(parsedPrioSug.isPriority)
        XCTAssertEqual(parsedPrioSug.source, "mensajes")

        // 3. Confirmed AI event (approved)
        let confTitle = CalendarIntelligence.encodeTitle("Entrega final contrato", isAISuggestion: false)
        let confNotes = CalendarIntelligence.encodeNotes(parsedPrioSug.displayNotes, isAIAdded: true, isAISuggestion: false, isPriority: parsedPrioSug.isPriority, source: parsedPrioSug.source)
        XCTAssertEqual(confTitle, "Entrega final contrato")
        let parsedConf = CalendarIntelligence.parseEventMetadata(title: confTitle, notes: confNotes)
        XCTAssertFalse(parsedConf.isAISuggestion)
        XCTAssertTrue(parsedConf.isAIAdded)
        XCTAssertTrue(parsedConf.isPriority)
        XCTAssertEqual(parsedConf.source, "mensajes")

        // 4. Legacy AI note formats
        let legacyAuto = CalendarIntelligence.parseEventMetadata(
            title: "Cita veterinaria EconoVet",
            notes: "Agregado automáticamente por IA (mensajes): Reunión agendada por Ketlin"
        )
        XCTAssertTrue(legacyAuto.isAIAdded)
        XCTAssertFalse(legacyAuto.isAISuggestion)
        XCTAssertEqual(legacyAuto.source, "mensajes")
        XCTAssertEqual(legacyAuto.displayNotes, "Reunión agendada por Ketlin")

        let legacySuggested = CalendarIntelligence.parseEventMetadata(
            title: "Revisión de caso",
            notes: "Sugerido por IA (correo): Vence pronto"
        )
        XCTAssertTrue(legacySuggested.isAIAdded)
        XCTAssertTrue(legacySuggested.isAISuggestion)
        XCTAssertEqual(legacySuggested.source, "correo")
        XCTAssertEqual(legacySuggested.displayNotes, "Vence pronto")

        // 5. User-created priority event (not AI)
        let userPrioNotes = CalendarIntelligence.encodeNotes("Llevar documentos", isAIAdded: false, isAISuggestion: false, isPriority: true)
        let parsedUserPrio = CalendarIntelligence.parseEventMetadata(title: "Trámite bancario", notes: userPrioNotes)
        XCTAssertFalse(parsedUserPrio.isAIAdded)
        XCTAssertFalse(parsedUserPrio.isAISuggestion)
        XCTAssertTrue(parsedUserPrio.isPriority)
        XCTAssertEqual(parsedUserPrio.displayNotes, "Llevar documentos")

        // 6. Priority resolution
        XCTAssertTrue(CalendarIntelligence.resolvePriority(explicit: true, title: "Café", reason: nil))
        XCTAssertTrue(CalendarIntelligence.resolvePriority(explicit: nil, title: "Fecha límite pago SUNAT", reason: nil))
        XCTAssertFalse(CalendarIntelligence.resolvePriority(explicit: false, title: "Charla informal", reason: "Cuando haya tiempo"))
    }

    func testCalendarSmartAdaptiveReminders() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        // Far priority deadline (> 3 days): 3 alarms with 48h, 24h, 3h
        let farStart = now.addingTimeInterval(4 * 86_400)
        let farDeadlineAlarms = CalendarIntelligence.smartAlarmMinutes(
            start: farStart,
            end: farStart.addingTimeInterval(3600),
            isAllDay: false,
            title: "Fecha límite entrega proyecto",
            notes: nil,
            isPriority: true,
            isAISuggestion: false,
            now: now
        )
        XCTAssertEqual(farDeadlineAlarms, [2880, 1440, 180])

        // Far normal suggestion (> 3 days): 2 alarms [1440, 60]
        let farNormalSugAlarms = CalendarIntelligence.smartAlarmMinutes(
            start: farStart,
            end: farStart.addingTimeInterval(2700),
            isAllDay: false,
            title: "Revisar avances con equipo",
            notes: nil,
            isPriority: false,
            isAISuggestion: true,
            now: now
        )
        XCTAssertEqual(farNormalSugAlarms, [1440, 60])

        // Far normal in-person appointment (cita): 2 alarms [120, 30]
        let farCitaAlarms = CalendarIntelligence.smartAlarmMinutes(
            start: farStart,
            end: farStart.addingTimeInterval(3600),
            isAllDay: false,
            title: "Cita veterinaria EconoVet",
            notes: nil,
            isPriority: false,
            isAISuggestion: false,
            now: now
        )
        XCTAssertEqual(farCitaAlarms, [120, 30])

        // Far normal short non-meeting task: [30, 10]
        let farShortAlarms = CalendarIntelligence.smartAlarmMinutes(
            start: farStart,
            end: farStart.addingTimeInterval(1800),
            isAllDay: false,
            title: "Publicar actualización",
            notes: nil,
            isPriority: false,
            isAISuggestion: false,
            now: now
        )
        XCTAssertEqual(farShortAlarms, [30, 10])

        // Medium lead time (3 hours away): priority gets [120, 60, 15], normal meeting gets [60, 15]
        let threeHoursStart = now.addingTimeInterval(3 * 3600)
        let prioThreeHours = CalendarIntelligence.smartAlarmMinutes(
            start: threeHoursStart,
            end: threeHoursStart.addingTimeInterval(3600),
            isAllDay: false,
            title: "Reunión crítica cliente",
            notes: nil,
            isPriority: true,
            isAISuggestion: false,
            now: now
        )
        XCTAssertEqual(prioThreeHours, [120, 60, 15])
        XCTAssertTrue(prioThreeHours.allSatisfy { $0 < 180 })

        let normalThreeHours = CalendarIntelligence.smartAlarmMinutes(
            start: threeHoursStart,
            end: threeHoursStart.addingTimeInterval(3600),
            isAllDay: false,
            title: "Llamada semanal",
            notes: nil,
            isPriority: false,
            isAISuggestion: false,
            now: now
        )
        XCTAssertEqual(normalThreeHours, [60, 15])

        // Short lead time (25 min away): never returns expired offsets >= 25
        let soonStart = now.addingTimeInterval(25 * 60)
        let soonPrio = CalendarIntelligence.smartAlarmMinutes(
            start: soonStart,
            end: soonStart.addingTimeInterval(1800),
            isAllDay: false,
            title: "Llamada urgente",
            notes: nil,
            isPriority: true,
            isAISuggestion: false,
            now: now
        )
        XCTAssertEqual(soonPrio, [15, 5])
        XCTAssertTrue(soonPrio.allSatisfy { $0 < 25 })

        // Very imminent (3 min away): falls back to at-start [0]
        let imminentStart = now.addingTimeInterval(3 * 60)
        let imminentAlarms = CalendarIntelligence.smartAlarmMinutes(
            start: imminentStart,
            end: imminentStart.addingTimeInterval(1800),
            isAllDay: false,
            title: "Revisión rápida",
            notes: nil,
            isPriority: false,
            isAISuggestion: false,
            now: now
        )
        XCTAssertEqual(imminentAlarms, [0])

        // Past event: no alarms
        let pastStart = now.addingTimeInterval(-600)
        XCTAssertEqual(
            CalendarIntelligence.smartAlarmMinutes(
                start: pastStart,
                end: pastStart.addingTimeInterval(1800),
                isAllDay: false,
                title: "Evento pasado",
                notes: nil,
                isPriority: true,
                isAISuggestion: false,
                now: now
            ),
            []
        )
    }

    func testCalendarEventMatchingAndDismissal() {
        let baseStart = Date(timeIntervalSince1970: 1_760_000_000)

        // Rephrased AI duplicates at the same 15:00 slot must match
        XCTAssertTrue(CalendarIntelligence.areEventsMatching(
            titleA: "Presentación de propuesta: EconoVet (Chatbot y Web)",
            startA: baseStart,
            notesA: "Reunión agendada por Ketlin",
            isAIA: true,
            titleB: "Cita veterinaria EconoVet",
            startB: baseStart.addingTimeInterval(300),
            notesB: nil,
            isAIB: true
        ))

        // Unrelated events at the same time must NOT match
        XCTAssertFalse(CalendarIntelligence.areEventsMatching(
            titleA: "Cita veterinaria EconoVet",
            startA: baseStart,
            notesA: nil,
            isAIA: true,
            titleB: "Llamada con Scott sobre servidor",
            startB: baseStart,
            notesB: nil,
            isAIB: false
        ))

        // Same title far apart (> 3h) must NOT match
        XCTAssertFalse(CalendarIntelligence.areEventsMatching(
            titleA: "Cita veterinaria EconoVet",
            startA: baseStart,
            notesA: nil,
            isAIA: true,
            titleB: "Cita veterinaria EconoVet",
            startB: baseStart.addingTimeInterval(12 * 3600),
            notesB: nil,
            isAIB: true
        ))

        // Dismissed signature blocks rephrased same-day duplicates, allows next-week recurrence
        XCTAssertTrue(CalendarIntelligence.matchesDismissedSignature(
            title: "Reunión con doctor de EconoVet",
            start: baseStart.addingTimeInterval(1800),
            dismissedTitle: "Presentación de propuesta: EconoVet",
            dismissedStart: baseStart
        ))
        XCTAssertFalse(CalendarIntelligence.matchesDismissedSignature(
            title: "Reunión con doctor de EconoVet",
            start: baseStart.addingTimeInterval(7 * 86_400),
            dismissedTitle: "Presentación de propuesta: EconoVet",
            dismissedStart: baseStart
        ))
    }

    func testTodosFingerprintDetectsMutationsAndIgnoresReorderingAndTempIDs() {
        let due = Date(timeIntervalSince1970: 1_760_005_000)
        let todoA = TodoItem(id: "pending|123", title: "[IA] Comprar pastillas", due: due, isPriority: true, isReviewed: false)
        let todoB = TodoItem(id: "id-b", title: "Enviar correo a Scott", due: nil, isPriority: false, isReviewed: false)
        let doneC = TodoItem(id: "id-c", title: "Subir build", isCompleted: true)

        let baseline = AIAgentStore.todosFingerprint(active: [todoA, todoB], completed: [doneC])

        // Reordering active todos, replacing pending temp ID with EventKit ID, or toggling isReviewed must keep identical fingerprint
        var todoAReal = todoA
        todoAReal.id = "ek-real-id"
        todoAReal.isReviewed = true
        let reordered = AIAgentStore.todosFingerprint(active: [todoB, todoAReal], completed: [doneC])
        XCTAssertEqual(baseline, reordered)

        // Completing todoA must change fingerprint
        var completedA = todoAReal
        completedA.isCompleted = true
        let afterComplete = AIAgentStore.todosFingerprint(active: [todoB], completed: [completedA, doneC])
        XCTAssertNotEqual(baseline, afterComplete)

        // Adding a new todo must change fingerprint
        let todoD = TodoItem(id: "id-d", title: "Llamar a Karina")
        let afterAdd = AIAgentStore.todosFingerprint(active: [todoA, todoB, todoD], completed: [doneC])
        XCTAssertNotEqual(baseline, afterAdd)

        // Deleting a todo must change fingerprint
        let afterDelete = AIAgentStore.todosFingerprint(active: [todoB], completed: [doneC])
        XCTAssertNotEqual(baseline, afterDelete)
        XCTAssertNotEqual(afterComplete, afterDelete)

        // Toggling priority must change fingerprint
        var demotedA = todoA
        demotedA.isPriority = false
        let afterPriorityToggle = AIAgentStore.todosFingerprint(active: [demotedA, todoB], completed: [doneC])
        XCTAssertNotEqual(baseline, afterPriorityToggle)

        // Uncompleting doneC back to active must change fingerprint
        var reopenedC = doneC
        reopenedC.isCompleted = false
        let afterUncomplete = AIAgentStore.todosFingerprint(active: [todoA, todoB, reopenedC], completed: [])
        XCTAssertNotEqual(baseline, afterUncomplete)
    }

    func testTodoBatchCoalescingDelayAndMaxWaitCap() {
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        // Initial change in burst: full 6s debounce window
        XCTAssertEqual(
            AIAgentStore.computeBatchDelay(now: t0, batchStartedAt: nil),
            6.0,
            accuracy: 0.001
        )

        // 5s into burst: still grants full 6s sliding window (elapsed 5 + 6 = 11s <= 20s maxWait)
        XCTAssertEqual(
            AIAgentStore.computeBatchDelay(now: t0.addingTimeInterval(5), batchStartedAt: t0),
            6.0,
            accuracy: 0.001
        )

        // 17s into burst: clamped to remaining 3.0s so total wait never exceeds 20s
        XCTAssertEqual(
            AIAgentStore.computeBatchDelay(now: t0.addingTimeInterval(17), batchStartedAt: t0),
            3.0,
            accuracy: 0.001
        )

        // Past 20s cap: clamps cleanly to minimum 0.5s
        XCTAssertEqual(
            AIAgentStore.computeBatchDelay(now: t0.addingTimeInterval(22), batchStartedAt: t0),
            0.5,
            accuracy: 0.001
        )
    }

    func testWidgetLayoutAdaptiveSizingAndCompactTimeFormat() {
        // Narrow tall slot (like escalera Messages 153x428): width constrains font size so rows don't overflow
        let narrowTall = WidgetLayout.adaptiveRowFont(in: CGSize(width: 153, height: 428), scale: 1.0)
        XCTAssertGreaterThanOrEqual(narrowTall, 10.5)
        XCTAssertLessThanOrEqual(narrowTall, 11.2)

        // Wide spacious slot: scales comfortably up to maxSize
        let wideSpacious = WidgetLayout.adaptiveRowFont(in: CGSize(width: 460, height: 350), scale: 1.0)
        XCTAssertEqual(wideSpacious, 16.0, accuracy: 0.001)

        // Padding shrinks cleanly for narrow slots while staying >= 9
        let narrowPads = WidgetLayout.framePadding(for: CGSize(width: 173, height: 469))
        XCTAssertGreaterThanOrEqual(narrowPads.horizontal, 9.0)
        XCTAssertLessThanOrEqual(narrowPads.horizontal, 11.0)

        let widePads = WidgetLayout.framePadding(for: CGSize(width: 460, height: 350))
        XCTAssertEqual(widePads.horizontal, 16.0, accuracy: 0.001)
        XCTAssertEqual(widePads.vertical, 16.0, accuracy: 0.001)

        // Compact age formatting
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        XCTAssertEqual(Fmt.agoCompact(now.addingTimeInterval(-30), now: now), "now")
        XCTAssertEqual(Fmt.agoCompact(now.addingTimeInterval(-600), now: now), "10m")
        XCTAssertEqual(Fmt.agoCompact(now.addingTimeInterval(-5 * 3600), now: now), "5h")
        XCTAssertEqual(Fmt.agoCompact(now.addingTimeInterval(-3 * 86_400), now: now), "3d")
        XCTAssertEqual(Fmt.ago(now.addingTimeInterval(-600), now: now), "10\u{00A0}min ago")
        XCTAssertEqual(Fmt.decimal(9.24, digits: 1), "9.2")

        // Spanish when Settings › Language is Español
        ClockModel.language = "es"
        defer { ClockModel.language = "en" }
        XCTAssertEqual(Fmt.agoCompact(now.addingTimeInterval(-30), now: now), "ahora")
        XCTAssertEqual(Fmt.ago(now.addingTimeInterval(-600), now: now), "hace 10\u{00A0}min")
        XCTAssertEqual(Fmt.decimal(9.24, digits: 1), "9,2")
    }

    func testYouTubeMusicURLFilteringAndPlayerClassification() {
        let ytSongURL = "https://www.youtube.com/watch?v=LvYL8u4p-aM&list=RDidZuTPaWY-g&index=7"
        XCTAssertTrue(BrowserTabProber.isMediaURL(ytSongURL, rawTitle: "(239) Spoken For ft. Kasane Teto - YouTube"))
        XCTAssertTrue(BrowserTabProber.isClassifiableYouTubeURL(ytSongURL))
        XCTAssertTrue(BrowserTabProber.isYouTubeMusicPlaylistURL(ytSongURL))
        XCTAssertFalse(BrowserTabProber.isYouTubeShortsURL(ytSongURL))

        let ytShortURL = "https://youtu.be/LvYL8u4p-aM"
        XCTAssertTrue(BrowserTabProber.isMediaURL(ytShortURL, rawTitle: "Spoken For"))
        XCTAssertTrue(BrowserTabProber.isClassifiableYouTubeURL(ytShortURL))
        XCTAssertFalse(BrowserTabProber.isYouTubeMusicPlaylistURL(ytShortURL))

        let ytmURL = "https://music.youtube.com/watch?v=LvYL8u4p-aM"
        XCTAssertTrue(BrowserTabProber.isMediaURL(ytmURL, rawTitle: "Spoken For - YouTube Music"))
        XCTAssertFalse(BrowserTabProber.isClassifiableYouTubeURL(ytmURL))

        let shortsURL = "https://www.youtube.com/shorts/abc12345678"
        XCTAssertFalse(BrowserTabProber.isMediaURL(shortsURL, rawTitle: "Short clip"))
        XCTAssertTrue(BrowserTabProber.isYouTubeShortsURL(shortsURL))
        XCTAssertFalse(BrowserTabProber.isClassifiableYouTubeURL(shortsURL))

        XCTAssertFalse(BrowserTabProber.isMediaURL("https://www.youtube.com/", rawTitle: "YouTube"))
        XCTAssertFalse(BrowserTabProber.isMediaURL("https://www.netflix.com/watch/123", rawTitle: "Netflix"))
        XCTAssertFalse(BrowserTabProber.isMediaURL("https://www.twitch.tv/stream", rawTitle: "Twitch"))
        XCTAssertFalse(BrowserTabProber.isMediaURL("https://www.paramountplus.com/shows/video/123", rawTitle: "Paramount+"))

        XCTAssertTrue(BrowserTabProber.isYouTubeMusicPlaylistURL("https://www.youtube.com/watch?v=LvYL8u4p-aM&list=OLAK5uy_test"))
        XCTAssertFalse(BrowserTabProber.isYouTubeMusicPlaylistURL("https://www.youtube.com/watch?v=LvYL8u4p-aM&list=PL12345"))

        // OMV song uploaded under "People & Blogs" must still classify as music
        let omvJSON = Data("""
        {
          "videoDetails": {
            "videoId": "LvYL8u4p-aM",
            "title": "Spoken For",
            "author": "FLAVOR FOLEY",
            "lengthSeconds": "254",
            "musicVideoType": "MUSIC_VIDEO_TYPE_OMV",
            "isLiveContent": false
          },
          "microformat": {
            "microformatDataRenderer": {
              "category": "People & Blogs"
            }
          }
        }
        """.utf8)
        let omvInfo = BrowserTabProber.parseYouTubePlayerResponse(omvJSON, videoID: "LvYL8u4p-aM")
        XCTAssertEqual(omvInfo?.isMusic, true)
        XCTAssertEqual(omvInfo?.title, "Spoken For")
        XCTAssertEqual(omvInfo?.artist, "FLAVOR FOLEY")
        XCTAssertEqual(omvInfo?.duration ?? -1, 254, accuracy: 0.01)
        XCTAssertEqual(omvInfo?.isLive, false)

        // ATV track with "- Topic" artist suffix strips "- Topic"
        let atvJSON = Data("""
        {
          "videoDetails": {
            "videoId": "xC1hzelu5gM",
            "title": "Boogie in the Lost Forest",
            "author": "Kasane Teto - Topic",
            "lengthSeconds": "211",
            "musicVideoType": "MUSIC_VIDEO_TYPE_ATV",
            "isLiveContent": false
          }
        }
        """.utf8)
        let atvInfo = BrowserTabProber.parseYouTubePlayerResponse(atvJSON, videoID: "xC1hzelu5gM")
        XCTAssertEqual(atvInfo?.isMusic, true)
        XCTAssertEqual(atvInfo?.artist, "Kasane Teto")
        XCTAssertEqual(atvInfo?.duration ?? -1, 211, accuracy: 0.01)

        // Podcast episodes are excluded even with MUSIC_VIDEO_TYPE_ prefix
        let podcastJSON = Data("""
        {
          "videoDetails": {
            "videoId": "pod12345678",
            "title": "Tech Talk Episode 1",
            "author": "Podcast Channel",
            "lengthSeconds": "3600",
            "musicVideoType": "MUSIC_VIDEO_TYPE_PODCAST_EPISODE",
            "isLiveContent": false
          },
          "microformat": {
            "microformatDataRenderer": {
              "category": "Music"
            }
          }
        }
        """.utf8)
        XCTAssertEqual(BrowserTabProber.parseYouTubePlayerResponse(podcastJSON, videoID: "pod12345678")?.isMusic, false)
        XCTAssertFalse(BrowserTabProber.isYouTubeMusicClassification(musicVideoType: "MUSIC_VIDEO_TYPE_PODCAST_EPISODE", category: "Music"))

        // Live music stream zeros out bogus multi-year duration
        let liveMusicJSON = Data("""
        {
          "videoDetails": {
            "videoId": "5qap5aO4i9A",
            "title": "lofi hip hop radio",
            "author": "Lofi Girl",
            "lengthSeconds": "121601512",
            "isLiveContent": true
          },
          "microformat": {
            "microformatDataRenderer": {
              "category": "Music"
            }
          }
        }
        """.utf8)
        let liveInfo = BrowserTabProber.parseYouTubePlayerResponse(liveMusicJSON, videoID: "5qap5aO4i9A")
        XCTAssertEqual(liveInfo?.isMusic, true)
        XCTAssertEqual(liveInfo?.isLive, true)
        XCTAssertEqual(liveInfo?.duration ?? -1, 0, accuracy: 0.01)

        // Non-music Education video is excluded
        let eduJSON = Data("""
        {
          "videoDetails": {
            "videoId": "aircAruvnKk",
            "title": "But what is a neural network?",
            "author": "3Blue1Brown",
            "lengthSeconds": "1120",
            "isLiveContent": false
          },
          "microformat": {
            "microformatDataRenderer": {
              "category": "Education"
            }
          }
        }
        """.utf8)
        XCTAssertEqual(BrowserTabProber.parseYouTubePlayerResponse(eduJSON, videoID: "aircAruvnKk")?.isMusic, false)

        // Missing videoDetails returns nil
        XCTAssertNil(BrowserTabProber.parseYouTubePlayerResponse(Data("{}".utf8), videoID: "missing"))
    }

    func testRazerVividLEDColorAndPresetMatching() {
        // Pastel seed gets boosted saturation for vivid physical SMD LEDs while preserving hue
        let pastelViolet = RGBA(hex: 0xA196F5)
        let vividViolet = SystemControlsStore.vividLEDColor(from: pastelViolet)
        let seedHSL = ColorMath.hsl(pastelViolet)
        let ledHSL = ColorMath.hsl(vividViolet)
        XCTAssertEqual(ledHSL.h, seedHSL.h, accuracy: 0.02)
        XCTAssertGreaterThanOrEqual(ledHSL.s, 0.85)
        XCTAssertEqual(ledHSL.l, 0.50, accuracy: 0.02)

        // Greyscale wallpaper seed maps cleanly to pure white
        let neutralGrey = RGBA(r: 0.4, g: 0.4, b: 0.4)
        let ledGrey = SystemControlsStore.vividLEDColor(from: neutralGrey)
        XCTAssertEqual(ledGrey.r, 1.0, accuracy: 0.001)
        XCTAssertEqual(ledGrey.g, 1.0, accuracy: 0.001)
        XCTAssertEqual(ledGrey.b, 1.0, accuracy: 0.001)

        // Preset matching finds exact and near-exact hardware RGB colors
        XCTAssertEqual(SystemControlsStore.matchingPreset(for: RGBA(hex: 0x00FF00))?.id, "razer-green")
        XCTAssertEqual(SystemControlsStore.matchingPreset(for: RGBA(r: 0.01, g: 0.99, b: 0.01))?.id, "razer-green")
        XCTAssertNil(SystemControlsStore.matchingPreset(for: RGBA(r: 0.12, g: 0.34, b: 0.56)))
    }

    func testRazerMailboxConflatesRapidUpdatesAndTracksGeneration() {
        let mailbox = SystemControlsStore.RazerMailbox()

        // First enqueue requests wake brightness + green static color and starts drain
        let first = mailbox.enqueueFast { gen in
            SystemControlsStore.RazerHardwareCommand(
                generation: gen,
                effectMode: 1,
                r: 0,
                g: 255,
                b: 0,
                param: 0,
                brightness: 0.65
            )
        }
        XCTAssertTrue(first.shouldStartDrain)
        XCTAssertEqual(first.cmd.generation, 1)

        // Rapid second color update while drain is active must NOT start a second drain,
        // and must preserve the unconsumed wake brightness while overwriting with newer RGB.
        let second = mailbox.enqueueFast { gen in
            SystemControlsStore.RazerHardwareCommand(
                generation: gen,
                effectMode: 1,
                r: 161,
                g: 150,
                b: 245,
                param: 0,
                brightness: nil
            )
        }
        XCTAssertFalse(second.shouldStartDrain)
        XCTAssertEqual(second.cmd.generation, 2)
        XCTAssertEqual(mailbox.currentGeneration(), 2)

        // Brightness-only update preserves the unconsumed effectMode & RGB.
        let third = mailbox.enqueueFast { gen in
            SystemControlsStore.RazerHardwareCommand(
                generation: gen,
                effectMode: nil,
                r: 0,
                g: 0,
                b: 0,
                param: 0,
                brightness: 0.90
            )
        }
        XCTAssertFalse(third.shouldStartDrain)
        XCTAssertEqual(third.cmd.generation, 3)

        let drained = mailbox.takeNextFast()
        XCTAssertEqual(drained?.generation, 3)
        XCTAssertEqual(drained?.effectMode, 1)
        XCTAssertEqual(drained?.r, 161)
        XCTAssertEqual(drained?.g, 150)
        XCTAssertEqual(drained?.b, 245)
        XCTAssertEqual(drained?.brightness ?? -1, 0.90, accuracy: 0.001)

        // Draining when empty returns nil and resets draining flag
        XCTAssertNil(mailbox.takeNextFast())
        let fourth = mailbox.enqueueFast { gen in
            SystemControlsStore.RazerHardwareCommand(
                generation: gen,
                effectMode: 2,
                r: 0,
                g: 0,
                b: 0,
                param: 0,
                brightness: nil
            )
        }
        XCTAssertTrue(fourth.shouldStartDrain)
        XCTAssertEqual(fourth.cmd.generation, 4)
    }

    func testJarvisCommandMatcherUnderstandsShushingAndMishearings() {
        typealias M = JarvisCommandMatcher
        XCTAssertEqual(M.match(["Shush"])?.command, .silence)
        XCTAssertEqual(M.match(["shoosh"])?.command, .silence)
        XCTAssertEqual(M.match(["Shoes"])?.command, .silence)            // how "shush" comes back
        XCTAssertEqual(M.match(["Shhhhh"])?.command, .silence)
        XCTAssertEqual(M.match(["okay Jarvis shut up"])?.phrase, "shut up")
        XCTAssertEqual(M.match(["shot up"])?.command, .silence)          // one letter off
        XCTAssertEqual(M.match(["think you"])?.command, .thanks)
        XCTAssertEqual(M.match(["Cállate ya"])?.command, .silence)
        XCTAssertEqual(M.match(["muchas gracias"])?.command, .thanks)
        XCTAssertNil(M.match(["the top of the hour"]))                   // short words: exact only
        XCTAssertNil(M.match(["juice"]))
        // Any hypothesis counts, not only the best one.
        XCTAssertEqual(M.match(["fuck", "shut up"])?.command, .silence)
        // Jarvis saying it is echo, not a command.
        XCTAssertNil(M.match(["I will stop at once"], echo: "Say it and I will stop at once."))
        XCTAssertEqual(M.match(["stop"], echo: "Your evening is clear.")?.command, .silence)
        // Only the last few words: an old "thanks" far back does not fire again.
        XCTAssertNil(M.match(["thanks a b c d e f g h"]))
    }

    // MARK: USB peripherals

    private func usbDevice(
        _ name: String, hub: UInt32 = 0x0110_0000, port: Int, bps: UInt64, mA: Int = 100,
        periodic: Double = 0, state: PeripheralsStore.PortState = .active, present: Bool = true
    ) -> PeripheralsStore.USBDevice {
        PeripheralsStore.USBDevice(
            id: PeripheralsStore.slotKey(hub: hub, port: port), name: name, productName: name, vendor: "", vendorID: 1,
            productID: port, location: hub | UInt32(port << 16), hub: hub, port: port, kind: .other, linkBps: bps,
            maxPowerMA: mA, periodicBytesPerMs: periodic, hasAudio: false, state: state, present: present
        )
    }

    private func usbHub(_ id: UInt32, bps: UInt64, multiTT: Bool = false, parent: UInt32 = 0, port: Int = 0) -> PeripheralsStore.Hub {
        PeripheralsStore.Hub(
            id: id, name: "Hub", vendor: "GenesysLogic", vendorID: 0x05E3, linkBps: bps, parentHub: parent, port: port, multiTT: multiTT,
            selfPowered: false, maxPowerMA: 100, powerSwitching: 0,
            ports: (1...4).map { PeripheralsStore.HubPort(port: $0, powered: true, connected: false, suspended: false) }
        )
    }

    func testUSBDeviceKindsAndKeys() {
        typealias P = PeripheralsStore
        XCTAssertEqual(P.modelKey(vendorID: 0x0C45, productID: 0x8006), "0c45:8006")
        XCTAssertEqual(P.knownModels["0c45:8006"], "VSG Alnilam")
        XCTAssertEqual(P.knownModels["3654:4a55"], "Haylou S40")      // Jieli chip, "USB Composite Device"
        // Its CoreAudio UID carries the serial, not the port, so it matches on the product name.
        XCTAssertTrue(P.endpoint(
            P.AudioEndpoint(id: 1, uid: "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:4150353435343417:1", name: "USBAudio1.0",
                            transport: "usb", hasInput: false, hasOutput: true, isDefaultInput: false, isDefaultOutput: true,
                            sampleRate: 48_000, sampleRates: [], outputBits: 16, outputChannels: 2, formats: [], outputVolume: nil,
                            outputMuted: false, inputVolume: nil, inputMuted: false, canMuteInput: false),
            belongsTo: "USB Composite Device", location: 0x0112_0000))
        XCTAssertEqual(P.slotKey(hub: 0x0110_0000, port: 3), "01100000:3")
        // A webcam with a microphone is a camera, not a headset.
        XCTAssertEqual(P.inferKind(name: "GENERAL WEBCAM", hasAudio: true, hasVideo: true, hasHID: false, hasStorage: false), .camera)
        XCTAssertEqual(P.inferKind(name: "Haylou S40", hasAudio: true, hasVideo: false, hasHID: true, hasStorage: false), .headset)
        XCTAssertEqual(P.inferKind(name: "VSG Alnilam", hasAudio: false, hasVideo: false, hasHID: true, hasStorage: false), .keyboard)
        XCTAssertEqual(P.inferKind(name: "Razer Basilisk V3", hasAudio: false, hasVideo: false, hasHID: true, hasStorage: false), .mouse)
        XCTAssertEqual(P.speedLabel(12_000_000), "Full Speed 12 Mb/s")
        XCTAssertEqual(P.speedLabel(480_000_000), "High Speed 480 Mb/s")
    }

    func testUSBBusLoadSharesOneTranslatorAndSkipsCutPorts() {
        typealias P = PeripheralsStore
        let hubs = [usbHub(0x0110_0000, bps: 480_000_000), usbHub(0x0120_0000, bps: 5_000_000_000)]
        let devices = [
            usbDevice("Keyboard", port: 3, bps: 12_000_000, periodic: 135),
            usbDevice("Headset", port: 1, bps: 12_000_000, mA: 500, periodic: 540),
            usbDevice("Webcam", port: 2, bps: 480_000_000, mA: 500, periodic: 24_000),
            usbDevice("Mouse", port: 4, bps: 12_000_000, periodic: 135, state: .off),
        ]
        let load = try! XCTUnwrap(P.busLoads(devices: devices, hubs: hubs).first)
        XCTAssertEqual(load.deviceCount, 3)                         // the cut mouse does not count
        XCTAssertEqual(load.fullSpeedRatio, 675 / 1350, accuracy: 0.001)
        XCTAssertEqual(load.highSpeedRatio, 0.5, accuracy: 0.001)
        XCTAssertEqual(load.powerMA, 100 + 500 + 500 + 200)         // devices plus both hub halves

        // With a translator per port only the busiest device limits the lane.
        let multi = [usbHub(0x0110_0000, bps: 480_000_000, multiTT: true)]
        XCTAssertEqual(P.busLoads(devices: devices, hubs: multi).first?.fullSpeedRatio ?? 0, 540 / 1350, accuracy: 0.001)
    }

    func testUSBCompanionHubAndAudioMatching() {
        typealias P = PeripheralsStore
        let usb2 = usbHub(0x0110_0000, bps: 480_000_000)
        let usb3 = usbHub(0x0120_0000, bps: 5_000_000_000)
        let other = usbHub(0x0210_0000, bps: 5_000_000_000)
        XCTAssertEqual(P.companion(of: usb2, in: [usb2, usb3, other])?.id, usb3.id)
        XCTAssertEqual(P.companion(of: usb3, in: [usb2, usb3, other])?.id, usb2.id)
        XCTAssertNil(P.companion(of: other, in: [usb2, usb3, other]))

        func endpoint(_ name: String, uid: String, transport: String = "usb") -> P.AudioEndpoint {
            P.AudioEndpoint(
                id: 1, uid: uid, name: name, transport: transport, hasInput: true, hasOutput: true, isDefaultInput: false,
                isDefaultOutput: false, sampleRate: 48_000, sampleRates: [48_000], outputBits: 16, outputChannels: 2,
                formats: [], outputVolume: nil, outputMuted: false, inputVolume: nil, inputMuted: false, canMuteInput: false
            )
        }
        XCTAssertTrue(P.endpoint(endpoint("Haylou S40", uid: "AppleUSBAudioEngine:Haylou:Haylou S40:1110000:1,2"), belongsTo: "Haylou S40", location: 0x0111_0000))
        XCTAssertTrue(P.endpoint(endpoint("Headset", uid: "AppleUSBAudioEngine:X:Y:1110000:1"), belongsTo: "Other", location: 0x0111_0000))
        XCTAssertFalse(P.endpoint(endpoint("MacBook Pro Speakers", uid: "BuiltInSpeakerDevice", transport: "builtin"), belongsTo: "MacBook Pro Speakers", location: 0))
        XCTAssertFalse(P.endpoint(endpoint("Haylou S40", uid: "bt", transport: "bluetooth"), belongsTo: "Haylou S40", location: 0x0111_0000))

        let formats = [
            P.AudioFormat(rate: 48_000, bits: 16, channels: 2), P.AudioFormat(rate: 96_000, bits: 16, channels: 2),
            P.AudioFormat(rate: 48_000, bits: 24, channels: 2), P.AudioFormat(rate: 192_000, bits: 24, channels: 1),
        ]
        XCTAssertEqual(P.bestFormat(formats), P.AudioFormat(rate: 48_000, bits: 24, channels: 2))
        XCTAssertEqual(Set(P.lightModes.map(\.id)).count, P.lightModes.count)
    }

    func testUSBNightModeCutsTheWholeGang() {
        typealias P = PeripheralsStore
        let usb2 = usbHub(0x0110_0000, bps: 480_000_000)
        let usb3 = usbHub(0x0120_0000, bps: 5_000_000_000)
        let devices = [
            usbDevice("Keyboard", port: 3, bps: 12_000_000),
            usbDevice("Webcam", port: 2, bps: 480_000_000),
        ]
        // Nothing kept: every port of both halves, empty ones too, so a ganged switch can drop the 5 V.
        let all = P.nightSlots(hubs: [usb2, usb3], devices: devices, keep: [], killed: [])
        XCTAssertEqual(all.count, 8)
        XCTAssertTrue(all.contains("01200000:4"))

        // A kept keyboard spares its port on both halves; a port already cut stays the user's.
        let kept = P.nightSlots(hubs: [usb2, usb3], devices: devices, keep: [devices[0].modelKey], killed: ["01100000:2"])
        XCTAssertEqual(kept, ["01100000:1", "01100000:4", "01200000:1", "01200000:4"])

        // Never the port a nested hub hangs from.
        let nested = usbHub(0x0114_0000, bps: 480_000_000, parent: 0x0110_0000, port: 4)
        XCTAssertFalse(P.nightSlots(hubs: [usb2, nested], devices: [], keep: [], killed: []).contains("01100000:4"))
        XCTAssertEqual(P.parseSlot("01100000:3")?.port, 3)
        XCTAssertNil(P.parseSlot("loc:1100000"))
    }
}
