import SwiftUI

struct RootView: View {
    @ObservedObject var c: Controller; @State private var settings = false
    @State private var seat = false
    var body: some View {
        VStack(spacing: 12) {
            header
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 12) { scenes; Card { levels } }.frame(width: 192)
                VStack(spacing: 12) { Card { EQView(c: c) }; Card { dials } }
                VStack(spacing: 12) {
                    Card(pad: 0) { VStack(spacing: 0) { DeskView(c: c).frame(minHeight: 220); Divider().overlay(T.line); SyncView(c: c).padding(14) } }
                    Card { tools }
                }.frame(width: 268)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16).background(T.bg).foregroundStyle(T.ink).preferredColorScheme(.dark)
        .overlay { if c.leveling != nil { cover { LevelView(c: c) } } else if c.taste != nil { cover { TasteView(c: c) } } else if !c.driverInstalled { cover { empty("wrench.and.screwdriver", L("출력 장치가 없어요", "The output device is missing"), L("터미널에서 install.sh를 다시 실행해 주세요", "Run install.sh again in Terminal")) } } else if c.s.speakerUID.isEmpty { cover { FirstRun(c: c) } } else if !c.present { cover { VStack(spacing: 16) { empty("hifispeaker", L("\(josa(c.s.label, "을", "를")) 기다리고 있어요", "Waiting for \(c.s.label)"), L("스피커를 켜면 자동으로 함께 재생돼요", "Turn it on and both will play together")); if c.isBluetooth { Button(c.busy.isEmpty ? L("지금 연결", "Connect now") : c.busy) { c.connect() }.buttonStyle(Pill(on: true, tint: T.ext)).disabled(!c.busy.isEmpty) }; if !c.note.isEmpty { Text(c.note).font(.system(size: 12)).foregroundStyle(T.dim) }; Button(L("다른 스피커 고르기", "Choose another speaker")) { c.s.speakerUID = "" }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(T.dim) } } } }
        .animation(.snappy(duration: 0.25), value: c.s.scene)
    }
    func cover<V: View>(@ViewBuilder _ v: () -> V) -> some View { ZStack { T.bg.opacity(0.9); v().padding(28).frame(width: 420).background(T.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous)) } }
    func empty(_ i: String, _ t: String, _ d: String) -> some View { VStack(spacing: 8) { Image(systemName: i).font(.system(size: 30)).foregroundStyle(T.ext).padding(.bottom, 4); Text(t).font(.system(size: 16, weight: .semibold)); Text(d).font(.system(size: 12.5)).foregroundStyle(T.dim).multilineTextAlignment(.center) } }

    var header: some View {
        HStack(spacing: 10) {
            Text(c.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Text(c.busy.isEmpty ? (c.note.isEmpty ? (c.running ? L("함께 재생 중", "Playing together") : c.active ? L("소리를 기다리는 중", "Waiting for sound") : L("지금은 다른 출력으로 듣는 중", "Another output is selected")) : c.note) : c.busy + "…").font(.system(size: 12)).foregroundStyle(T.dim).lineLimit(1).truncationMode(.tail)
            Spacer()
            Button { c.bypass.toggle() } label: { Text(c.bypass ? L("원음 듣는 중", "Hearing original") : L("원음과 비교", "Compare original")) }.buttonStyle(Pill(on: c.bypass)).disabled(!c.running).help(L("같은 크기로 맞춘 원래 소리와 바로 바꿔 들어요", "Switches to the original at matched loudness"))
            Toggle("", isOn: Binding(get: { c.active }, set: { c.select($0) })).toggleStyle(.switch).tint(T.mac).labelsHidden().accessibilityLabel(L("함께 듣기", "Play together")).disabled(!c.present)
            Button { settings.toggle() } label: { Image(systemName: "slider.horizontal.3").font(.system(size: 14)).frame(width: 28, height: 28).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(L("설정", "Settings")).popover(isPresented: $settings, arrowEdge: .bottom) { SettingsView(c: c) }
        }.frame(height: 40).padding(.leading, 68).padding(.top, 2)
    }
    var scenes: some View {
        ScrollView(showsIndicators: false) { VStack(spacing: 2) { ForEach(Scene.all) { x in let on = c.s.scene == x.id, edited = on && !same(x.sound, c.s.sound)
            Button { var n = c.s; let keep = (n.sound.role, n.sound.crossover, n.sound.autoLevel, n.sound.loudness); n.scene = x.id; n.sound = x.sound; if x.id != "pure" && x.id != "party" { (n.sound.role, n.sound.crossover, n.sound.autoLevel, n.sound.loudness) = (keep.0, keep.1, true, true) }; c.s = n } label: {
                HStack(spacing: 11) { Image(systemName: x.icon).font(.system(size: 15)).foregroundStyle(on ? T.mac : T.dim).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) { HStack(spacing: 5) { Text(x.title).font(.system(size: 13, weight: on ? .semibold : .regular)); if edited { Text(L("고침", "edited")).font(.system(size: 10)).foregroundStyle(T.ext) } }; Text(x.sub).font(.system(size: 10.5)).foregroundStyle(T.dim).lineLimit(1).minimumScaleFactor(0.85) }; Spacer(minLength: 0) }
                .padding(.horizontal, 10).frame(height: 48).background(on ? T.card : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []) } } }
    }
    func same(_ a: Sound, _ b: Sound) -> Bool { zip(a.bands, b.bands).allSatisfy { $0.f == $1.f && $0.g == $1.g && $0.q == $1.q } && a.bands.count == b.bands.count && [a.width, a.stage, a.space, a.dialogue, a.night, a.warmth, a.bass, a.vinyl, a.rain] == [b.width, b.stage, b.space, b.dialogue, b.night, b.warmth, b.bass, b.vinyl, b.rain] }
    var dials: some View {
        HStack(spacing: 0) {
            Dial(title: L("깊은 저음", "Deep bass"), help: L("작은 스피커가 못 내는 저음을 배음으로 느끼게 해요", "Implies notes the drivers cannot reach by adding their harmonics"), value: $c.s.sound.bass)
            Dial(title: L("입체 무대", "Stage"), help: L("왼쪽 소리가 오른쪽 귀로 새는 걸 지워서 화면 밖까지 넓혀요. 정면에서 들을 때 가장 좋아요", "Cancels left-to-right leakage so the stage extends past the screen. Best heard from straight ahead"), value: $c.s.sound.stage, tint: T.mac)
            Dial(title: L("공간 울림", "Space"), help: L("화면 뒤 스피커가 공연장의 울림을 맡아요", "The speaker behind the screen plays the hall"), value: $c.s.sound.space, tint: T.ext)
            Dial(title: L("또렷한 대사", "Dialogue"), help: L("가운데 목소리를 앞으로 꺼내요", "Brings centred voices forward"), value: $c.s.sound.dialogue)
            Dial(title: L("진공관", "Warmth"), help: L("부드러운 배음을 더해요", "Adds soft tube harmonics"), value: $c.s.sound.warmth)
            Dial(title: L("밤 모드", "Night"), help: L("작은 소리는 들리게, 큰 소리는 안 놀라게", "Lifts quiet parts, tames loud ones"), value: $c.s.sound.night)
            Dial(title: L("바늘 소리", "Needle"), help: L("레코드 표면의 잡음", "Record surface noise"), value: $c.s.sound.vinyl)
            Dial(title: L("창밖 비", "Rain"), help: L("화면 뒤 스피커에서만 비가 내려요", "Rain, only from the speaker behind the screen"), value: $c.s.sound.rain, tint: T.ext)
        }
    }
    var levels: some View {
        VStack(alignment: .leading, spacing: 12) { level(c.macName, T.mac, $c.s.macDB); level(c.s.label.isEmpty ? L("외부", "External") : c.s.label, T.ext, $c.s.extDB) }
    }
    func level(_ n: String, _ col: Color, _ v: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) { Circle().fill(col).frame(width: 7, height: 7); Text(n).lineLimit(1); Spacer(); Text(abs(v.wrappedValue) < 0.25 ? "0" : String(format: "%+.1f dB", v.wrappedValue)).monospacedDigit().foregroundStyle(T.dim) }.font(.system(size: 12))
            Slider(value: v, in: -20...12).controlSize(.small).tint(col).accessibilityLabel(L("\(n) 음량", "\(n) level"))
        }.onTapGesture(count: 2) { v.wrappedValue = 0 }.help(L("음량 키로 정한 크기에 더하거나 빼요. 두 번 누르면 0", "Added to the level set with the volume keys. Double-click for 0"))
    }
    var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { seat.toggle() } label: { row("mic", L("내 자리에서 재기", "Measure my seat"), c.s.roomMic.isEmpty ? L("아이폰을 머리 자리에 두고 7초", "Hold an iPhone where your head is, 7 seconds") : L("\(c.s.roomMic)로 맞춤", "Tuned with \(c.s.roomMic)")) }.buttonStyle(.plain)
                .popover(isPresented: $seat, arrowEdge: .leading) { VStack(alignment: .leading, spacing: 10) {
                    Text(L("어느 마이크로 잴까요?", "Which microphone?")).font(.system(size: 13, weight: .semibold))
                    Text(L("큰 테스트음이 두 번 나요. 아이폰이나 외장 마이크를 귀 높이에 두면 두 스피커를 모두 보정하고, 맥 마이크로는 외부 스피커의 저음만 보정해요.", "You will hear two sweeps. An iPhone or external microphone at ear height corrects both speakers; the built-in one only corrects the external bass.")).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(c.microphones) { m in Button { seat = false; c.calibrate(mic: m) } label: { Label(m.name, systemImage: m.transport == 0x626c746e ? "laptopcomputer" : "iphone") }.buttonStyle(.link) }
                    if !c.s.roomMic.isEmpty { Divider(); Button(L("보정 지우기", "Remove calibration")) { seat = false; c.clearSeat() }.buttonStyle(.link) } }.padding(16).frame(width: 280) }
            Button { c.levelStart() } label: { row("speaker.wave.2", L("음량 맞추기", "Match volume"), c.s.levelsMeasured ? L("모든 음량에서 같은 크기로", "Equal at every volume step") : L("스피커마다 한 번, 30초", "Once per speaker, 30 seconds")) }.buttonStyle(.plain)
            Button { c.tasteStart() } label: { row("ear", L("내 취향 찾기", "Find my taste"), c.s.tasteBass == 0 && c.s.tasteTreble == 0 && c.s.tasteMid == 0 ? L("둘 중 고르기 6번이면 끝", "Six quick either-or choices") : L("내 곡선이 적용돼 있어요", "Your curve is applied")) }.buttonStyle(.plain)
        }.disabled(!c.running || !c.busy.isEmpty).opacity(c.running ? 1 : 0.45)
    }
    func row(_ i: String, _ t: String, _ d: String) -> some View { HStack(spacing: 11) { Image(systemName: i).font(.system(size: 14)).foregroundStyle(T.ink).frame(width: 32, height: 32).background(T.raised, in: Circle()); VStack(alignment: .leading, spacing: 2) { Text(t).font(.system(size: 12.5, weight: .medium)).foregroundStyle(T.ink); Text(d).font(.system(size: 10.5)).foregroundStyle(T.dim).lineLimit(1).minimumScaleFactor(0.85) }; Spacer(minLength: 0) }.contentShape(Rectangle()) }
}

struct FirstRun: View { @ObservedObject var c: Controller
    var body: some View { VStack(alignment: .leading, spacing: 12) {
        Text(L("함께 울릴 스피커를 골라 주세요", "Choose the speaker to pair")).font(.system(size: 16, weight: .semibold)); Text(L("지금 맥에 연결된 출력만 보여요", "Only outputs connected right now are listed")).font(.system(size: 12)).foregroundStyle(T.dim)
        ForEach(c.speakers) { x in Button { c.choose(x) } label: { HStack { Image(systemName: "hifispeaker").foregroundStyle(T.ext); Text(x.name); Spacer() }.padding(12).background(T.raised, in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle()) }.buttonStyle(.plain) }
        if c.speakers.isEmpty { Text(L("연결된 스피커가 없어요. 블루투스 설정에서 먼저 연결해 주세요", "No speaker is connected. Pair one in Bluetooth settings first")).font(.system(size: 12)).foregroundStyle(T.dim) } } }
}
struct TasteView: View { @ObservedObject var c: Controller
    var body: some View { VStack(spacing: 18) {
        HStack { Text(L("어느 쪽이 더 좋아요?", "Which do you prefer?")).font(.system(size: 17, weight: .semibold)); Spacer(); Text(c.taste?.title ?? "").font(.system(size: 12).monospacedDigit()).foregroundStyle(T.dim) }
        HStack(spacing: 12) { side(true, "A"); side(false, "B") }
        Text(L("음악을 틀어 둔 채 번갈아 눌러 들어 보세요. 크기는 같게 맞춰져 있어요", "Keep music playing and switch back and forth. Loudness is matched")).font(.system(size: 12)).foregroundStyle(T.dim).multilineTextAlignment(.center)
        HStack { Button(L("그만두기", "Cancel")) { c.tasteCancel() }.buttonStyle(Pill()); Spacer(); Button(L("차이 모르겠음", "No difference")) { c.tastePick(nil) }.buttonStyle(Pill()) } } }
    func side(_ a: Bool, _ t: String) -> some View { let on = c.taste?.playingA == a
        return VStack(spacing: 10) { Button { c.tastePlay(a) } label: { VStack(spacing: 6) { Text(t).font(.system(size: 34, weight: .semibold)); Text(on ? L("듣는 중", "Playing") : L("들어 보기", "Listen")).font(.system(size: 11.5)) }.foregroundStyle(on ? T.bg : T.ink).frame(maxWidth: .infinity).frame(height: 110).background(on ? T.mac : T.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).contentShape(Rectangle()) }.buttonStyle(.plain); Button(L("이게 더 좋아", "I prefer this")) { c.tastePick(a) }.buttonStyle(Pill()) } }
}
struct LevelView: View { @ObservedObject var c: Controller
    var body: some View { let l = c.leveling ?? Leveling()
        VStack(alignment: .leading, spacing: 16) {
            switch l.stage {
            case .measuring:
                Text(L("음량 칸마다 재고 있어요", "Measuring every volume step")).font(.system(size: 17, weight: .semibold)); Text(L("짧은 소리가 여러 번 나요. 25초만 조용히 기다려 주세요", "You will hear short sweeps. Please stay quiet for 25 seconds")).font(.system(size: 12.5)).foregroundStyle(T.dim); ProgressView(value: l.progress).tint(T.mac)
            case .failed:
                Text(L("잘 듣지 못했어요", "Could not hear it well")).font(.system(size: 17, weight: .semibold)); Text(L("주변이 조용할 때 다시 해 주세요", "Try again when it is quieter")).font(.system(size: 12.5)).foregroundStyle(T.dim); HStack { Spacer(); Button(L("닫기", "Close")) { c.levelDone(false) }.buttonStyle(Pill()) }
            case .listening:
                Text(L("두 소리가 같은 크기로 들리나요?", "Do both sound equally loud?")).font(.system(size: 17, weight: .semibold)); Text(L("\(c.macName), \(c.s.label) 순서로 번갈아 나요. 평소 앉는 자리에서 맞춰 주세요. 한 번만 맞추면 모든 음량에 적용돼요", "\(c.macName) first, then \(c.s.label). Adjust from where you normally sit. Once is enough for every volume")).font(.system(size: 12.5)).foregroundStyle(T.dim).fixedSize(horizontal: false, vertical: true)
                Slider(value: $c.s.extTrimDB, in: -15...15) { Text(L("스피커 크기", "Speaker level")) } minimumValueLabel: { Text(L("\(c.s.label) 작게", "Quieter")).font(.system(size: 11)) } maximumValueLabel: { Text(L("크게", "Louder")).font(.system(size: 11)) }.labelsHidden().tint(T.ext)
                HStack { Button(L("그만두기", "Cancel")) { c.levelDone(false) }.buttonStyle(Pill()); Spacer(); Button(L("같게 들려요", "They match")) { c.levelDone(true) }.buttonStyle(Pill(on: true)) }
            } } }
}
struct SettingsView: View { @ObservedObject var c: Controller
    var body: some View { VStack(alignment: .leading, spacing: 14) {
        VStack(alignment: .leading, spacing: 6) { Picker(L("역할", "Roles"), selection: $c.s.sound.role) { ForEach(Role.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented); Text(c.s.sound.role.help).font(.system(size: 11)).foregroundStyle(.secondary) }
        if c.s.sound.role == .sub { slider(L("교차점", "Crossover"), $c.s.sound.crossover, 80...400) { "\(Int($0)) Hz" } }
        slider(L("좌우 폭", "Width"), $c.s.sound.width, 0...2) { "\(Int($0 * 100))%" }
        Divider()
        Toggle(L("곡마다 다른 크기를 고르게", "Even out loudness between tracks"), isOn: $c.s.sound.autoLevel); Toggle(L("작게 들을 때 저음·고음 채우기", "Restore bass and treble at low volume"), isOn: $c.s.sound.loudness)
        Toggle(L("자리 보정 사용", "Use seat correction"), isOn: $c.s.roomOn).disabled(c.s.roomB.isEmpty); Toggle(L("내 취향 곡선 사용", "Use my taste curve"), isOn: $c.s.tasteOn)
        Toggle(L("스피커가 연결되면 자동으로 켜기", "Open automatically when the speaker connects"), isOn: Binding(get: { c.s.autoStart }, set: { c.s.autoStart = $0; AutoStart.set($0) }))
        Divider()
        HStack { Text(L("이름", "Name")).frame(width: 84, alignment: .leading); TextField(c.s.speakerName, text: $c.s.alias).textFieldStyle(.roundedBorder); Button(L("바꾸기", "Change")) { c.s.speakerUID = "" } }
    }.font(.system(size: 12.5)).padding(16).frame(width: 330) }
    func slider(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ f: @escaping (Double) -> String) -> some View { HStack { Text(t).frame(width: 84, alignment: .leading); Slider(value: v, in: r).controlSize(.small); Text(f(v.wrappedValue)).monospacedDigit().frame(width: 52, alignment: .trailing) } }
}
