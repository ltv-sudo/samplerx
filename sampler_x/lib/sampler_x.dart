/// Sampler X: a pure-Dart offline music sampler.
///
/// Start with [WavCodec], [Mp3Codec] or [AudioDecoder] to load samples
/// (and [SamplePrep] to prepare recordings), build an [Instrument] from
/// [SampleZone]s, describe a [Sequence] and render it with
/// [SequenceRenderer]. See `README.md` and `doc/AGENT_GUIDE.md`.
library;

export 'src/audio_buffer.dart';
export 'src/dsp/util.dart'
    show
        dbToGain,
        gainToDb,
        midiNoteToFrequency,
        frequencyToMidiNote,
        semitonesToRatio,
        NoteNames;
export 'src/wav/wav_codec.dart';
export 'src/mp3/mp3_codec.dart';
export 'src/audio_decoder.dart';
export 'src/dsp/loudness.dart';
export 'src/dsp/analysis.dart';
export 'src/dsp/loop_tools.dart';
export 'src/dsp/processing.dart';
export 'src/dsp/resampler.dart' show Interpolation;
export 'src/envelope.dart' hide EnvelopeGenerator;
export 'src/humanize.dart';
export 'src/instrument.dart' hide RoundRobinState;
export 'src/json/sampler_json.dart';
export 'src/round_robin.dart' show RoundRobinMemory;
export 'src/sample.dart';
export 'src/sample_prep.dart';
export 'src/zone.dart';
export 'src/render/renderer.dart';
export 'src/sequence.dart';
export 'src/wav/repeated_wav.dart';
