# Example app samples

All files here come from the
[Versilian Community Sample Library](https://github.com/sgossner/VCSL)
(VCSL) by Versilian Studios, released under
[CC0 1.0 Universal](https://creativecommons.org/publicdomain/zero/1.0/):
public domain, free for any use, no attribution required (given here
anyway, with thanks).

Each source WAV was renamed, then prepared and encoded with this package's
own tool, which downmixes to mono, cuts the inaudible tail, limits the length
and writes a gapless VBR MP3 with LAME:

```bash
dart run sampler_x:encode_mp3 --out-dir <dir> --max-seconds <s> <wav folder>
```

with `--max-seconds` 1.5 (kick), 1.2 (snare), 0.8 (closed hat), 2.5 (open
hat), 2 (toms), 4 (crash, marimba) and 3 (ride).

| File | VCSL source |
|---|---|
| `drums/CC1.mp3` | `Idiophones/Struck Idiophones/Suspended Cymbal 1/susCymb1_hit_f1.wav` |
| `drums/CC2.mp3` | `Idiophones/Struck Idiophones/Suspended Cymbal 1/susCymb1_hit_fff1.wav` |
| `drums/CC3.mp3` | `Idiophones/Struck Idiophones/Suspended Cymbal 2/susCymb2_hit_f1.wav` |
| `drums/CC4.mp3` | `Idiophones/Struck Idiophones/Suspended Cymbal 2/susCymb2_hit_fff1.wav` |
| `drums/HHC1.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v1_rr1_Mid.wav` |
| `drums/HHC2.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v1_rr2_Mid.wav` |
| `drums/HHC3.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v2_rr1_Mid.wav` |
| `drums/HHC4.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v2_rr2_Mid.wav` |
| `drums/HHC5.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v3_rr1_Mid.wav` |
| `drums/HHC6.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v3_rr2_Mid.wav` |
| `drums/HHC7.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v4_rr1_Mid.wav` |
| `drums/HHC8.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v4_rr2_Mid.wav` |
| `drums/HHO1.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitO_rr1_Mid.wav` |
| `drums/HHO2.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitO_rr2_Mid.wav` |
| `drums/HHO3.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitLoose_rr1_Mid.wav` |
| `drums/HHO4.mp3` | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitLoose_rr2_Mid.wav` |
| `drums/KD1.mp3` | `Membranophones/Struck Membranophones/Bass Drum 1/BDrumNew_hit_v5_rr1_Sum.wav` |
| `drums/KD2.mp3` | `Membranophones/Struck Membranophones/Bass Drum 1/BDrumNew_hit_v5_rr2_Sum.wav` |
| `drums/KD3.mp3` | `Membranophones/Struck Membranophones/Bass Drum 1/BDrumNew_hit_v7_rr1_Sum.wav` |
| `drums/KD4.mp3` | `Membranophones/Struck Membranophones/Bass Drum 1/BDrumNew_hit_v7_rr2_Sum.wav` |
| `drums/RC1.mp3` | `Idiophones/Struck Idiophones/Suspended Cymbal 1/susCymb1_hit_stick_f1.wav` |
| `drums/RC2.mp3` | `Idiophones/Struck Idiophones/Suspended Cymbal 1/susCymb1_hit_stick_mp1.wav` |
| `drums/RC3.mp3` | `Idiophones/Struck Idiophones/Suspended Cymbal 2/susCymb2_hit_stick_mf1.wav` |
| `drums/RC4.mp3` | `Idiophones/Struck Idiophones/Suspended Cymbal 2/susCymb2_hit_stick_mp1.wav` |
| `drums/SD1.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v5_rr1_Mid.wav` |
| `drums/SD2.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v5_rr2_Mid.wav` |
| `drums/SD3.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v6_rr1_Mid.wav` |
| `drums/SD4.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v6_rr2_Mid.wav` |
| `drums/SD5.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v7_rr1_Mid.wav` |
| `drums/SD6.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v7_rr2_Mid.wav` |
| `drums/SD7.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v9_rr1_Mid.wav` |
| `drums/SD8.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v9_rr2_Mid.wav` |
| `drums/SNR_G1.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v3_rr1_Mid.wav` |
| `drums/SNR_G2.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v3_rr2_Mid.wav` |
| `drums/SNR_G3.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_taps_v4_rr1_Mid.wav` |
| `drums/SNR_G4.mp3` | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_taps_v4_rr2_Mid.wav` |
| `drums/TF1.mp3` | `Membranophones/Struck Membranophones/Tom 2/Stick/TomL_HitS_v3_rr1_Mid.wav` |
| `drums/TF2.mp3` | `Membranophones/Struck Membranophones/Tom 2/Stick/TomL_HitS_v3_rr2_Mid.wav` |
| `drums/TF3.mp3` | `Membranophones/Struck Membranophones/Tom 2/Stick/TomL_HitS_v4_rr1_Mid.wav` |
| `drums/TF4.mp3` | `Membranophones/Struck Membranophones/Tom 2/Stick/TomL_HitS_v4_rr2_Mid.wav` |
| `drums/TH1.mp3` | `Membranophones/Struck Membranophones/Tom 1/Stick/TomH_HitS_v3_rr1_Mid.wav` |
| `drums/TH2.mp3` | `Membranophones/Struck Membranophones/Tom 1/Stick/TomH_HitS_v3_rr2_Mid.wav` |
| `drums/TH3.mp3` | `Membranophones/Struck Membranophones/Tom 1/Stick/TomH_HitS_v4_rr1_Mid.wav` |
| `drums/TH4.mp3` | `Membranophones/Struck Membranophones/Tom 1/Stick/TomH_HitS_v4_rr2_Mid.wav` |
| `marimba/B2_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_B2_loud_01.wav` |
| `marimba/B2_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_B2_med_01.wav` |
| `marimba/B2_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_B2_soft_01.wav` |
| `marimba/B4_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_B4_loud_01.wav` |
| `marimba/B4_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_B4_med_01.wav` |
| `marimba/B4_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_B4_soft_01.wav` |
| `marimba/C2_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C2_loud_01.wav` |
| `marimba/C2_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C2_med_01.wav` |
| `marimba/C2_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C2_soft_01.wav` |
| `marimba/C4_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C4_loud_01.wav` |
| `marimba/C4_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C4_med_01.wav` |
| `marimba/C4_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C4_soft_01.wav` |
| `marimba/C6_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C6_loud_01.wav` |
| `marimba/C6_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C6_med_01.wav` |
| `marimba/C6_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_C6_soft_01.wav` |
| `marimba/F1_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F1_loud_01.wav` |
| `marimba/F1_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F1_med_01.wav` |
| `marimba/F1_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F1_soft_01.wav` |
| `marimba/F3_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F3_loud_01.wav` |
| `marimba/F3_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F3_med_01.wav` |
| `marimba/F3_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F3_soft_01.wav` |
| `marimba/F5_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F5_loud_01.wav` |
| `marimba/F5_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F5_med_01.wav` |
| `marimba/F5_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_F5_soft_01.wav` |
| `marimba/G2_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_G2_loud_01.wav` |
| `marimba/G2_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_G2_med_01.wav` |
| `marimba/G2_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_G2_soft_01.wav` |
| `marimba/G4_loud.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_G4_loud_01.wav` |
| `marimba/G4_med.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_G4_med_01.wav` |
| `marimba/G4_soft.mp3` | `Idiophones/Struck Idiophones/Marimba/Marimba_hit_Outrigger_G4_soft_01.wav` |
