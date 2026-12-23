<img src="docs/icon.png" width="96" alt="">

# Hapju

**Play your Mac and a Bluetooth speaker as one instrument, in time.** *Hapju* (합주) is Korean for playing together.

[한국어](README.ko.md)

![Hapju window: equaliser, scenes, and a map of the desk](docs/window.png)

macOS can already send sound to two outputs at once, but a Bluetooth speaker plays about a tenth of a second late, the volume keys stop working, and the gap changes over time. On the speaker Hapju was built with, the delay was anywhere from 95 to 165 ms, different almost every time playback restarted, and it kept slipping by about 0.7 ms per minute. No fixed setting can stay in sync with that, so Hapju keeps measuring.

## What it does

- **Stays in sync.** A few seconds after playback starts, and then every 15 seconds to 5 minutes, a very quiet 17–19 kHz signal, above what most adults hear, goes to both speakers. It is only sent while something is playing, and never drops into the audible range unless you allow that in the settings, for speakers that cannot play that high. The Mac's microphone hears when each one arrives, and the faster speaker waits. In our tests the two arrivals at the microphone were within 0.2 ms.
- **Adds one entry to the Sound menu**, such as "MacBook + Speaker", with working volume keys. It appears when the speaker connects and disappears when it leaves.
- **Runs only when needed.** A small event-driven helper opens the app when your speaker connects. The app quits when the speaker disconnects.
- **Shapes the sound** in a native Mac window: draggable equaliser over a live spectrum of each speaker, nine scenes, and a map of your desk where moving a speaker changes the actual delay.
- **Matches volume at every step.** Bluetooth speakers do not follow the Mac's volume scale: ours moved 6 dB per step at the bottom and 2 dB at the top. Hapju measures every step once, and the volume keys then move both speakers equally.
- **Treats each speaker on its own.** Separate level and equaliser for the Mac and the external speaker.
- **Balances itself.** *Tune automatically* works out how loud each speaker is where you sit, using only the Mac's microphone, and sets the external speaker's level and tone. *As a woofer* gives it the bass and leaves voices to the Mac.
- **Finds your taste.** Six quick A/B choices at matched loudness produce a personal tone curve.

## Under the hood

| Part | Technique |
|---|---|
| Time | Pseudo-noise cross-correlation, drift prediction between measurements, geometry of the listening position |
| Clocks | Private aggregate device; the external speaker is the master, the built-in one is resampled to follow |
| Tone | One 8192-tap minimum-phase FIR per speaker (EQ, seat correction, loudness and role in a single filter), partitioned convolution |
| Low volume | ISO 226:2003 equal-loudness compensation that follows the volume |
| Volume | Per-step loudness table for each speaker; the external one uses its nearest louder step plus a digital trim |
| Balance | The Mac's microphone sits right beside its own speakers, so direct levels mislead. The reverberant tail gives each speaker's true output; distances from the desk map give the level at the listener |
| Seat correction | Log-sweep impulse responses, 1/3-octave smoothing; bass is never boosted below the speaker's own limit |
| Two-way mode | 4th-order Linkwitz–Riley crossover: the external speaker becomes the subwoofer |
| Stage | Recursive crosstalk cancellation for the built-in pair, mid/side width |
| Space | Eight-line feedback delay network, played mostly by the speaker behind the screen |
| Small speakers | Psychoacoustic bass (harmonics of the notes the drivers cannot reach); a deep-bass guard that turns down only the notes a portable speaker would break up on |
| Level | BS.1770 loudness levelling, three-band night compression, look-ahead true-peak limiter |
| Comparison | "Compare original" switches at matched loudness, so louder never wins by itself |

With everything switched on, the engine used under 1% of one Apple silicon core in the offline test. The open window uses more because it draws a live spectrum.

## Install

Needs macOS 14.4 or later and the Xcode command line tools. Developed and tested on one Apple silicon MacBook Pro with macOS 26 and one Bluetooth speaker; reports from other setups are welcome.

```sh
git clone https://github.com/HanbeenMoon/hapju.git
cd hapju
./install.sh
```

The script builds everything on your Mac and asks for your administrator password once, to copy the output device to `/Library/Audio/Plug-Ins/HAL` and restart the sound service. Read [install.sh](install.sh) first; it is short. There are no prebuilt downloads.

macOS then asks for permissions:

| Permission | Why |
|---|---|
| Microphone | To hear when each speaker's signal arrives |
| System audio recording | To pick up the sound sent to the Hapju output |
| Bluetooth | Only for Connect and Disconnect in the menu |

`./uninstall.sh` removes the app, output device, helper and settings.

## Privacy

Hapju has no network code. Microphone audio is analysed in memory for the few seconds of a measurement and discarded. The orange microphone dot appears during each one. Settings and a small text log, which holds timings and no audio, stay in `~/Library/Application Support/Hapju`.

## Good to know

- Press **⌃⌥J** to switch between both speakers and the Mac alone.
- *Tune automatically* relies on the distances in the desk map, so drag the speaker and yourself to roughly the right places first. *Measure my seat*, with an iPhone or external microphone at ear height, is more exact.
- The test sweep is audible. Start at a moderate volume.
- With the lid closed the built-in microphone is unavailable, so Hapju keeps using its last measurement.
- When nothing plays, the audio engine sleeps. Apps that hold the output open while silent, such as some voice chat apps, keep it idling at close to no CPU instead.
- Sound is delayed by roughly 0.15 seconds. The output reports this to macOS, so video players that honour it keep lip sync. Games and live instruments will feel late.
- Rebuilding with the default ad-hoc signature makes macOS ask for permissions again. Set `HAPJU_SIGN` to a code-signing identity to avoid that.

## Development

`./test.sh` runs the offline tests without touching an audio device. `./build.sh` builds without installing.

```
Sources/Driver   virtual output device (C, AudioServerPlugIn)
Sources/Engine   real-time audio engine (C, Accelerate)
Sources/App      measurement, filter design, interface (Swift, SwiftUI)
Sources/Watch    helper that waits for the speaker (C)
```

## Licence

[MIT No Attribution](LICENSE): use it for anything, no credit needed. No third-party code is included.
