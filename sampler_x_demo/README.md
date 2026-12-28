# sampler_x_demo

The example app for [`sampler_x`](../sampler_x): a Flutter app for **web,
Android and iOS** that exercises every feature of the package with real
recordings. It runs from a fresh clone; the samples are in
[`assets/samples/`](assets/samples) (CC0, see below).

```bash
flutter run -d chrome
flutter run -d <android-or-ios-device>
```

## Tabs

- **Play**: drum pads with round robins, a ghost-note velocity layer and a
  hi-hat choke (long-press a pad for 8 hits in one render), and a marimba
  keyboard over C2–C7 whose velocity slider switches between the soft,
  medium and loud layers. Each key shows the recorded root it is
  pitch-shifted from.
- **Process**: fades and peak, RMS or LUFS normalization on any sample, with
  the measurements before and after.
- **Env/Loop**: an ADSR/ADR editor and a seamless sample loop (start, end,
  crossfade, continuous or sustain mode) that turns the decaying marimba into
  a sustained tone.
- **Sequence**: an 8-bar song on three tracks (drums, marimba arpeggio and
  bass) rendered at any tempo as a one-shot or a seamless loop, played back
  gaplessly through `just_audio` (or Web Audio on the web), and saved as WAV.
- **Self test**: 20 automated checks of decoding, processing, pitch accuracy,
  round robins (also across renders, with humanizing), velocity layers,
  choke, envelopes, loops, tempo, determinism, JSON save and load, isolates,
  gapless playback and file saving.

Run the self tests without tapping anything:

```bash
flutter run -d <device> --dart-define=SELFTEST=true   # Android, iOS: prints "SELFTEST ..." lines
# web: open the app with ?selftest=1; results also go to the browser console
```

## How the samples are used

[`lib/src/library.dart`](lib/src/library.dart) shows the typical loading
path for an app:

1. List the bundled files with `AssetManifest` and decode each MP3 with
   `AudioDecoder.decode` (pure Dart, the same on every platform).
2. Cut the silence before each attack with `SamplePrep(onset: OnsetTrim())`.
3. Lift each group of samples with one shared gain, so round robins and
   velocity layers keep their natural differences.
4. Measure and correct each marimba note's tuning with
   `SamplePrep(tuning: TuningCorrection())`.
5. Build the instruments: `SampleZone`s for the kit (the mid tom reuses the
   high tom's samples with `tuneCents: -400`), and three `KeyMapper.spread`
   calls, one per velocity layer, for the marimba.

| Drum pad | MIDI note | Files | Notes |
|---|---|---|---|
| Kick | 36 | `KD1-4` | |
| Snare | 38, velocity 41–127 | `SD1-8` | |
| Ghost | 38, velocity 1–40 | `SNR_G1-4` | soft hits and taps |
| Hat closed / open | 42 / 46 | `HHC1-8` / `HHO1-4` | choke group 1 |
| Tom high / mid / floor | 50 / 47 / 43 | `TH1-4` / `TH1-4` / `TF1-4` | mid = high tuned down 400 cents |
| Crash / ride | 49 / 51 | `CC1-4` / `RC1-4` | suspended cymbals, mallet and stick |

Marimba files are named `<note>_<layer>.mp3` with the source library's
octave numbering, in which C3 is middle C, so the app adds 12 to each
note. The layers split the velocity range at 48 and 96.

## Sample credits

Every sample comes from the
[Versilian Community Sample Library](https://github.com/sgossner/VCSL) by
Versilian Studios, released under
[CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) (public
domain). The recordings were renamed, downmixed to mono, shortened and
encoded with `dart run sampler_x:encode_mp3`;
[`assets/samples/README.md`](assets/samples/README.md) lists the source file
of each one.
