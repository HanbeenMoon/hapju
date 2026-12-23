import AppKit
import AVFoundation
import Combine
import CoreAudio
import IOBluetooth

struct Speaker: Identifiable, Equatable { let id: String, name: String, transport: UInt32 }

final class Controller: ObservableObject {
    static let shared = Controller()
    @Published var s = Store.load() { didSet { settingsChanged(oldValue) } }
    @Published private(set) var speakers: [Speaker] = []
    @Published private(set) var present = false
    @Published private(set) var active = false
    @Published private(set) var running = false
    @Published private(set) var locked = false
    @Published private(set) var history: [(t: Date, err: Double)] = []   // residual error found at each check, ms
    @Published private(set) var drift: [(t: Date, lag: Double)] = []
    @Published var note = ""
    @Published var busy = ""
    @Published var bypass = false { didSet { push() } }
    @Published var taste: Taste?
    @Published var leveling: Leveling? { didSet { if (leveling == nil) != (oldValue == nil) { followVolume() } } }
    var measuringLevels = false
    var windowVisible = false { didSet { if !windowVisible { quitIfIdle() } } }
    let duo = Duo()

    private var tick: Timer?, watched = Set<Dev>(), sawSpeaker = false, holdDefaultUntil = Date.distantPast
    private var anchor = Date(), appliedA: Int32 = -1, appliedB: Int32 = -1, savedVolume: Double?, savedMute = false, lastVirtual = -1.0, settingExternal = Date.distantPast
    private var lastSound = Date(), frames: Int64 = 0, stuck = 0, loud = 0, headroom = 0.0, firWork: DispatchWorkItem?, saveWork: DispatchWorkItem?
    var trimDB = 0.0, extStep = 1.0 // the external speaker's own volume and the fine trim on top
    private var band = 0, asleep = false, reviving = false, stoppedAt = Date.distantPast
    @Published private(set) var trouble: Measure.Heard? // why the two cannot be timed right now
    private(set) var probing = false, sure = false, nextProbe = Date.distantPast, step = 0, weak = 0, pending: Double?, points: [(Double, Double)] = [], gen = 0
    private let firQueue = DispatchQueue(label: "hapju.fir", qos: .userInitiated)

    var ext: Dev? { device(s.speakerUID) }
    var virtual: Dev? { device(Driver.uid) }
    var builtIn: Dev? { devices().first { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasStreams($0, outScope) } }
    var macName: String { (builtIn.map(name) ?? "").contains("MacBook") ? L("맥북", "MacBook") : L("맥", "Mac") }
    var title: String { s.label.isEmpty ? "Hapju" : "\(macName) + \(s.label)" }
    var driverInstalled: Bool { Driver.plugIn != nil }

    // MARK: life cycle
    func begin() {
        trace("launch"); retune(&s)
        onChange(sysObj, adr(kAudioHardwarePropertyDevices)) { [weak self] in self?.refresh() }
        onChange(sysObj, adr(kAudioHardwarePropertyDefaultOutputDevice)) { [weak self] in self?.refresh() }
        onChange(sysObj, adr(kAudioHardwarePropertyServiceRestarted)) { [weak self] in trace("coreaudiod restarted"); self?.duo.stop(); self?.watched = []; self?.sawSpeaker = false; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.refresh() } }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.halt() }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.refresh() } }
        AVCaptureDevice.requestAccess(for: .audio) { ok in if !ok { DispatchQueue.main.async { self.note = L("마이크 권한이 있어야 두 스피커의 시간을 맞출 수 있어요", "Microphone access is needed to align the speakers") } } }
        if s.autoStart, !s.speakerUID.isEmpty, !AutoStart.current { AutoStart.set(true) }
        refresh()
    }
    func end() { halt(); if active { if let b = builtIn { setDefaultOutput(b) } }; Driver.configure(visible: false); Store.save(s) }

    func refresh() {
        speakers = devices().filter { hasStreams($0, outScope) && ![kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate].contains(transport($0)) }.map { Speaker(id: uid($0), name: name($0), transport: transport($0)) }
        let e = ext; present = e != nil
        if let e {
            if !sawSpeaker { sawSpeaker = true; trace("speaker present")
                if name(e) != s.speakerName { s.speakerName = name(e) }
                if !Driver.configure(visible: true, name: title, latencyMs: s.lagMs + 25) { note = L("출력 장치가 설치되지 않았어요. install.sh를 다시 실행해 주세요", "The output device is missing. Run install.sh again") }
                if s.autoStart || reviving { reviving = false; holdDefaultUntil = Date().addingTimeInterval(4); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.select(true) }; for d in [1.5, 3.0] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { self.refresh() } } } }
            watch(e); if let v = virtual { watch(v) }
        } else if sawSpeaker { sawSpeaker = false; watched = []; trace("speaker gone"); halt(); Driver.configure(visible: false); quitIfIdle() }
        let def = defaultOutput()
        if let e, let v = virtual, def == e, Date() < holdDefaultUntil { setDefaultOutput(v); return } // macOS grabs a freshly connected speaker for itself
        active = e != nil && virtual != nil && def == virtual
        if active { wake() } else { halt() }
        statusChanged?()
    }
    var statusChanged: (() -> Void)?
    private func quitIfIdle() { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if !self.present && !self.windowVisible && !self.reviving { trace("no speaker, quitting"); NSApp.terminate(nil) } } }
    func select(_ both: Bool) { if both, let v = virtual { setDefaultOutput(v) } else if !both, let b = builtIn { holdDefaultUntil = .distantPast; setDefaultOutput(b) } }
    func toggle() { if present { select(!active) } else { connect() } }
    func choose(_ sp: Speaker) { halt(); sawSpeaker = false; watched = []; s.speakerUID = sp.id; s.speakerName = sp.name; s.compact = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(sp.transport); s.alias = ""; s.seatOffsetMs = nil; s.roomA = []; s.roomB = []; s.extLevels = VolumeMap.typical; s.levelsMeasured = false; s.extTrimDB = 0; s.extDB = 0; s.extBands = Sound.flat; s.tuneB = []; s.tuneMidA = 0; s.probeBand = 0; s.mayReconnect = false; s.lastVolume = -1; locked = false; drift = []; Store.save(s); AutoStart.set(s.autoStart); refresh() }

    // MARK: Bluetooth
    private var bt: IOBluetoothDevice? { s.speakerUID.contains(":output") ? IOBluetoothDevice(addressString: String(s.speakerUID.prefix(17))) : nil }
    var isBluetooth: Bool { s.speakerUID.hasSuffix(":output") }
    func disconnect() { halt(); let d = bt; DispatchQueue.global().async { d?.closeConnection() } }
    /// the last resort for a speaker that is connected and streaming but plays nothing
    private func revive() {
        trace("speaker still silent, reconnecting it"); s.mayReconnect = false; Store.save(s); reviving = true; disconnect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.connect() }
    }
    func connect(_ tries: Int = 3) {
        guard let d = bt else { return }; busy = L("연결하는 중", "Connecting")
        DispatchQueue.global().async { let r = d.openConnection(); DispatchQueue.main.async {
            func wait(_ n: Int) { if self.present { self.busy = ""; self.note = "" } else if n > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { wait(n - 1) } } else if tries > 1 { self.connect(tries - 1) } else { self.busy = ""; self.reviving = false; self.quitIfIdle(); self.note = L("스피커 전원을 켜고 다시 눌러 주세요", "Turn the speaker on and try again") } }
            wait(r == kIOReturnSuccess ? 12 : 1) } }
    }

    // MARK: engine
    private var someonePlaying: Bool {
        guard let v = virtual else { return false }
        return objects(sysObj, adr(kAudioHardwarePropertyProcessObjectList)).contains { p in (get(p, adr(kAudioProcessPropertyIsRunningOutput), UInt32(0)) ?? 0) != 0 && (get(p, adr(kAudioProcessPropertyPID), pid_t(0)) ?? 0) != getpid() && objects(p, adr(kAudioProcessPropertyDevices, outScope)).contains(v) }
    }
    /// after a quiet spell only real playback starts the engine again; our own stop also raises device notifications
    private func wake() { if !duo.running, !asleep || someonePlaying { launchEngine() } }
    private func launchEngine() {
        guard !duo.running, let e = ext, let b = builtIn, let v = virtual else { return }
        // a Bluetooth speaker takes about 0.2 s to confirm a stop, and one restarted before that can stay mute
        let rest = 1 - Date().timeIntervalSince(stoppedAt); if rest > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + rest + 0.05) { self.refresh() }; return }
        asleep = false
        if savedVolume == nil { savedVolume = volume(b); savedMute = muted(b) }
        let r = rate(e); if [44100, 48000].contains(r), rate(v) != r { put(v, adr(kAudioDevicePropertyNominalSampleRate), r) }
        guard duo.start(external: s.speakerUID, builtIn: uid(b)) else { note = L("소리 엔진을 켜지 못했어요: ", "Could not start the engine: ") + duo.error; return }
        running = true; locked = false; anchor = Date(); lastSound = Date(); stuck = 0; loud = 0; appliedA = -1
        gen = duo.generation; nextProbe = Date().addingTimeInterval(0.8); step = 0; weak = 0; pending = nil; points = []; trouble = nil; band = s.audibleTiming ? max(0, s.probeBand - 1) : 0 // always give the quieter band another chance
        // same loudness as before: our own last setting if the speaker still has it, otherwise whatever the speaker is at
        let ve = volume(e); lastVirtual = s.lastVolume >= 0 && abs(ve - s.lastExternal) < 0.012 ? s.lastVolume : VolumeMap.volume(macTable(b), VolumeMap.level(s.extLevels, ve) - s.extTrimDB - extOwn)
        setVolume(v, lastVirtual); followVolume(); redesign(); push()
        tick?.invalidate(); tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.second() }; tick?.tolerance = 0.2
    }
    private func stopEngine() { tick?.invalidate(); tick = nil; if duo.running { stoppedAt = Date() }; duo.stop(); running = false }
    private func halt() {
        stopEngine(); locked = false; asleep = false
        if measuringLevels { if let e = ext, s.lastExternal >= 0 { setVolume(e, s.lastExternal) } } else if leveling != nil { leveling = nil } // never leave the speaker at a test volume
        if let v = savedVolume, let b = builtIn { setVolume(b, v); setMute(b, savedMute); savedVolume = nil }
    }
    private func second() {
        guard let e = duo.engine else { return }
        var m = HJMeters(); hj_meters_peek(e, &m)
        if m.frames == frames { stuck += 1; if stuck >= 4 { trace("IO stalled, restarting"); halt(); refresh(); return } } else { stuck = 0 }; frames = m.frames
        if m.lufsIn > -60 && m.idle == 0 { lastSound = Date(); loud += 1 } else { loud = 0 }
        if leveling != nil { lastSound = Date() }
        if s.sound.rain > 0 && m.idle == 0 && Date().timeIntervalSince(lastSound) < 1800 { } else if Date().timeIntervalSince(lastSound) > 120 && !someonePlaying { trace("quiet, sleeping"); asleep = true; stopEngine(); return }
        push(); track()
    }
    private func watch(_ d: Dev) {
        guard !watched.contains(d) else { return }; watched.insert(d); let isVirtual = uid(d) == Driver.uid
        for p in [mainVolume, kAudioDevicePropertyMute] { onChange(d, adr(p, outScope)) { [weak self] in isVirtual ? self?.followVolume() : self?.externalButtons() } }
        if isVirtual { onChange(d, adr(kAudioDevicePropertyDeviceIsRunningSomewhere)) { [weak self] in for d in [0, 0.3, 1] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { if let c = self, c.active { c.wake() } } } } } // the list of playing apps can lag behind
        else { onChange(d, adr(kAudioDevicePropertyNominalSampleRate)) { [weak self] in guard let c = self, c.duo.running, rate(d) != c.duo.fs else { return }; trace("rate change"); c.halt(); c.refresh() } }
    }
    /// one volume for both: the MacBook moves exactly as its own keys would, the external speaker is set to sound equally loud
    func followVolume() {
        guard duo.running, !measuringLevels, let v = virtual, let e = ext, let b = builtIn else { return }
        let x = volume(v), mute = muted(v) || x <= 0.001
        let to = VolumeMap.external(s.extLevels, macLevel(x) + s.extTrimDB + extOwn); trimDB = to.trim; extStep = to.volume
        if abs(volume(e) - to.volume) > 0.005 { settingExternal = Date(); setVolume(e, to.volume) }
        if muted(e) != mute { settingExternal = Date(); setMute(e, mute) }
        setMute(b, mute); setVolume(b, macOwn == 0 ? x : VolumeMap.volume(macTable(b), macLevel(x) + macOwn)); push()
        if s.lastVolume != x || s.lastExternal != to.volume { var n = s; n.lastVolume = x; n.lastExternal = to.volume; s = n }
        if abs(x - lastVirtual) > 0.01 { lastVirtual = x; redesign() }
    }
    private func externalButtons() { // the speaker's own +/- buttons
        guard duo.running, !measuringLevels, let v = virtual, let e = ext, let b = builtIn, Date().timeIntervalSince(settingExternal) > 1, abs(volume(e) - s.lastExternal) > 0.012 else { return }
        setVolume(v, VolumeMap.volume(macTable(b), VolumeMap.level(s.extLevels, volume(e)) - s.extTrimDB - extOwn)); followVolume()
    }
    func macTable(_ b: Dev) -> [[Double]] { s.macLevels.count > 2 ? s.macLevels : (1...16).map { let x = Double($0) / 16; return [x, taper(b, x)] } }
    /// what each speaker plays above the common level: the listener's own slider, plus the room its EQ boost took away. Off while balancing by ear.
    private var macOwn: Double { leveling != nil ? 0 : s.macDB + Design.boost(s, external: false) }
    private var extOwn: Double { leveling != nil ? 0 : s.extDB + Design.boost(s, external: true) }
    func macLevel(_ x: Double) -> Double { builtIn.map { VolumeMap.level(macTable($0), x) } ?? 0 }
    var phon: Double { 78 + max(-50, macLevel(max(0.05, lastVirtual < 0 ? 0.4 : lastVirtual))) }

    // MARK: parameters
    private func settingsChanged(_ old: Settings) {
        saveWork?.cancel(); let c = s; let w = DispatchWorkItem { Store.save(c) }; saveWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
        if old.alias != s.alias, present { Driver.configure(visible: true, name: title); statusChanged?() }
        guard duo.running else { return }
        if old.audibleTiming != s.audibleTiming { band = 0; resync() } // takes effect now, not at the next launch
        if old.sound != s.sound || old.tasteBass != s.tasteBass || old.tasteMid != s.tasteMid || old.tasteTreble != s.tasteTreble || old.tasteOn != s.tasteOn || old.roomOn != s.roomOn || old.roomA != s.roomA || old.roomB != s.roomB { redesign() }
        if old.macBands != s.macBands || old.extBands != s.extBands { redesign(); followVolume() }
        if old.macDB != s.macDB || old.extDB != s.extDB || old.extTrimDB != s.extTrimDB || old.extLevels != s.extLevels { followVolume() }
        push()
    }
    private func redesign() {
        guard duo.running else { return }; firWork?.cancel(); let c = s, fs = duo.fs, g = duo.generation, ph = phon
        var w: DispatchWorkItem!; w = DispatchWorkItem { [weak self] in
            let r = Design.filters(c, fs: fs, phon: ph)
            DispatchQueue.main.async { guard let self, self.duo.generation == g, let e = self.duo.engine, !w.isCancelled else { return }; hj_set_fir(e, r.a, r.b); self.headroom = r.headroomDB; self.push() } }
        firWork = w; firQueue.asyncAfter(deadline: .now() + 0.02, execute: w)
    }
    /// geometry: extra time the external speaker's sound needs to the listener, compared with the microphone in the MacBook
    var seatOffset: Double {
        if let m = s.seatOffsetMs { return m }
        let l = s.listener, p = s.speaker, toMac = hypot(l.x, l.y), toExt = hypot(p.x - l.x, p.y - l.y), micExt = hypot(p.x, p.y)
        return ((toExt - toMac) - (micExt - 0.08)) / 343 * 1000
    }
    var lagNow: Double { s.lagMs + (locked ? max(-6, min(6, s.driftPerMin * Date().timeIntervalSince(anchor) / 60)) : 0) }
    func push() {
        guard let e = duo.engine else { return }; let x = s.sound; var p = HJParams()
        p.width = Float(x.width); p.stage = Float(x.stage); p.space = Float(x.role == .ambience ? max(0.3, x.space) : x.space); p.hall = Float(x.hall)
        p.dialogue = Float(x.dialogue); p.night = Float(x.night); p.warmth = Float(x.warmth); p.bass = Float(x.bass); p.vinyl = Float(x.vinyl); p.rain = Float(x.rain)
        p.autoLevel = x.autoLevel ? 1 : 0; p.targetLUFS = -16; p.bypass = bypass ? 1 : 0; p.ceiling = 0.89; p.trimB = Float(pow(10, trimDB / 20)); p.bassB = Float(Tuning.bassCeiling(s, step: extStep, trim: trimDB))
        let g: Float = leveling != nil ? 0 : Float(pow(10, -headroom / 20)); p.gainA = g * Float(pow(10, -Design.boost(s, external: false) / 20)); p.gainB = g * Float(pow(10, -Design.boost(s, external: true) / 20))
        let d = lagNow + seatOffset - (x.role == .ambience ? 12 : 0)
        func samples(_ ms: Double) -> Int32 { let n: Double = max(0, ms) * duo.fs / 1000; return Int32(min(100_000, n).rounded()) }
        p.delayA = samples(d); p.delayB = samples(-d)
        appliedA = p.delayA; appliedB = p.delayB; hj_set(e, &p)
    }

    // MARK: time tracking
    private let steps: [Double] = [15, 45, 90, 180, 300]
    private func track() {
        guard !probing, leveling == nil, busy.isEmpty, loud >= 1, Date() > nextProbe else { return }
        probe(rms: weak % 2 == 0 ? 0.003 : 0.006, seconds: locked ? 3 : 2) { v, heard in
            guard self.duo.generation == self.gen, self.duo.running else { return }
            guard let v, v > -400, v < 650 else { self.weak += 1; let next = Measure.retry(misses: self.weak, band: self.band, audible: self.s.audibleTiming, heard)
                self.band = next.band; self.nextProbe = Date().addingTimeInterval(next.wait); guard self.weak >= 2 else { return }
                if heard == .silent, next.wait >= 300, self.s.mayReconnect, self.isBluetooth { self.revive(); return } // every permitted band has gone unanswered
                self.trouble = heard; return }
            self.weak = 0; self.trouble = nil; if self.s.probeBand != self.band || !self.s.mayReconnect { self.s.probeBand = self.band; self.s.mayReconnect = true }; let err = v - self.lagNow
            if abs(err) > 3, !(!self.locked && self.sure), !(self.pending.map { abs($0 - v) < 1 } ?? false) { self.pending = v; self.nextProbe = Date(); return } // confirm a jump before following it
            if abs(err) > 3 { self.points = []; self.step = 0 }; self.pending = nil
            let t = Date().timeIntervalSinceReferenceDate / 60; self.points.append((t, v)); if self.points.count > 6 { self.points.removeFirst() }
            var k = self.s.driftPerMin
            if self.points.count >= 3, t - self.points[0].0 > 1.5 { let n = Double(self.points.count), mt = self.points.reduce(0) { $0 + $1.0 } / n, mv = self.points.reduce(0) { $0 + $1.1 } / n
                let q = self.points.reduce(0) { $0 + ($1.0 - mt) * ($1.1 - mv) } / self.points.reduce(0) { $0 + ($1.0 - mt) * ($1.0 - mt) }; if abs(q) < 4 { k = q } }
            if self.locked { self.history.append((Date(), err)); if self.history.count > 60 { self.history.removeFirst() } }
            self.drift.append((Date(), v)); if self.drift.count > 60 { self.drift.removeFirst() }
            self.anchor = Date(); self.locked = true; var n = self.s; n.lagMs = v; n.driftPerMin = k; self.s = n
            self.step = abs(err) < 1 ? min(self.step + 1, self.steps.count - 1) : max(0, self.step - 1); self.nextProbe = Date().addingTimeInterval(self.steps[self.step])
            trace(String(format: "track %.2f ms err %+.2f drift %+.2f/min next %.0fs", v, err, k, self.steps[self.step])) }
    }
    private func probe(rms: Double, seconds: Double, aligned: Bool = false, done: @escaping (Double?, Measure.Heard) -> Void) {
        guard !probing, let e = duo.engine, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = devices().first(where: { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasStreams($0, inScope) }), let rec = Recorder(mic, seconds: seconds + 2) else { done(nil, .deaf); return }
        probing = true; let g = duo.generation, fs = duo.fs, n = Int(seconds * fs), expect = lagNow, was = locked, band = self.band
        let a = Measure.noise(n, fs, rms: rms * 0.35, seed: 0x9E37_79B9_7F4A_7C15, band: band), b = Measure.noise(n, fs, rms: rms * 1.5, seed: 0xD1B5_4A32_D192_ED03, band: band)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard self.duo.generation == g, self.duo.running else { _ = rec.stop(); self.probing = false; done(nil, .deaf); return }
            let p0 = rec.position; hj_probe(e, a, b, Int32(n), aligned ? 1 : 0, 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.8) { let r = rec.stop()
                DispatchQueue.global(qos: .utility).async {
                    let x = Measure.resample(Array(r[min(p0, r.count)...]), rec.fs, fs), m = Measure.arrival(x, a, fs, band: band)
                    var j = aligned || was ? Measure.arrival(x, b, fs, around: m.ms + (aligned ? 0 : expect), band: band) : (ms: 0, z: 0); if j.z < 6 { j = Measure.arrival(x, b, fs, band: band) }
                    let lag = j.ms - m.ms, near = aligned || (was && abs(lag - expect) < 3), heard = Measure.heard(mac: m.z, ext: j.z, near: near), ok = heard == .both
                    trace(String(format: "%@ %@ %.0f kHz %.2f ms (z %.0f/%.0f)", aligned ? "verify" : "probe", ok ? "ok" : "\(heard)", Measure.bands[band].lo / 1000, lag, m.z, j.z))
                    DispatchQueue.main.async { self.probing = false; self.sure = m.z > 20 && j.z > 20; done(ok ? lag : nil, heard) } } } }
    }
    /// end-to-end: sends the test signal through the real delay line and listens for what is left
    func verify() { probe(rms: 0.003, seconds: 4, aligned: true) { v, _ in self.note = v.map { String(format: L("확인: 두 소리가 %.2fms 차이로 도착해요", "Checked: arrivals differ by %.2f ms"), abs($0 + self.seatOffset)) } ?? L("주변이 시끄러워 확인하지 못했어요", "Too noisy to check") } }
    func resync() { locked = false; trouble = nil; nextProbe = .distantPast; weak = 0; pending = nil }

    // MARK: seat calibration
    var microphones: [Speaker] { devices().filter { hasStreams($0, inScope) && ![kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeBuiltIn].contains(transport($0)) }.map { Speaker(id: uid($0), name: name($0), transport: transport($0)) } }
    func calibrate(mic: Speaker) {
        guard busy.isEmpty, let e = duo.engine, let d = device(mic.id) else { note = L("먼저 두 스피커로 재생해 주세요", "Start playing on both speakers first"); return }
        let fs = duo.fs, g = duo.generation, T = 2.4, slot = 3.0, micOffset = lagNow
        guard let rec = Recorder(d, seconds: 2 * slot + 4) else { note = L("이 마이크를 열지 못했어요", "Could not open this microphone"); return }
        busy = L("테스트음을 듣는 중", "Listening to the test sweep")
        let sig = Measure.sweep(fs, seconds: T, amp: 0.2), n = Int((2 * slot) * fs); var a = [Float](repeating: 0, count: n), b = a
        a.replaceSubrange(0..<sig.count, with: sig); let o = Int(slot * fs); b.replaceSubrange(o..<o + sig.count, with: sig)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard self.duo.alive(g) else { _ = rec.stop(); self.busy = ""; return }
            let p0 = rec.position; hj_probe(e, a, b, Int32(n), 0, 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2 * slot + 0.9) { let r = rec.stop(); self.busy = L("계산하는 중", "Working it out")
                DispatchQueue.global(qos: .userInitiated).async {
                    let x = Measure.resample(Array(r[min(p0, r.count)...]), rec.fs, fs); let ok = x.count > o + sig.count
                    let ra = ok ? Measure.response(x[0..<o], sig, fs) : (0, [], 0), rb = ok ? Measure.response(x[o...], sig, fs) : (0, [], 0)
                    DispatchQueue.main.async { self.busy = ""; self.finish(ra, rb, micOffset: micOffset, mic: mic.name) } } } }
    }
    private func finish(_ a: (ms: Double, dB: [Double], snr: Double), _ b: (ms: Double, dB: [Double], snr: Double), micOffset: Double, mic: String) {
        trace(String(format: "seat a %.1f snr %.0f, b %.1f snr %.0f", a.ms, a.snr, b.ms, b.snr))
        guard a.snr > 28, b.snr > 28 else { note = L("소리가 너무 작거나 주변이 시끄러워요. 음량을 조금 올리고 다시 해 주세요", "Too quiet or too noisy. Turn it up a little and retry"); return }
        var n = s; n.roomMic = mic; n.roomOn = true; let F = Design.roomF, mid = F.indices.filter { F[$0] >= 300 && F[$0] <= 3000 }
        n.roomA = Measure.correction(a.dB, from: 90, to: 9000)
        let la = mid.map { a.dB[$0] }.reduce(0, +) / Double(mid.count), off = (b.ms - a.ms) - micOffset; if abs(off) < 8 { n.seatOffsetMs = off }
        n.tuneMidA = la - macLevel(lastVirtual); n.tuneB = b.dB.map { $0 - VolumeMap.level(s.extLevels, s.lastExternal) }; retune(&n)
        note = L("내 자리에 맞췄어요: 시간, 음량 균형, 울림", "Tuned to your seat: timing, balance and room")
        s = n
    }
    /// recompute the external speaker's level and curve from the last measurement
    func retune(_ n: inout Settings) {
        if n.tuneB.isEmpty && !n.woofer { n.roomB = []; n.extTrimDB = 0; return }
        let d = Tuning.design(midA: n.tuneMidA, earB: n.tuneB.isEmpty ? Tuning.typical : n.tuneB, woofer: n.woofer, compact: n.compact); n.roomB = d.curve; n.extTrimDB = d.trim; n.roomOn = true
        trace(String(format: "tune woofer %d midA %.1f trim %+.1f ", n.woofer ? 1 : 0, n.tuneMidA, d.trim) + [50, 63, 80, 100, 125, 160, 200, 400, 1000, 4000].map { f in String(format: "%.0f:%+.1f", f, Design.interp(Design.roomF, d.curve, f)) }.joined(separator: " "))
    }
    /// woofer: the external speaker carries the bass and the MacBook the voices
    func setWoofer(_ on: Bool) { var n = s; n.woofer = on; if on { n.extBands = Sound.flat }; retune(&n); s = n }
    func clearSeat() { var n = s; n.roomA = []; n.tuneB = []; n.tuneMidA = 0; n.seatOffsetMs = nil; n.roomMic = ""; retune(&n); s = n; note = "" }
}

/// a short blind comparison that ends in a personal tone curve
struct Taste {
    static let keys: [WritableKeyPath<Settings, Double>] = [\.tasteBass, \.tasteTreble, \.tasteMid]
    static let plan: [(Int, Double)] = [(0, 3), (1, 2.5), (2, 2), (0, 1.5), (1, 1.2), (2, 1)]
    var base: Settings
    var round = 0
    var aIsPlus = Bool.random()
    var playingA = true
    var title: String { L("\(round + 1) / \(Self.plan.count)", "\(round + 1) of \(Self.plan.count)") }
    func variant(_ a: Bool) -> Settings { var v = base; let (k, d) = Self.plan[round]; v[keyPath: Self.keys[k]] += (a == aIsPlus) ? d : -d; v.tasteOn = true; return v }
}
extension Controller {
    private func apply(_ v: Settings) { var n = s; n.tasteBass = v.tasteBass; n.tasteMid = v.tasteMid; n.tasteTreble = v.tasteTreble; n.tasteOn = v.tasteOn; s = n }
    func tasteStart() { bypass = false; var b = s; b.tasteBass = 0; b.tasteMid = 0; b.tasteTreble = 0; taste = Taste(base: b); apply(taste!.variant(true)) }
    func tastePlay(_ a: Bool) { taste?.playingA = a; if let t = taste { apply(t.variant(a)) } }
    func tastePick(_ a: Bool?) {
        guard var t = taste else { return }; if let a { t.base = t.variant(a) }
        t.round += 1; t.aIsPlus = Bool.random(); t.playingA = true
        if t.round >= Taste.plan.count { taste = nil; var b = t.base; b.tasteOn = true; apply(b); note = L("내 취향을 저장했어요. 모든 장면에 함께 적용돼요", "Saved your taste. It applies to every scene") } else { taste = t; apply(t.variant(true)) }
    }
    func tasteCancel() { guard taste != nil else { return }; taste = nil; var b = s; b.tasteBass = 0; b.tasteMid = 0; b.tasteTreble = 0; apply(b) }
}

/// a tiny helper waits for the speaker, so the app itself is not running until it is needed
enum AutoStart {
    static let label = "io.github.hanbeenmoon.hapju.watch"
    static var plist: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist") }
    private static var helper: String { Bundle.main.bundlePath + "/Contents/MacOS/HapjuWatch" }
    static var current: Bool { ((NSDictionary(contentsOf: plist)?["ProgramArguments"] as? [String])?.first) == helper }
    static func set(_ on: Bool) {
        func ctl(_ a: [String]) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = a; p.standardError = nil; try? p.run(); p.waitUntilExit() }
        ctl(["bootout", "gui/\(getuid())/\(label)"]); guard on else { try? FileManager.default.removeItem(at: plist); return }
        let d: [String: Any] = ["Label": label, "ProgramArguments": [helper], "RunAtLoad": true, "KeepAlive": true, "ProcessType": "Background", "LimitLoadToSessionType": "Aqua"]
        try? FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        (d as NSDictionary).write(to: plist, atomically: true); ctl(["bootstrap", "gui/\(getuid())", plist.path])
    }
}
