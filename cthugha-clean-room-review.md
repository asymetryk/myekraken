# Cthugha 5.3 DOS clean-room review

## Scope and Method

This review describes observable behavior of authenticated Cthugha 5.3 DOS artifacts for independent reimplementation. It does not copy source, binaries, palettes, PCX images, MAP files, TAB files, comments, or implementation bodies. Original source terms prohibit commercial use without permission; obtain legal review before commercial or source-derived implementation.

Evidence labels: **Source-confirmed**, **Shipped-doc-confirmed**, **Runtime-observed**, **Secondary**, **Inference**. Source behavior wins when documentation conflicts. `myekraken-conceptualization.md` remains unchanged.

## Evidence and Provenance

| Corpus | URL | MD5 | SHA-256 | Size | Members | Authority |
|---|---|---|---|---:|---:|---|
| `CTHUG53S.ZIP` | https://archive.org/download/mbnet1996/cthug53s.zip | `54aafa4beba515d1d76d2be3df3883b7` | `4786ceec998f8c176d6050ab621949d313c36771235748c4a1ac788916bf6f18` | 183611 | 93 | DOS 5.3 source |
| `CTHUG53.ZIP` | https://archive.org/download/mbnet1996/cthug53.zip | `0d535927d232a74dc39b6d20609afefb` | `476901824f65d37a79f25989b29b9def90767318a2cb32ea9705bc4d31332ac1` | 402793 | 14 | shipped runtime/docs/default data |
| `CTHUG53X.ZIP` | https://archive.org/download/mbnet1996/cthug53x.zip | `919caf8b26d2d6a2082d689601872255` | `e42063105bf0726d0873e17237dc7bd88910afe601aab062f686d0808abfee6f` | 1008893 | 7 | optional assets/tools |

All three archives passed `unzip -t`; source manifest contains 93 members. Temporary extraction and CRLF-normalized reading copies were kept outside repository. No original artifact was added here.

Source review classification: visualization core (`FLAMES.C`, `PETE.C`, `MODES.C`, `DISPLAY.C`, `TRANSLAT.C`, `MAPS.C`, `LUTS.C`); audio/input (`AUDIO*.C`, `SB_DRIVE.C`, mixer headers); controls/configuration (`CTHUGHA.C`, `OPTIONS.C`, `GETOPT.C`, `CMDFILES.C`, `ZORILKEY.C`); CD/UI (`CD*.C`, `INITSCRN.C`, `SHOWP.C`); graphics/platform (`VESA.C`, `HI.C`, `MOUSE.C`, `ENVIRON.C`); support/build-only (headers, libraries, assembler, generated TheDraw assets). Registered sentinels, compile-time `BETA` paths, commented massage code, and declarations without reachable callers are not counted as runtime features.

## Feature Inventory
**Executive summary — importance: critical.** This section is inventory map for implementation scope. Core visual behavior comes from retained-image feedback, audio-seeded waves, display transforms, tables/palettes, translation maps, and automatic selection; CD control is peripheral but user-visible.

| Stable ID | Capability | DOS 5.3 status and evidence |
|---|---|---|
| CR-FEEDBACK-01 | Retained-image flame mutation | Source-confirmed: 15 valid `flamearray[]` entries, `FLAMES.C:80-98`; sentinel follows index 14. |
| CR-WAVE-01 | Audio/image seed selection | Source-confirmed: 24 valid `wavearray[]` entries, `MODES.C:54-82`; sentinel follows index 23. |
| CR-DISPLAY-01 | Display remap/mirror | Source-confirmed: 8 valid `disparray[]` entries, `DISPLAY.C:82-94`. |
| CR-TABLE-01 | Intensity-to-index table | Source-confirmed: 10 initialized tables, `CTHUGHA.C:543-589`. |
| CR-PALETTE-01 | Built-in palette selection | Source-confirmed: 8 declared built-ins plus one generated gradient when internal palettes enabled, `MAPS.C:25-27`, `CTHUGHA.C:261-281`. Runtime count changes with external MAP/PCX assets. |
| CR-TRANSLATE-01 | Destination-to-source image maps | Source-confirmed: up to 20 TAB slots, two 102×320 halves, `TRANSLAT.C:29-38,121-255`. |
| CR-IMAGE-01 | PCX image cycling | Source-confirmed: up to 20 images, `CTHUGHA.C:129-139,296-356,959-1061`; optional and XMS/EMS-dependent. |
| CR-AUDIO-01 | CD/line/microphone capture | Source-confirmed: `AUDIO.C`, `AUDIOSBP.C`, `AUDIOGUS.C`, `AUDIOPAS.C`, `AUDIOSDK.C`. |
| CR-AUTO-01 | Random preset transitions | Source-confirmed: combination path in `CTHUGHA.C:868-954`; default minimum 200 frames plus random 1–750 frames. |
| CR-FFT-01 | Reachable palette-reactive analysis | Source-confirmed but not conventional FFT: `PETE.C:255-373` builds slope/run-length bins and changes palette only; geometry unchanged. |
| CR-CD-01 | CD transport/mixer panel | Source-confirmed: `CDPLYR.C`, `CDROM.C`, `CDMASTER.C`; runtime-visible but not visualization engine. |

Declared capacities differ from selectable counts: `NUMWAVES=24`, `NUMTABLES=10`, and the 8 display entries are separate facts; `NUMMODES=8` is not the wave count. `MAXLUTS=50`, `MAXTRANS=20`, and `MAXPCX=20` are capacities, not shipped valid counts. `FLAMES.C` has 15 valid flames, `MODES.C` 24 valid waves, `DISPLAY.C` 8 valid displays. Invalid registry sentinels and disabled `flag_when` entries are implemented-but-unselectable, not features.

## Visualization Pipeline
**Executive summary — importance: critical.** Every frame evolves one retained indexed image. Translation and flame mutate prior pixels, audio supplies new seeds, optional analysis changes palette, and display presents the result. This ordering matters more than any individual effect.

```mermaid
flowchart LR
  A[retained buff] --> B[optional TAB remap]
  B --> C[selected flame mutation]
  C --> D[stereo sample acquisition]
  D --> E[optional palette analysis]
  E --> F[selected wave seed]
  F --> G[selected display transform]
  G --> H[palette upload and presentation]
  H --> I[counters and input]
```

**Source-confirmed frame order:** `CTHUGHA.C:868-954` calls `flame_cro`; `FLAMES.C:208-297` performs optional translation, flame unless PCX timer is active, `get_stereo`, optional `FFT`, wave, quiet/beat handling, vertical wait, and display. Translation flips `buff`/`shadow`; later flame and wave operate on transformed retained content. Rows 0–199 are visible; rows 200–203 are reserved/cleared. Geometry is 320×204 (`BUFF_WIDTH=320`, `BUFF_HEIGHT=204`, `BUFF_BOTTOM=200`). `buff` and `shadow` are indexed-color 320×204 buffers; display routines present or transform through `shadow`.

Stage contracts:

1. **CR-STATE-01 / retained input:** input is prior indexed `buff`; output remains retained `buff`; bypass only on initial state or PCX timer path.
2. **CR-TRANSLATE-01 / remap:** input retained image and selected 102×320 map halves; output is remapped `shadow`, then buffers flip; bypass when no table or translation disabled.
3. **CR-FEEDBACK-01 / flame:** input retained indexed image; output is in-place neighborhood mutation; bypass while PCX image timer is active.
4. **CR-AUDIO-01 / acquisition:** input selected backend; output unsigned 8-bit `stereo[320][2]` or duplicated mono matrix and peak/noise state.
5. **CR-FFT-01 / palette analysis:** input waveform and current palette; output palette upload only; bypass unless `allow_fft && use_fft`.
6. **CR-WAVE-01 / seed:** input audio matrix, intensity table, retained wave state; output writes new indexed pixels to `buff`.
7. **CR-DISPLAY-01 / presentation:** input `buff`; output remapped/mirrored `shadow` or VGA/VESA presentation.
8. **CR-AUTO-01 / control:** input counters, lock, beat/silence state, and key events; output selector/state changes.

Startup calls hardware/audio setup, palette/PCX loading, `init_pete`, `init_translate`, reserved-row clearing, and table construction (`CTHUGHA.C:396-591`), then sets mode and initial selectors (`CTHUGHA.C:799-828`).

## Flame/Feedback Algorithms
**Executive summary — importance: high.** Flame modes create persistence and motion between audio samples. They are neighborhood feedback and decay filters, not particle physics; they strongly shape the visual identity and combine with every wave family.

All 15 entries mutate retained image neighborhoods; none integrate particle position or force. `divsub` is initialized from a quarter-scale decrement lookup in `PETE.C:35-53`.

| Stable IDs | Original selector labels | Behavioral contract |
|---|---|---|
| CR-FEEDBACK-01..03 | Slow/Left, Left Subtle, Left Fast | Directional four-neighbor averaging with intensity reduction and in-place traversal; fast variant reverses/changes traversal and preserves stronger streaks. `FLAMES.C:369-632,815-1014`. |
| CR-FEEDBACK-04..06 | Up Slow, Up Subtle, Up Fast | Same family, with upward destination displacement and variant reduction/traversal. `FLAMES.C:369-632,815-1014`. |
| CR-FEEDBACK-07..09 | Right Slow, Right Subtle, Right Fast | Same family, with rightward displacement. `FLAMES.C:369-632,815-1014`. |
| CR-FEEDBACK-10..11 | Water, Water Subtle | Forward diffusion pass followed by reverse/reflection pass using opposite vertical taps. `FLAMES.C:634-743,1131-1193`. |
| CR-FEEDBACK-12 | Skyline | Same-row/lateral taps with decay and quarter-scale reduction; produces a low/fading profile. `FLAMES.C:747-813`. |
| CR-FEEDBACK-13 | Weird | Four taps combined with bitwise OR, then decremented and written. `FLAMES.C:1196-1252`. |
| CR-FEEDBACK-14 | Zzz | Two-tap average, decrement, adjacent writes. `FLAMES.C:1311-1356`. |
| CR-FEEDBACK-15 | Fade | No neighborhood geometry; decreases packed channel bytes. `FLAMES.C:1254-1308`. |

### Complete flame selector table

All rows below are `WHEN_ALWAYS` at shipment; state is retained `buff`; audio dependency is indirect because flame runs before audio seeding; each is compatible with every valid wave, display, table, palette, and translation selector unless a user disables its registry flag (`FLAMES.C:80-98`, `OPTIONS.C:99-155`).

| Index | Label / symbol | Gate | Persistent state | Audio dependency | Framebuffer operation | Visual result | Compatible stages | Source anchor |
|---:|---|---|---|---|---|---|---|---|
| 0 | Slow Left / `flame_leftslow` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Four-tap reduced neighborhood, leftward in-place advection. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 1 | Left Subtle / `flame_leftsubtle` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Leftward four-tap diffusion with subtler reduction. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 2 | Left Fast / `flame_leftfast` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Faster/reversed leftward in-place streaking. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 3 | Up Slow / `flame_upslow` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Reduced four-tap upward advection. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 4 | Up Subtle / `flame_upsubtle` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Subtle upward diffusion. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 5 | Up Fast / `flame_upfast` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Faster upward traversal/advection. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 6 | Right Slow / `flame_rightslow` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Reduced four-tap rightward advection. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 7 | Right Subtle / `flame_rightsubtle` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Subtle rightward diffusion. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 8 | Right Fast / `flame_rightfast` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Faster rightward traversal/advection. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 9 | Water / `flame_water` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Forward diffusion plus reverse reflection pass. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 10 | Water Subtle / `flame_watersubtle` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Lower-strength two-pass water/reflection transform. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 11 | Skyline / `flame_skyline` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Same-row/lateral decay profile. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 12 | Weird / `flame_weird` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Bitwise-OR four-tap mixing with decrement. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 13 | Zzz / `flame_zzz` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Two-tap average, decrement, adjacent writes. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |
| 14 | Fade / `flame_fade` | `WHEN_ALWAYS` | retained `buff` | indirect; runs before wave seed | in-place retained-image mutation | Per-channel decay without neighborhood geometry. | all valid wave/display/table/palette/TAB selectors | `FLAMES.C:80-98` |


### Complete wave selector table

All 24 rows are `WHEN_ALWAYS` initially; state is routine-specific persistent coordinates plus retained `buff`; every row consumes audio samples or derived sample values and writes indexed intensity through `table[curtable]`. No cross-stage compatibility gate exists beyond `flag_when` (`MODES.C:54-82`, `OPTIONS.C:129-155`).

| Index | Label / symbol | Gate | Persistent state | Audio dependency | Framebuffer operation | Visual result | Compatible stages | Source anchor |
|---:|---|---|---|---|---|---|---|---|
| 0 | Dot HS / `wave_buff0` | `WHEN_ALWAYS` | none beyond retained `buff` | stereo samples | writes table-mapped dots to `buff` | center/bottom horizontal spread, `>>2` | all valid flame/display/table/palette/TAB | `MODES.C:54-82,202-215` |
| 1 | Dot HL / `wave_buff1` | `WHEN_ALWAYS` | none beyond retained `buff` | stereo samples | writes table-mapped dots to `buff` | larger vertical displacement, `>>1` | all valid flame/display/table/palette/TAB | `MODES.C:54-82,217-231` |
| 2 | Line VW / `wave_buff2` | `WHEN_ALWAYS` | none beyond retained `buff` | stereo samples | writes vertical lines to `buff` | vertical waveform around center | all valid flame/display/table/palette/TAB | `MODES.C:54-82,233-245` |
| 3 | Spike S / `wave_buff3` | `WHEN_ALWAYS` | none beyond retained `buff` | stereo samples | writes amplitude spikes to `buff` | short absolute-amplitude spikes | all valid flame/display/table/palette/TAB | `MODES.C:54-82,247-262` |
| 4 | Spike L / `wave_buff4` | `WHEN_ALWAYS` | none beyond retained `buff` | stereo samples | writes amplitude spikes to `buff` | long full-amplitude spikes | all valid flame/display/table/palette/TAB | `MODES.C:54-82,264-283` |
| 5 | Line HS / `wave_buff5` | `WHEN_ALWAYS` | none beyond retained `buff` | successive samples | draws connected segments in `buff` | horizontal/quarter-scale waveform | all valid flame/display/table/palette/TAB | `MODES.C:54-82,285-313` |
| 6 | Line HL / `wave_buff6` | `WHEN_ALWAYS` | none beyond retained `buff` | successive samples | draws connected segments in `buff` | horizontal/larger-scale waveform | all valid flame/display/table/palette/TAB | `MODES.C:54-82,285-313` |
| 7 | Dot VL / `wave_buff7` | `WHEN_ALWAYS` | none beyond retained `buff` | samples | writes vertical dots to `buff` | half-scale vertical scan | all valid flame/display/table/palette/TAB | `MODES.C:54-82,315-326` |
| 8 | Spike / `wave_buff8` | `WHEN_ALWAYS` | none beyond retained `buff` | samples | writes vertical segments to `buff` | absolute-amplitude segments | all valid flame/display/table/palette/TAB | `MODES.C:54-82,328-342` |
| 9 | Walking / `wave_buff9` | `WHEN_ALWAYS` | persistent column | samples | writes channel paths to `buff` | column walks modulo width | all valid flame/display/table/palette/TAB | `MODES.C:54-82,344-362` |
| 10 | Falling / `wave_buff10` | `WHEN_ALWAYS` | persistent row | samples | writes stereo halves to `buff` | row rolls through visible height | all valid flame/display/table/palette/TAB | `MODES.C:54-82,364-379` |
| 11 | Lissa / `wave_buff11` | `WHEN_ALWAYS` | none beyond retained `buff` | paired channel samples | writes mapped coordinates to `buff` | wrapped two-channel Lissajous path | all valid flame/display/table/palette/TAB | `MODES.C:54-82,381-392` |
| 12 | Line VS / `wave_buff12` | `WHEN_ALWAYS` | none beyond retained `buff` | samples | draws center-origin paths | quarter-scale horizontal line | all valid flame/display/table/palette/TAB | `MODES.C:54-82,394-424` |
| 13 | Line VL / `wave_buff13` | `WHEN_ALWAYS` | none beyond retained `buff` | samples | draws center-origin paths | half-scale horizontal line | all valid flame/display/table/palette/TAB | `MODES.C:54-82,394-424` |
| 14 | Line X / `wave_buff14` | `WHEN_ALWAYS` | none beyond retained `buff` | samples | draws two offset paths | crossed/offset center lines | all valid flame/display/table/palette/TAB | `MODES.C:54-82,426-442` |
| 15 | Lightning1 / `wave_buff15` | `WHEN_ALWAYS` | persistent differential x | successive samples | writes walker pixels to `buff` | smaller-delta lightning walker | all valid flame/display/table/palette/TAB | `MODES.C:54-82,444-515` |
| 16 | Lightning2 / `wave_buff16` | `WHEN_ALWAYS` | persistent differential x | successive samples | writes walker pixels to `buff` | larger-delta lightning walker | all valid flame/display/table/palette/TAB | `MODES.C:54-82,444-515` |
| 17 | Dot VS / `wave_buff17` | `WHEN_ALWAYS` | none beyond retained `buff` | samples | writes center dots to `buff` | vertical sample displacement | all valid flame/display/table/palette/TAB | `MODES.C:54-82,518-529` |
| 18 | FireFlies / `wave_pete0` | `WHEN_ALWAYS` | two wrapped x/y offsets | stereo samples | writes two dot streams to `buff` | independent center walkers | all valid flame/display/table/palette/TAB | `MODES.C:54-82`; `PETE.C:55-96` |
| 19 | Pete / `wave_pete1` | `WHEN_ALWAYS` | none beyond retained `buff` | stereo amplitude | writes sine envelope to `buff` | amplitude/sine stereo display | all valid flame/display/table/palette/TAB | `MODES.C:54-82`; `PETE.C:98-122` |
| 20 | Dot VS / `wave_pete2` | `WHEN_ALWAYS` | none beyond retained `buff` | samples | writes sine-mapped dots to `buff` | center dots; duplicate label | all valid flame/display/table/palette/TAB | `MODES.C:54-82`; `PETE.C:124-135` |
| 21 | Zippy 1 / `wave_fract1` | `WHEN_ALWAYS` | two wrapped x/y walkers | successive stereo differences | writes differential points to `buff` | half-difference walker | all valid flame/display/table/palette/TAB | `MODES.C:54-82`; `PETE.C:138-193` |
| 22 | Zippy 2 / `wave_fract2` | `WHEN_ALWAYS` | two wrapped x/y walkers | successive stereo differences | writes differential points to `buff` | full-difference walker | all valid flame/display/table/palette/TAB | `MODES.C:54-82`; `PETE.C:195-250` |
| 23 | Zaph Test / `wave_test` | `WHEN_ALWAYS` | none beyond retained `buff` | samples/test envelope | writes test waveform to `buff` | sine-envelope test result | all valid flame/display/table/palette/TAB | `MODES.C:54-82`; `MODES.C:375-398` |

### Complete display selector table

Each row writes/presents through `shadow`; audio is indirect through seeded `buff`; all rows are `WHEN_ALWAYS`, compatible with all valid flame/wave/table/palette/TAB selectors, and have selector-only persistent state.

| Index | Label / symbol | Gate | Persistent state | Audio dependency | Framebuffer operation | Visual result | Compatible stages | Source anchor |
|---:|---|---|---|---|---|---|---|---|
| 0 | Upwards / `display_up` | `WHEN_ALWAYS` | selector only | indirect seeded `buff` | copies `buff` to presentation | direct image | all valid stages | `DISPLAY.C:82-94,123-158` |
| 1 | Downwards / `display_dn` | `WHEN_ALWAYS` | selector only | indirect seeded `buff` | reverses rows into `shadow` | upside-down image | all valid stages | `DISPLAY.C:82-94,161-169` |
| 2 | Hor. Split out / `display_2hor` | `WHEN_ALWAYS` | selector only | indirect seeded `buff` | remaps horizontal halves | split outward | all valid stages | `DISPLAY.C:82-94,200-220` |
| 3 | Hor. Split in / `display_r2hor` | `WHEN_ALWAYS` | selector only | indirect seeded `buff` | remaps horizontal halves | split inward | all valid stages | `DISPLAY.C:82-94,222-243` |
| 4 | Kaleidescope / `display_4hor` | `WHEN_ALWAYS` | selector only | indirect seeded `buff` | mirrors horizontal quadrants | four-way mirror | all valid stages | `DISPLAY.C:82-94,245-269` |
| 5 | 90deg rot. mirror / `display_2verd` | `WHEN_ALWAYS` | selector only | indirect seeded `buff` | mirrors around vertical center | rotated mirror | all valid stages | `DISPLAY.C:82-94,272-295` |
| 6 | 90deg rot. mirror 2 / `display_r2verd` | `WHEN_ALWAYS` | selector only | indirect seeded `buff` | reversed vertical remap | alternate rotated mirror | all valid stages | `DISPLAY.C:82-94,298-348` |
| 7 | 90deg Kaleidescope / `display_4kal` | `WHEN_ALWAYS` | selector only | indirect seeded `buff` | mirrors four quadrants | four-quadrant kaleidoscope | all valid stages | `DISPLAY.C:82-94,349-397` |

### Palette, translation, and image registries

| Registry | Selector/index | Label/symbol | Gate/capacity | Persistent state | Audio dependency | Framebuffer operation | Visual result | Compatible stages | Source anchor |
|---|---|---|---|---|---|---|---|---|---|
| Intensity table | 0–9 | generated in `CTHUGHA.C:543-589` | all initialized | selector and loaded data | none | 256-entry intensity-to-index mapping; selected by `curtable`; independent of RGB palette. | 256-entry intensity-to-index mapping; selected by `curtable`; independent of RGB palette. | independent; explicit stage gates only | `CTHUGHA.C` / `MAPS.C` / `TRANSLAT.C` |
| Built-in palette | 0–7 | `LUTfiles` entries in `MAPS.C:25-27` | internal palette option | selector and loaded data | none | 768-byte RGB data uploaded by `LUTS.C`; payload intentionally not reproduced. | 768-byte RGB data uploaded by `LUTS.C`; payload intentionally not reproduced. | independent; explicit stage gates only | `CTHUGHA.C` / `MAPS.C` / `TRANSLAT.C` |
| Generated palette | 8 when enabled | internal gradient in `CTHUGHA.C:261-281` | internal palette option | selector and loaded data | none | generated RGB gradient; persists as palette selector. | generated RGB gradient; persists as palette selector. | independent; explicit stage gates only | `CTHUGHA.C` / `MAPS.C` / `TRANSLAT.C` |
| External MAP | dynamic | Fractint-format file entries | external palette option; source capacity 50 | selector and loaded data | none | loaded RGB palette, up to source capacity; docs say first 25. | loaded RGB palette, up to source capacity; docs say first 25. | independent; explicit stage gates only | `CTHUGHA.C` / `MAPS.C` / `TRANSLAT.C` |
| PCX image | 0–19 possible | discovered `.PCX` files | PCX option; `MAXPCX=20` | selector and loaded data | indirect image/palette event | image plus retained palette; runtime event copies image and palette and temporarily bypasses flame. | image plus retained palette; runtime event copies image and palette and temporarily bypasses flame. | independent; explicit stage gates only | `CTHUGHA.C` / `MAPS.C` / `TRANSLAT.C` |
| Translation | 0 = none; loaded entries thereafter | discovered `.TAB` files | translation option; `MAXTRANS=20` | selector and loaded data | indirect retained-image stage | two 102×320 destination-to-source halves; selected map remaps retained image. | two 102×320 destination-to-source halves; selected map remaps retained image. | independent; explicit stage gates only | `CTHUGHA.C` / `MAPS.C` / `TRANSLAT.C` |

Combination matrix: each flame row, wave row, display row, intensity table, palette, and translation row is independently selectable; explicit `check_*_ok` gates only registry enable flags. Audio is required by wave routines in normal operation, but debug random audio satisfies same wave input contract. PCX events temporarily bypass flame mutation; no other source compatibility gate was found.

## Wave/Seed Algorithms
**Executive summary — importance: critical.** Wave modes are primary audio-to-image adapters. They determine whether sound appears as dots, lines, envelopes, walkers, lightning, or center-origin traces; persistent walker state is especially relevant to the remembered motion.

`MODES.C:202-529` supplies direct waveform plots, lines, spikes, persistent walkers, Lissajous mapping, lightning, and test paths. Common rules: samples are used as unsigned 0–255 values, `table[curtable][sample]` supplies written intensity/index, and coordinates use modulo/clamping rules in the routine. Key selectable behavior includes center dots and lines, amplitude spikes, vertical/horizontal waveform segments, `Walking` (persistent column), `Falling` (persistent row), `Lissa` (two-channel coordinate mapping), `Lightning1/2` (persistent differential horizontal walkers), and `Zippy1/2` (persistent differential paths). `wave_pete1/2` provide envelope/sine-derived waveforms; `PETE.C:98-135`.

`FireFlies` (`wave_pete0`, `PETE.C:55-96`) starts two independent offsets at the center, updates x/y from each channel’s first sample modulo 9 minus 4, wraps x across 320 and y across 200, and writes two audio-derived dots per sample. `wave_fract1` and `wave_fract2` (`PETE.C:138-250`) start center walkers and update x by successive-sample differences; y uses corresponding differences with opposite handedness for right channel. The first halves differences; the second uses full differences. Both wrap coordinates. These are walkers, not force integration.

## Display Algorithms
**Executive summary — importance: medium.** Display modes change geometry after image evolution. They affect presentation and symmetry, but do not alter audio interpretation or retained-image generation.

`DISPLAY.C:82-397` maps the selected buffer to presentation: upwards, downwards, horizontal split out/in, four-horizontal mirror, vertical mirror variants, and four-quadrant kaleidoscope. They independently remap rows/columns and mirror/rotate around image center; all eight entries are valid. `set_display_mode` attempts VBE 640×400 with 320-pixel scanline and falls back to VGA when unavailable (`DISPLAY.C:36-56`; `VESA.C`).

## Color Tables and Palettes
**Executive summary — importance: medium.** Tables convert sample intensity to indexed color; palettes convert indices to RGB. They change appearance without changing geometry, except palette-reactive analysis can alter color over time.

Ten intensity tables are initialized by equations in `CTHUGHA.C:543-589`: absolute distance and inverse forms, identity/inverse, shifted absolute forms, a threshold form, and low-range absolute forms. These are 256-entry intensity mappings, not RGB palettes.

`MAPS.C:25-27` declares eight built-in 768-byte RGB palettes. Internal palette setup rescales values for VGA and may append a ninth generated gradient (`CTHUGHA.C:261-281`). External Fractint-format `.MAP` files are scanned subject to runtime capacity; docs claim first 25 while source capacity is 50, so report 50 as source capacity and 25 as shipped-doc limit. PCX images use a shared mutable palette slot while retaining per-image palettes (`CTHUGHA.C:303-356,1032-1059`). `LUTS.C:1-38` uploads selected RGB data to VGA DAC. FFT changes palette lookup/upload, not framebuffer geometry.

## Translation Tables and Images
**Executive summary — importance: high.** Translation tables are programmable destination-to-source remaps applied to retained images. Repeated remapping can create motion that resembles orbiting or falling, making this feature central to the forensic case study.

A TAB file contains two consecutive 102×320 maps of unsigned source indices for destination pixels. `TRANSLAT.C:121-255` validates indices against the 320×204 buffer and zeros invalid values. `translate_screen` copies source pixels into destination `shadow` and flips buffers; it bypasses when no table exists or translation is disabled. Repeated application creates retained-image dynamics. TAB capacity is 20; no table is the initial non-table state.

PCX loading is optional, XMS/EMS-dependent, and capped at 20 images. Runtime cycling copies image and its palette, then suppresses flame mutation for a short random timer. `SHOWP.C` exposes PCX parsing/RLE/palette extraction; those parser internals are support behavior, not visualization algorithms.

## Audio Analysis and Reactivity
**Executive summary — importance: critical.** Audio input is the system’s stimulus. DOS uses waveform amplitude, thresholds, peaks, and a limited palette-only analysis path; it does not use a conventional frequency spectrum to drive geometry.

Inputs are CD, line, or microphone. Backends include SB/SB Pro/SB16, GUS, PAS, and old SDK paths (`AUDIO*.C`, `SB_DRIVE.C`). Samples are unsigned 8-bit, 320 per channel; mono is expanded into both channels. Default stereo is enabled and default requested sample rate is 44100. Hardware backends clamp rates to capabilities; GUS accepts 4000–44100. Default noise threshold is 4, beat level 220, beat frame threshold 16, VU rate source default 11000 (documentation says 4000). `-V`/INI input volume is stored, but inspected backend path does not visibly apply it: unresolved/unapplied.

`get_stereo` scans channel spans. A frame is noisy when high-low exceeds `minnoise`; debug mode generates bounded random-walk samples. Peak detection counts frames whose span exceeds `peaklevel`. Silence increments a quiet counter; after the threshold, quiet strings can display and the next noisy frame shortens the current run. Beat threshold likewise shortens the run. `time_to_change` is assigned by beat logic but has no read path; its distinct effect is unresolved/dead. Peak count is cumulative within a run because non-peak frames do not reset it.

DOS 5.3 does not perform conventional frequency analysis for geometry. Reachable `FFT()` detects waveform slope transitions and run lengths, then offsets palette selection and uploads the palette (`PETE.C:255-373`). Defaults disable it (`allow_fft=1`, `use_fft=0`); key `s` or INI enables it. Documentation calls this FFT/frequency-domain behavior, while its beat documentation admits a true frequency system would be better. Classification: source-confirmed palette-reactive histogram, shipped-doc-confirmed frequency claim, not a spectrum driving geometry.

Audio massage has a reachable selector key but its runtime implementation is disabled/commented in `FLAMES.C`; count it as non-feature behavior, not an active audio transform.

## Automatic Selection and Combinations
**Executive summary — importance: high.** Automatic selection controls how often visual combinations change. Lock, silence, beats, random timers, and enabled flags determine whether a stable composition persists or the display changes.

Default run length is `200 + random(0..749)` frames. Unlocked no-key expiry chooses a combination that independently changes table, palette, flame, wave, display, and sometimes translation/FFT (`CTHUGHA.C:868-954`). Lock prevents automatic changes; explicit selector keys still act, and unlocking immediately schedules a random combination. Silence and beat events shorten the current run so the normal dispatch can select another combination. Selector compatibility gates are `check_flame_ok`, `check_wave_ok`, and `check_disp_ok`; source shows flag-based enable/disable, not cross-stage algorithm compatibility.

## Keyboard Controls
**Executive summary — importance: high.** Keyboard input is the fastest way to reproduce and evaluate behavior. Selector keys expose the composable stages; thresholds, lock, translation, analysis, and state persistence expose the hidden control model.

`ZORILKEY.C:26-192` drains the BIOS queue and dispatches the last key. ASCII case is insensitive except punctuation.

| Key | Action | Source |
|---|---|---|
| `w` | next wave | `CTHUGHA.C:1101-1103` |
| `f` | next flame | `1105-1108` |
| `p` | next palette/LUT upload | `1110-1112` |
| `t` | next one of 10 tables | `1114-1116` |
| `d` | next display | `1118-1121` |
| `m` | cycle massage selector; active transform disabled | `1132-1134`, `FLAMES.C` |
| `L` | toggle lock; unlocking schedules random combination | `1136-1140` |
| Space/unknown extended | random combination | `1123-1126` |
| `*` | stereo/mono; resets sample rate | `1091-1094` |
| `!` | next translation table, if loaded | `1193-1196` |
| `s` | toggle palette-only analysis | `1070-1073` |
| `+`/`=`; `-`/`_` | sample rate ±1000 | `1079-1089` |
| `>`/`.`; `</,` | noise threshold ±1, clamped 0–127 | `1075-1085` |
| `i` | append current 20-field INI record | `1243-1250` |
| `c` | CD panel, non-debug | `1096-1099` |
| `x` | next PCX image | `1053-1056` |
| `?`/`/`, F1 | help | `1142-1155` |
| F2/F3/F4 | flame/wave/display option screens | `1198-1241` |
| F10 | stats; F9 timing only under `BETA` | `ZORILKEY.C:176-188` |
| Esc | exit | `1066-1068` |
| Alt-A..Alt-Z | select wave index 0..25 request; index 24/25 are invalid/sentinel cases | `ZORILKEY.C:98-175` |

## Command Line and Configuration
**Executive summary — importance: medium.** Command-line and INI settings define startup reproducibility and precedence. These settings matter for faithful presets, automated testing, and separating documented intent from actual runtime behavior.

Options are case-sensitive and parsed by DOS `GETOPT.C`; INI is loaded before CLI, so CLI overrides corresponding startup state. Reachable switches include input (`-L/-M/-C`), backend (`-G/-S/-P/-O`), stereo/mono (`-s/-m`), debug (`-D/-x`), PCX/palette disable (`-X/-e/-i`), timing (`-T/-R`), volume/VU (`-V/-v`), beat/quiet (`-B/-b/-Q`), initial selectors (`-f/-w/-p`), translation (`-t`), lock (`-l`), CD track (`-c`), pause (`-d`), and refresh (`-r`). Source clamps `T` to 0–32000, `R` to 1–32000, VU values below 4000 to zero, and negative initial selectors to zero; sample rate and input volume have weaker/no visible bounds. `-w` applies modulo `numwaves` before negative correction.

INI sections are `[general]`, `[startup]`, `[waves]`, `[flames]`, `[displays]`, and `[oldini]` (`CMDFILES.C`). Names and values are effectively case-insensitive. General settings include hardware, source, stereo, VESA, PCX, pause, lock, strings, tables, translation, FFT, CPU check, palettes, volume, VU, and CD stop. Startup settings include initial wave/flame/palette, random/minimum time, track, quiet, and beat settings. Wave/flame/display flags gate automatic selection. Old-style records contain 20 underscore-separated fields; at most 50 are retained. Personal settings can be always, never, or random.

## Other User-Visible Features
**Executive summary — importance: low to medium.** These features complete the product experience but are not required to reproduce the visualization engine: startup screens, CD transport, mouse support, VESA paths, diagnostics, and asset loaders.

Startup, help, credits, statistics, and CD screens are compressed TheDraw assets (`STARTUP.TD`, `CTHU_HLP.TD`, `CREDITS.TD`, `STATS.TD`, `CDMIX.TD`) rendered by `INITSCRN.C`. Statistics expose memory, card, refresh/debug/lock, FPS, selectors, sample rate, stereo, and input. Quiet strings are configurable, 19 strings of up to 19 characters per docs/source path. External MAP, TAB, PCX, and quiet-string files are optional asset-driven features.

CD UI supports track selection, play/pause, stop, adjacent-track navigation, ±15-second scan, TOC/status/time, mixer levels, eject/reset/status, keyboard, and BIOS mouse. Mouse is CD-panel-only. `ENVIRON.C` parses BLASTER defaults A=220h, I=7, D=1; environment values override INI audio parameters. VESA support exposes mode detection, 640×400 output, palette, bank, scanline, and display-start operations, with VGA fallback. CPU/hardware detection and memory checks are startup/backend support. `CPUCHECK.ASM`, libraries, and public-domain support internals are not distinct Cthugha features.

## Center-Line Orbit/Fall Investigation
**Executive summary — importance: critical for provenance; unresolved for exact motion.** DOS source rules out literal gravity and identifies several walker, feedback, and translation candidates. The remembered effect cannot be assigned to one mechanism without a selected table or runtime observation.

No gravity assumption is warranted. Source search found no `grav*`, `attract*`, `repuls*`, `orbit*`, `particl*`, `vortex`, or `spiral` implementation terminology. Marketing says “swirling”; registry labels include Walking, Falling, FireFlies, and Zippy, but labels do not establish force physics. This absence is evidence only about terminology.

| Candidate | Recurrence/state | Match |
|---|---|---|
| `wave_pete0` / FireFlies | Two center-initialized offsets; each frame adds bounded per-channel sample deltas; x/y wrap; each channel writes independent dots. `PETE.C:55-96`. | Center emission and particle-like independence; no circular force or return. |
| `wave_fract1` | Center walkers; x and y update from half successive-sample differences; right y has opposite sign; wrapped boundaries. `PETE.C:138-193`. | Can look zig-zag/spiral-like; no force. |
| `wave_fract2` | Same differential recurrence at full magnitude. `PETE.C:195-250`. | Strongest walker/orbit visual candidate; still no circular recurrence. |
| Directional flame | In-place retained-image advection/diffusion. `FLAMES.C`. | Flow/fall impression; not independent particles. |
| TAB remap + flame | Repeated destination-to-source remapping of retained image, optionally followed by feedback. `TRANSLAT.C:42-106`. | Best source-confirmed explanation for circular/return motion; exact trajectory depends on selected payload. |

Conclusion: DOS 5.3 contains no literal force simulation. Best candidate is composition of repeated TAB remapping and directional feedback; differential walkers remain plausible for center-origin motion. Exact remembered orbit/fall is **Inference/unresolved** without selected table, selector combination, or runtime observation. Do not call it confirmed gravity.

## Later-Lineage Trace
**Executive summary — importance: high for lineage, not DOS implementation.** Later-family evidence can explain where explicit gravity or particle-like scenes entered the lineage, but it must never be merged into the DOS 5.3 feature inventory.

No authenticated readable Cthugha97/98 primary source or artifact was available; no disassembly was performed. Fomalhaut README is **Secondary** evidence and distinguishes DOS 5.3 from Cthugha98, mentioning later “particle scenes” and 3D views: https://github.com/Oxensepp/fomalhaut/blob/main/README.md. This does not establish DOS provenance. The hash-recorded Cthugha-L 1.3 archive evaluation below supplies separate historical Linux source evidence, including later gravity-like and orbit-like modes, but does not establish DOS 5.3 provenance. Required artifact to resolve lineage: authenticated Cthugha98/L primary source or contemporaneous implementation documentation identifying the scene and version. Later particle scenes are excluded from DOS inventory.

## Behavioral Specification for Independent Reimplementation
**Executive summary — importance: critical for implementation.** This section converts historical findings into platform-neutral contracts. It is the safest handoff for native macOS work because it preserves observable behavior without copying original structure.

Implement stable IDs, not original function structure:

- **CR-STATE-01:** retain indexed 320×204 image; treat rows 0–199 as visible and 200–203 as reserved.
- **CR-FEEDBACK-01:** apply one selected neighborhood/decay transform in place, preserving selector-specific taps, traversal, reduction, write direction, and boundary policy.
- **CR-WAVE-01:** map unsigned 8-bit stereo samples to selected coordinates; write `table[intensity][sample]`; preserve selected persistent offsets and wrapping.
- **CR-DISPLAY-01:** remap retained image to presentation using selected mirror/rotation/kaleidoscope geometry.
- **CR-TABLE-01:** select one of ten intensity maps; no assumption that table index equals RGB palette index.
- **CR-PALETTE-01:** upload selected 256×RGB palette; optional external MAP, PCX palette, and analysis-driven palette replacement are separate.
- **CR-TRANSLATE-01:** for each destination, read source index from selected two-half map; bypass when disabled/no map; retain result for next frame.
- **CR-AUDIO-01:** produce 320 unsigned samples per channel, mono-expand when needed, calculate span/noise/peak state, and preserve backend-specific rate limits only where desired by platform.
- **CR-FFT-01:** reproduce slope/run-length histogram palette modulation if DOS behavior is required; do not claim it is a mathematical FFT or use it to move geometry.
- **CR-AUTO-01:** after run expiry, if unlocked, independently select enabled visual stages; lock suppresses automatic changes but not explicit selector keys.
- **CR-INPUT-01:** expose the key mutations above; keep CLI and persisted settings precedence distinct.

Recommended macOS behavior must remain separate from historical behavior. Native audio APIs, Metal presentation, modern color formats, and accessibility controls are implementation choices, not DOS facts.

## Confirmed Gaps and Unresolved Questions
**Executive summary — importance: critical for risk management.** These gaps identify behaviors that should not be guessed during implementation. Unresolved motion, unapplied volume, dead beat state, and absent runtime evidence require explicit product decisions.

- Exact displayed trajectory of each TAB payload and remembered center effect is unresolved without visual/runtime evidence.
- Runtime application of stored `input_vol` is unresolved/unapplied in inspected backend paths.
- Beat `time_to_change` has no read path; only count shortening is confirmed.
- VESA fallback and some PCX random rectangle details are source-resolved only at broad contract level.
- Documentation says up to 25 MAP files; source capacity is 50. Both claims remain visible; source governs implementation.
- Later particle-scene provenance is unresolved.
- No DOSBox runtime evidence is claimed.

## Addendum: Cthugha-L 1.3 Linux evaluation (hash-recorded secondary archive)
**Executive summary — importance: high for targeted lineage.** This addendum evaluates a hash-recorded historical Linux archive separately from DOS. It confirms later additions and shared ancestry while preserving DOS source as the implementation authority for DOS behavior.

This addendum is separate from DOS 5.3 findings. It does not revise DOS counts, frame order, or feature claims. For behavior inside this hash-recorded archive, extracted source is primary evidence; its historical Cthugha-L 1.3 identity remains **Secondary**. Modern CthughaNix is excluded.

### Provenance

| Artifact | Provenance | SHA-256 | MD5 | Size | Archive members |
|---|---|---|---|---:|---:|
| `CTHUGL13.TGZ` | Apaja record 10496, download `http://apajalista.net/tiedostot/Muut_mikrot/Unix/Linux/CTHUGL13.TGZ`; record date 1998-11-05, listed archive size 1,045,618 bytes | `5e2f68f57130ce823414d249944a48503ce6a0d3b87d5a585da3e7f63e282a00` | `4b966af28b0ecd95df555a2d52be9a70` | 1,045,618 | 352 |

The downloaded bytes matched Apaja’s listed size and SHA-256; `tar -tzf` and extraction succeeded. Apaja explicitly warns that listed downloads may be non-original or mismatched, so this hash authenticates only this downloaded byte sequence, not historical release provenance. The archive self-identifies as Cthugha-L 1.3 via `doc/version.texi`; Apaja metadata identifies the file as a source-inclusive Cthugha-L 1.3 package. Evidence tier: **Secondary** for archive provenance and release identity; **Source-confirmed** only for behavior observed in extracted source. Source files were inspected in a temporary directory and were not added to this repository.

### Lineage boundary
**Executive summary — importance: high for evidence quality.** This separates what the archive proves about its own contents from what can be claimed about historical distribution identity.

The archive’s `doc/version.texi` identifies version 1.3. `doc/mixed.texi`/`doc/other.texi` state that this Linux version is based on Cthugha 5.1 and 5.3 and that DOS functions generally work the same way in Linux. That is a port author’s compatibility claim, not proof of identical implementation. DOS 5.3 source remains authority wherever behavior differs.

### Engine comparison
**Executive summary — importance: high for compatibility analysis.** Linux preserves the same broad composable architecture but changes frame order and geometry, so it corroborates concepts without overriding DOS behavior.

Historical Linux 1.3 `src/CthughaBuffer.cc:148-190` runs, per buffer, `soundProcess`, flashlight/border preparation, flame, translation, wave, palette smoothing, then swaps active/passive buffers. This differs from DOS 5.3’s source-confirmed order of translation, flame, audio acquisition, optional palette analysis, wave, and display. The Linux order is therefore corroboration of retained flame/wave/translation composition, not a replacement DOS pipeline.

Linux 1.3 uses `BUFF_WIDTH=160` and `BUFF_HEIGHT=100` in `src/CthughaBuffer.cc`, with a three-line non-displayed border. DOS 5.3’s 320×204 geometry and four reserved rows remain unchanged in the main review.

### Shared and extended registries
**Executive summary — importance: high for lineage.** Shared modes identify what carried forward; added modes identify later behavior that must remain outside the DOS inventory.

Historical Linux 1.3 `src/flames.cc:56-75` retains the DOS directional, water, skyline, weird, Zzz, and fade routines, then adds `General Subtle`, `General Slow`, and `Down`. These Linux additions are not DOS features.

Historical Linux 1.3 `src/waves.cc:42-74` retains `wave_pete0`, `wave_pete1`, `wave_pete2`, `wave_fract1`, `wave_fract2`, and `wave_test`, plus DOS-family direct plots and adds `Aaron`, `Wire1`, `Wire2`, `LineHLDiff`, `Spiral`, `Pyro`, `Warp`, `Laser`, `Corner`, `Jump`, and `Sticks`. The historical Linux registry has 30 wave entries, not DOS’s 24.

The Linux `FireFlies`, `Zippy 1`, and `Zippy 2` bodies in `src/waves.cc:709-930` preserve the DOS walker recurrences, with Linux buffer/audio helper differences. This strengthens the DOS interpretation of those modes as wrapped audio/differential walkers, not force integration.

### Remembered orbit/fall effect
**Executive summary — importance: critical for the remembered effect.** Historical Linux contains explicit gravity-like fireworks and center-origin rotating rings, making later lineage a credible explanation while leaving DOS attribution unresolved.

Linux 1.3 supplies new, source-confirmed force-like candidates absent from DOS 5.3:

- `wave_spiral`, `src/waves.cc:1313-1358`, generates sine-based radial paths around the image center; it is a procedural spirograph, not particle force integration.
- `wave_pyro`, `src/waves.cc:1360-1440`, stores multiple firework states, launches them from the bottom, updates vertical velocity by `GRAV=1`, bounces horizontal velocity at side bounds, and triggers launches from `soundAnalyze.fire`. This is literal gravity-like trajectory behavior in historical Linux 1.3.
- `wave_warp`, `src/waves.cc:1442-1538`, stores ring radius, radial speed, angle, angular velocity, and radial deceleration; beat/fire state launches expanding rotating rings from center. This is a later center-origin orbit/warp composition.

These modes explain how a later Cthugha-family implementation can produce remembered particle/orbit/fall motion. They do not establish that DOS 5.3 contained them. The DOS case study remains **Inference/unresolved**; Linux 1.3 provides historical lineage evidence that later source added explicit gravity and orbit-like modes.

### Audio and FFT comparison
**Executive summary — importance: medium for algorithm provenance.** Linux demonstrates a conventional FFT and active sound filters, proving these capabilities existed in the family later but not in DOS 5.3’s geometry path.

Linux 1.3 `src/SoundProcess.cc:45-182` contains an actual 1024-sample complex FFT option and two active massage filters. `src/SoundAnalyze.cc` computes RMS amplitude, attack/fire state, silence, software gain, and optional auto-gain. This differs materially from DOS 5.3’s reachable slope/run-length palette analysis and disabled runtime massage. The DOS conclusion “not conventional FFT for geometry” remains unchanged.

### Controls and translation comparison
**Executive summary — importance: medium for port scope.** Linux added named options, newer translation loading, and revised controls; these are useful implementation references but not DOS-compatible requirements.

Linux 1.3 uses forward/reverse named CoreOptions, configurable key mappings, 10 tables, named translation entries, load-on-demand translation, and a newer TAB format with a header (`src/translate.cc`, `src/tab_header.h`). These are Linux-port behavior and are excluded from DOS keyboard/configuration claims. Historical Linux documentation describes the original DOS-derived feature families, but implementation details above come from Linux source.

### Clean-room use
**Executive summary — importance: high for clean-room safety.** The addendum reports behavioral facts and hashes without importing source structure, payloads, or later features into the DOS specification.

This addendum publishes behavior and provenance only. It contains no Linux source snippets, binary payloads, palette/TAB data, or copied implementation blocks. It is suitable for lineage and remembered-effect analysis, not for silently importing Linux-only features into a DOS-compatible implementation.

## Source Index

Every member in authenticated `CTHUG53S.ZIP` source manifest appears exactly once below. `reviewed` means member was read/classified; `non-feature` means no distinct reachable user-visible behavior counted.

| Member | Classification | Review status | Evidence anchor |
|---|---|---|---|
| `AUDIO.C` | audio/input | reviewed | member inventory; see relevant section |
| `AUDIO.H` | audio/input | reviewed | member inventory; see relevant section |
| `AUDIOGUS.C` | audio/input | reviewed | member inventory; see relevant section |
| `AUDIOGUS.H` | audio/input | reviewed | member inventory; see relevant section |
| `AUDIOPAS.C` | audio/input | reviewed | member inventory; see relevant section |
| `AUDIOSBP.C` | audio/input | reviewed | member inventory; see relevant section |
| `AUDIOSBP.H` | audio/input | reviewed | member inventory; see relevant section |
| `AUDIOSDK.C` | audio/input | reviewed | member inventory; see relevant section |
| `AUDIOSDK.H` | audio/input | reviewed | member inventory; see relevant section |
| `BANNER.C` | CD/UI | reviewed | member inventory; see relevant section |
| `BANNER.H` | CD/UI | reviewed | member inventory; see relevant section |
| `BANNER.TD` | CD/UI | reviewed | member inventory; see relevant section |
| `BINARY.H` | graphics/platform | reviewed | member inventory; see relevant section |
| `BINARY.INC` | graphics/platform | reviewed | member inventory; see relevant section |
| `CDMASTER.C` | CD/UI | reviewed | CD TOC/control |
| `CDMASTER.H` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `CDMIX.H` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `CDMIX.TD` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `CDMIXRG.C` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `CDPLYR.C` | CD/UI | reviewed | CD panel/transport |
| `CDROM.C` | CD/UI | reviewed | CD ioctl wrapper |
| `CDROM.H` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `CHARSET.C` | CD/UI | reviewed | member inventory; see relevant section |
| `CHARSET.H` | CD/UI | reviewed | member inventory; see relevant section |
| `CMDFILES.C` | controls/configuration | reviewed | member inventory; see relevant section |
| `CMDFILES.H` | controls/configuration | reviewed | member inventory; see relevant section |
| `COMMON.H` | controls/configuration | reviewed | member inventory; see relevant section |
| `CPUCHECK.ASM` | graphics/platform | reviewed | member inventory; see relevant section |
| `CREDITS.H` | CD/UI | reviewed | member inventory; see relevant section |
| `CREDITS.TD` | CD/UI | reviewed | member inventory; see relevant section |
| `CTHUGHA.C` | visualization core | reviewed | member inventory; see relevant section |
| `CTHUGHA.H` | visualization core | reviewed | member inventory; see relevant section |
| `CTHU_HLP.H` | CD/UI | reviewed | member inventory; see relevant section |
| `CTHU_HLP.TD` | CD/UI | reviewed | member inventory; see relevant section |
| `DISPLAY.C` | visualization core | reviewed | member inventory; see relevant section |
| `DISPLAY.H` | visualization core | reviewed | member inventory; see relevant section |
| `DMA.H` | audio/input | reviewed | member inventory; see relevant section |
| `DMA.LIB` | audio/input | reviewed | member inventory; see relevant section |
| `ENVIRON.C` | graphics/platform | reviewed | member inventory; see relevant section |
| `EXTERN.H` | controls/configuration | reviewed | member inventory; see relevant section |
| `FACEPREP.C` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `FILE_ID.DIZ` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `FLAMES.C` | visualization core | reviewed | member inventory; see relevant section |
| `FORTE.H` | graphics/platform | reviewed | member inventory; see relevant section |
| `GETOPT.C` | controls/configuration | reviewed | member inventory; see relevant section |
| `GF1PROTO.H` | graphics/platform | reviewed | member inventory; see relevant section |
| `HI.C` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `HI.H` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `INIT.TD` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `INITSCRN.C` | CD/UI | reviewed | member inventory; see relevant section |
| `INITSCRN.H` | CD/UI | reviewed | member inventory; see relevant section |
| `LUTS.C` | visualization core | reviewed | member inventory; see relevant section |
| `MAKEFILE` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `MAPS.C` | visualization core | reviewed | member inventory; see relevant section |
| `MAPS.H` | visualization core | reviewed | member inventory; see relevant section |
| `MASM.INC` | graphics/platform | reviewed | member inventory; see relevant section |
| `MIXERS.H` | audio/input | reviewed | member inventory; see relevant section |
| `MODEL.INC` | graphics/platform | reviewed | member inventory; see relevant section |
| `MODES.C` | visualization core | reviewed | member inventory; see relevant section |
| `MOUSE.C` | CD/UI | reviewed | member inventory; see relevant section |
| `MOUSE.H` | CD/UI | reviewed | member inventory; see relevant section |
| `MVHLLIB.LIB` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `MVLLIB.LIB` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `OPTIONS.C` | controls/configuration | reviewed | member inventory; see relevant section |
| `OPTIONS.H` | controls/configuration | reviewed | member inventory; see relevant section |
| `OPTS.H` | controls/configuration | reviewed | member inventory; see relevant section |
| `OPTS.TD` | controls/configuration | reviewed | member inventory; see relevant section |
| `PATCH.C` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `PATCH.H` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `PCMIO.H` | audio/input | reviewed | member inventory; see relevant section |
| `PETE.C` | visualization core | reviewed | member inventory; see relevant section |
| `PETE.H` | visualization core | reviewed | member inventory; see relevant section |
| `PTYPES.H` | graphics/platform | reviewed | member inventory; see relevant section |
| `RECFILA.ASM` | graphics/platform | reviewed | member inventory; see relevant section |
| `SB.H` | audio/input | reviewed | member inventory; see relevant section |
| `SB_DRIVE.C` | audio/input | reviewed | member inventory; see relevant section |
| `SB_DRIVE.H` | audio/input | reviewed | member inventory; see relevant section |
| `SHOWP.C` | CD/UI | reviewed | member inventory; see relevant section |
| `SHOWP.H` | CD/UI | reviewed | member inventory; see relevant section |
| `STARTUP.H` | CD/UI | reviewed | member inventory; see relevant section |
| `STARTUP.TD` | CD/UI | reviewed | member inventory; see relevant section |
| `STATS.H` | CD/UI | reviewed | member inventory; see relevant section |
| `STATS.TD` | CD/UI | reviewed | member inventory; see relevant section |
| `TRANSLAT.C` | visualization core | reviewed | member inventory; see relevant section |
| `TRANSLAT.H` | visualization core | reviewed | member inventory; see relevant section |
| `ULTRA0LM.LIB` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `ULTRAERR.H` | build/support | reviewed; non-feature | member inventory; see relevant section |
| `UNCRUNCH.H` | graphics/platform | reviewed | member inventory; see relevant section |
| `UNCRUN_F.OBJ` | graphics/platform | reviewed | member inventory; see relevant section |
| `VESA.C` | graphics/platform | reviewed | member inventory; see relevant section |
| `VESA.H` | graphics/platform | reviewed | member inventory; see relevant section |
| `ZORILKEY.C` | controls/configuration | reviewed | member inventory; see relevant section |
| `ZORILKEY.H` | controls/configuration | reviewed | member inventory; see relevant section |
## Clean-room boundary

This document contains fresh prose, compact equations/contracts, identifiers, labels, constants, source anchors, and URLs only. It contains no original source snippets, implementation blocks, binary/table/palette payloads, decompiled material, or copied comments. All historical claims are separated from inference and later-platform recommendations.
