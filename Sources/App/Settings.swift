import Foundation

let korean = Locale.preferredLanguages.first?.hasPrefix("ko") ?? false
func L(_ ko: String, _ en: String) -> String { korean ? ko : en }

/// Korean particle that matches the last letter: josa("스피커", "이", "가") → "스피커가"
func josa(_ w: String, _ closed: String, _ open: String) -> String {
    guard let u = w.unicodeScalars.last?.value else { return w }
    if (0xAC00...0xD7A3).contains(u) { return w + ((u - 0xAC00) % 28 == 0 ? open : closed) }
    return w + ("013678lmnrLMNR".unicodeScalars.contains(w.unicodeScalars.last!) ? closed : open)
}

struct Band: Codable, Equatable, Identifiable {
    var id = UUID(), type = "pk", f = 1000.0, q = 1.0, g = 0.0, on = true
}
enum Role: String, Codable, CaseIterable { case blend, sub, ambience
    var title: String { switch self { case .blend: L("함께", "Together"); case .sub: L("저음 담당", "Subwoofer"); case .ambience: L("뒤에서 울림", "Ambience") } }
    var help: String { switch self {
        case .blend: L("둘 다 온전히 울리고, 외부 스피커는 저음을 더 맡아요", "Both play everything; the external one leans into the bass")
        case .sub: L("교차점 아래는 외부 스피커, 위는 맥북만", "Below the crossover: external. Above: built-in only")
        case .ambience: L("외부 스피커는 화면 뒤 공간의 울림만 맡아요", "The external speaker only plays the room behind the screen") } }
}
/// Everything that shapes the sound; a scene is one of these.
struct Sound: Codable, Equatable {
    var bands: [Band] = Sound.flat
    var width = 1.0, stage = 0.0, space = 0.0, hall = 1.2, dialogue = 0.0, night = 0.0, warmth = 0.0, bass = 0.0, vinyl = 0.0, rain = 0.0
    var autoLevel = true, loudness = true, role = Role.blend, crossover = 180.0
    static var flat: [Band] { [Band(type: "ls", f: 70, q: 0.7), Band(f: 180), Band(f: 500), Band(f: 1400), Band(f: 3800), Band(type: "hs", f: 9500, q: 0.7)] }
}
struct Scene: Identifiable { let id: String, icon: String, title: String, sub: String, sound: Sound
    static func eq(_ g: [Double]) -> [Band] { zip(Sound.flat, g).map { var b = $0; b.g = $1; return b } }
    static let all: [Scene] = [
        Scene(id: "pure", icon: "circle.dotted", title: L("원음 그대로", "Pure"), sub: L("시간과 음량만 맞춤", "Alignment only"), sound: { var s = Sound(); s.autoLevel = false; return s }()),
        Scene(id: "music", icon: "music.note", title: L("음악", "Music"), sub: L("넓고 단단하게", "Wide and solid"), sound: { var s = Sound(); s.bands = eq([2, 0, -0.5, 0, 0.5, 1]); s.stage = 0.45; s.width = 1.1; s.bass = 0.25; s.warmth = 0.1; return s }()),
        Scene(id: "film", icon: "film", title: L("영화관", "Cinema"), sub: L("크게 감싸고 대사는 또렷이", "Big, with clear dialogue"), sound: { var s = Sound(); s.bands = eq([3.5, 0.5, -1, 0, 1, 0]); s.stage = 0.6; s.width = 1.3; s.space = 0.22; s.hall = 0.9; s.dialogue = 0.45; s.bass = 0.45; return s }()),
        Scene(id: "hall", icon: "building.columns", title: L("공연장", "Concert hall"), sub: L("화면 뒤로 깊은 울림", "Depth behind the screen"), sound: { var s = Sound(); s.bands = eq([1, 0, 0, 0, -0.5, -1]); s.stage = 0.4; s.width = 1.2; s.space = 0.6; s.hall = 2.1; return s }()),
        Scene(id: "voice", icon: "text.bubble", title: L("말소리", "Voice"), sub: L("강의, 팟캐스트, 통화", "Lectures, podcasts, calls"), sound: { var s = Sound(); s.bands = eq([-6, -1.5, 0, 1, 1.5, -1]); s.dialogue = 0.8; s.night = 0.25; s.width = 0.8; return s }()),
        Scene(id: "night", icon: "moon", title: L("한밤중", "Late night"), sub: L("작은 소리는 키우고 쿵은 줄임", "Quiet parts up, thumps down"), sound: { var s = Sound(); s.bands = eq([-5, -1, 0, 0.5, 0.5, 0]); s.night = 0.85; s.dialogue = 0.4; s.bass = 0.5; return s }()),
        Scene(id: "vinyl", icon: "opticaldisc", title: L("레코드 바", "Record bar"), sub: L("진공관과 바늘 소리", "Tubes and needle noise"), sound: { var s = Sound(); s.bands = eq([2, 1.5, 0, -0.5, -1.5, -5]); s.warmth = 0.7; s.vinyl = 0.5; s.space = 0.12; s.hall = 0.6; s.width = 0.9; return s }()),
        Scene(id: "rain", icon: "cloud.rain", title: L("비 오는 창가", "Rainy window"), sub: L("음악은 앞에서, 비는 화면 뒤에서", "Music in front, rain behind"), sound: { var s = Sound(); s.bands = eq([1, 1, 0, -0.5, -1.5, -3]); s.rain = 0.55; s.warmth = 0.35; s.space = 0.15; return s }()),
        Scene(id: "party", icon: "door.left.hand.closed", title: L("옆방 파티", "Party next door"), sub: L("벽 너머로 쿵쿵", "Through the wall"), sound: { var s = Sound(); s.bands = [Band(type: "ls", f: 70, q: 0.7, g: 5), Band(f: 130, g: 3), Band(type: "lp", f: 420, q: 0.7), Band(type: "lp", f: 700, q: 0.7), Band(f: 3800), Band(type: "hs", f: 9500, q: 0.7)]; s.space = 0.45; s.hall = 0.7; s.width = 0.3; s.loudness = false; return s }()),
    ]
}
struct Place: Codable, Equatable { var x: Double, y: Double } // metres; the MacBook is the origin, the listener is at y < 0
struct Settings: Codable {
    var speakerUID = "", speakerName = "", alias = "", autoStart = true
    var label: String { alias.isEmpty ? speakerName : alias } // what people see
    var scene = "music", sound = Scene.all[1].sound
    var tasteBass = 0.0, tasteMid = 0.0, tasteTreble = 0.0, tasteOn = true
    var lagMs = 110.0, driftPerMin = 0.0, seatOffsetMs: Double? = nil
    var macDB = 0.0, extDB = 0.0, macBands = Sound.flat, extBands = Sound.flat // the listener's own level and EQ for each speaker, kept across scenes
    var extTrimDB = 0.0, levelsMeasured = false, extLevels = VolumeMap.typical, macLevels: [[Double]] = [] // see VolumeMap
    var woofer = false, tuneMidA = 0.0, tuneB: [Double] = [] // see Tuning
    var compact = true // a portable speaker with a small driver: keep the deepest notes away from it
    var probeBand = 0 // see Measure.bands
    var audibleTiming = false // may a speaker that cannot reach 17 kHz be timed with a signal people can hear?
    var mayReconnect = false // set once a Bluetooth speaker has been heard: if it then goes mute, it is reconnected one time
    var lastVolume = -1.0, lastExternal = -1.0
    var listener = Place(x: 0, y: -0.55), speaker = Place(x: 0, y: 0.5)
    var roomOn = true, roomA: [Double] = [], roomB: [Double] = [], roomMic = ""
}
let supportDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Hapju")
enum Store {
    static let url = supportDir.appendingPathComponent("settings.json"), logURL = supportDir.appendingPathComponent("log.txt")
    static func load() -> Settings { // saved keys override defaults one at a time, so a new key never resets the rest
        guard let d = try? Data(contentsOf: url), let saved = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              var all = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings()))) as? [String: Any] else { return Settings() }
        if let s = saved["sound"] as? [String: Any], var base = all["sound"] as? [String: Any] { base.merge(s) { $1 }; all.merge(saved) { $1 }; all["sound"] = base } else { all.merge(saved) { $1 } }
        return (try? JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: all))) ?? Settings()
    }
    static func save(_ s: Settings) {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; try? e.encode(s).write(to: url, options: .atomic)
        try? s.speakerUID.write(to: supportDir.appendingPathComponent("speaker"), atomically: true, encoding: .utf8) // read by HapjuWatch
    }
}
func trace(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss.SSS"; let l = Data((f.string(from: Date()) + " " + s + "\n").utf8)
    if let h = try? FileHandle(forWritingTo: Store.logURL) { if h.seekToEndOfFile() > 500_000 { h.truncateFile(atOffset: 0) }; h.write(l); try? h.close() }
    else { try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true); try? l.write(to: Store.logURL) }
}
