use crate::AudioFeatureFrame;
use directories::ProjectDirs;
use serde::{Deserialize, Deserializer, Serialize};
use std::collections::HashSet;
use std::collections::hash_map::RandomState;
use std::fs;
use std::hash::{BuildHasher, Hasher};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use thiserror::Error;
use uuid::Uuid;

#[derive(Debug, Error, PartialEq, Eq)]
pub enum PresetValidationError {
    #[error("Preset data is invalid or unreadable.")]
    InvalidJson,
    #[error("Preset schema version {0} is newer than this app supports.")]
    UnsupportedSchema(i32),
    #[error("Preset field '{0}' is invalid.")]
    InvalidField(String),
}

macro_rules! curated_enum {
    ($name:ident, $offset:expr, [$(($variant:ident, $raw:expr, $label:expr)),+ $(,)?]) => {
        #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
        pub enum $name {
            $(
                #[serde(rename = $raw)]
                $variant,
            )+
        }

        impl $name {
            pub const ALL: &'static [Self] = &[$(Self::$variant,)+];

            pub fn shader_id(self) -> u32 {
                let idx = Self::ALL.iter().position(|&x| x == self).unwrap_or(0);
                (idx as u32) + $offset
            }

            pub fn label(self) -> &'static str {
                match self {
                    $(Self::$variant => $label,)+
                }
            }

            pub fn raw_value(self) -> &'static str {
                match self {
                    $(Self::$variant => $raw,)+
                }
            }

            pub fn from_raw(raw: &str) -> Option<Self> {
                match raw {
                    $($raw => Some(Self::$variant),)+
                    _ => None,
                }
            }

            pub fn next(self) -> Self {
                let idx = Self::ALL.iter().position(|&x| x == self).unwrap_or(0);
                Self::ALL[(idx + 1) % Self::ALL.len()]
            }
        }
    };
}

curated_enum!(WaveEffect, 1, [
    (Waveform, "waveform", "Waveform"),
    (Dots, "dots", "Dots"),
    (Spikes, "spikes", "Spikes"),
    (Lissajous, "lissajous", "Lissajous"),
    (ScanSweep, "scanSweep", "Scan Sweep"),
    (Lightning, "lightning", "Lightning"),
    (FireFlies, "fireFlies", "FireFlies"),
    (Zippy, "zippy", "Zippy"),
    (Spiral, "spiral", "Spiral"),
    (Pyro, "pyro", "Pyro"),
    (Warp, "warp", "Warp"),
    (FilledRibbon, "filledRibbon", "Filled Ribbon"),
]);

curated_enum!(FeedbackEffect, 1, [
    (FlameUp, "flameUp", "Flame Up"),
    (FlameSide, "flameSide", "Flame Side"),
    (Water, "water", "Water"),
    (Skyline, "skyline", "Skyline"),
    (Weird, "weird", "Weird"),
    (RippleShear, "rippleShear", "Ripple Shear"),
    (Fade, "fade", "Fade"),
    (SolarFlame, "solarFlame", "Solar Flame"),
    (OilShimmer, "oilShimmer", "Oil Shimmer"),
    (ChromeCell, "chromeCell", "Chrome Cellular"),
]);

curated_enum!(TranslationMap, 0, [
    (None, "none", "None"),
    (Swirl, "swirl", "Swirl"),
    (ZoomOut, "zoomOut", "Zoom Out"),
    (ZoomIn, "zoomIn", "Zoom In"),
    (Orbit, "orbit", "Orbit"),
    (Tunnel, "tunnel", "Tunnel"),
    (Ripple, "ripple", "Ripple"),
]);

curated_enum!(DisplayTransform, 1, [
    (Upwards, "upwards", "Upwards"),
    (Downwards, "downwards", "Downwards"),
    (HorizontalSplitOut, "horizontalSplitOut", "Horizontal Split Out"),
    (HorizontalSplitIn, "horizontalSplitIn", "Horizontal Split In"),
    (Kaleidoscope, "kaleidoscope", "Kaleidoscope"),
    (Rotate90Mirror, "rotate90Mirror", "90° Mirror"),
    (Rotate90MirrorReversed, "rotate90MirrorReversed", "90° Mirror Reversed"),
    (Kaleidoscope90, "kaleidoscope90", "90° Kaleidoscope"),
    (VerticalSplitOut, "verticalSplitOut", "Vertical Split Out"),
]);

curated_enum!(ColorTable, 1, [
    (Identity, "identity", "Identity"),
    (Inverse, "inverse", "Inverse"),
    (CenterPeak, "centerPeak", "Center Peak"),
    (CenterValley, "centerValley", "Center Valley"),
    (Threshold, "threshold", "Threshold"),
    (HarmonicPulse, "harmonicPulse", "Harmonic Pulse"),
]);

curated_enum!(Palette, 1, [
    (Fire, "fire", "Fire"),
    (Ice, "ice", "Ice"),
    (Electric, "electric", "Electric"),
    (Psychedelic, "psychedelic", "Psychedelic"),
    (Ember, "ember", "Ember"),
    (Ocean, "ocean", "Ocean"),
    (Neon, "neon", "Neon"),
    (Monochrome, "monochrome", "Monochrome"),
    (BlueFire, "blueFire", "Blue Fire"),
    (Solar, "solar", "Solar"),
    (Metallic, "metallic", "Metallic Chrome"),
    (OilSlick, "oilSlick", "Oil Slick"),
]);

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct RGBAStop {
    pub red: f32,
    pub green: f32,
    pub blue: f32,
    pub alpha: f32,
}

impl RGBAStop {
    pub const BLACK: Self = Self {
        red: 0.0,
        green: 0.0,
        blue: 0.0,
        alpha: 1.0,
    };

    pub const fn rgb(red: f32, green: f32, blue: f32) -> Self {
        Self {
            red,
            green,
            blue,
            alpha: 1.0,
        }
    }

    pub fn from_hsv(hue: f32, saturation: f32, value: f32) -> Self {
        let wrapped = hue - hue.floor();
        let h = wrapped * 6.0;
        let c = value * saturation;
        let x = c * (1.0 - ((h % 2.0) - 1.0).abs());
        let m = value - c;
        let (r, g, b) = match (h.floor() as i32).rem_euclid(6) {
            0 => (c, x, 0.0),
            1 => (x, c, 0.0),
            2 => (0.0, c, x),
            3 => (0.0, x, c),
            4 => (x, 0.0, c),
            _ => (c, 0.0, x),
        };
        Self::rgb(r + m, g + m, b + m)
    }
}

pub struct IntensityTableLibrary;

impl IntensityTableLibrary {
    pub fn values(table: ColorTable) -> [f32; 256] {
        let mut out = [0.0_f32; 256];
        for (index, slot) in out.iter_mut().enumerate() {
            let x = (index as f32) / 255.0;
            let raw = match table {
                ColorTable::Identity => x,
                ColorTable::Inverse => 1.0 - x,
                ColorTable::CenterPeak => 1.0 - (2.0 * x - 1.0).abs(),
                ColorTable::CenterValley => (2.0 * x - 1.0).abs(),
                ColorTable::Threshold => {
                    if x >= 0.45 {
                        1.0
                    } else {
                        0.12
                    }
                }
                ColorTable::HarmonicPulse => 0.5 + 0.5 * (4.0 * std::f32::consts::PI * x).sin(),
            };
            *slot = raw.clamp(0.0, 1.0);
        }
        out
    }
}

pub struct PaletteLibrary;

impl PaletteLibrary {
    pub fn stops(palette: Palette) -> [RGBAStop; 256] {
        let mut out = [RGBAStop::BLACK; 256];
        for (index, slot) in out.iter_mut().enumerate().skip(1) {
            let t = (index as f32) / 255.0;
            *slot = match palette {
                Palette::Fire => gradient(
                    t,
                    &[
                        (0.0, RGBAStop::rgb(0.0, 0.0, 0.0)),
                        (0.28, RGBAStop::rgb(0.72, 0.05, 0.01)),
                        (0.62, RGBAStop::rgb(1.0, 0.42, 0.03)),
                        (0.86, RGBAStop::rgb(1.0, 0.84, 0.22)),
                        (1.0, RGBAStop::rgb(1.0, 0.98, 0.88)),
                    ],
                ),
                Palette::Ice => gradient(
                    t,
                    &[
                        (0.0, RGBAStop::rgb(0.0, 0.0, 0.0)),
                        (0.30, RGBAStop::rgb(0.03, 0.14, 0.48)),
                        (0.66, RGBAStop::rgb(0.12, 0.66, 0.96)),
                        (1.0, RGBAStop::rgb(0.90, 0.98, 1.0)),
                    ],
                ),
                Palette::Electric => {
                    let hue = 0.60 + 0.24 * t;
                    let sat = 0.96 - 0.35 * t * t * t;
                    let val = t.powf(0.82);
                    RGBAStop::from_hsv(hue, sat, val)
                }
                Palette::Psychedelic => {
                    let hue = 0.92 * t;
                    let val = t.powf(0.68);
                    RGBAStop::from_hsv(hue, 0.92, val)
                }
                Palette::Ember => gradient(
                    t,
                    &[
                        (0.0, RGBAStop::rgb(0.0, 0.0, 0.0)),
                        (0.34, RGBAStop::rgb(0.44, 0.04, 0.01)),
                        (0.70, RGBAStop::rgb(0.92, 0.28, 0.03)),
                        (1.0, RGBAStop::rgb(1.0, 0.78, 0.30)),
                    ],
                ),
                Palette::Ocean => gradient(
                    t,
                    &[
                        (0.0, RGBAStop::rgb(0.0, 0.0, 0.0)),
                        (0.32, RGBAStop::rgb(0.01, 0.16, 0.36)),
                        (0.68, RGBAStop::rgb(0.04, 0.58, 0.68)),
                        (1.0, RGBAStop::rgb(0.62, 0.97, 0.92)),
                    ],
                ),
                Palette::Neon => gradient(
                    t,
                    &[
                        (0.0, RGBAStop::rgb(0.0, 0.0, 0.0)),
                        (0.30, RGBAStop::rgb(0.38, 0.03, 0.62)),
                        (0.65, RGBAStop::rgb(0.96, 0.14, 0.74)),
                        (1.0, RGBAStop::rgb(0.40, 0.98, 1.0)),
                    ],
                ),
                Palette::Monochrome => RGBAStop::rgb(t, t, t),
                Palette::BlueFire => gradient(
                    t,
                    &[
                        (0.0, RGBAStop::rgb(0.0, 0.0, 0.0)),
                        (0.24, RGBAStop::rgb(0.01, 0.08, 0.48)),
                        (0.54, RGBAStop::rgb(0.06, 0.42, 0.96)),
                        (0.76, RGBAStop::rgb(0.56, 0.86, 1.0)),
                        (0.88, RGBAStop::rgb(0.96, 0.99, 1.0)),
                        (1.0, RGBAStop::rgb(0.14, 0.98, 0.98)),
                    ],
                ),
                Palette::Solar => gradient(
                    t,
                    &[
                        (0.0, RGBAStop::rgb(0.0, 0.0, 0.0)),
                        (0.14, RGBAStop::rgb(0.24, 0.12, 0.11)),
                        (0.32, RGBAStop::rgb(0.62, 0.06, 0.02)),
                        (0.54, RGBAStop::rgb(0.94, 0.22, 0.02)),
                        (0.74, RGBAStop::rgb(1.0, 0.62, 0.06)),
                        (0.89, RGBAStop::rgb(1.0, 0.92, 0.34)),
                        (1.0, RGBAStop::rgb(1.0, 0.99, 0.88)),
                    ],
                ),
                Palette::Metallic => gradient(
                    t,
                    &[
                        (0.0, RGBAStop::rgb(0.0, 0.0, 0.0)),
                        (0.07, RGBAStop::rgb(0.14, 0.15, 0.18)),
                        (0.18, RGBAStop::rgb(0.62, 0.65, 0.70)),
                        (0.24, RGBAStop::rgb(0.96, 0.98, 1.0)),
                        (0.29, RGBAStop::rgb(0.22, 0.24, 0.28)),
                        (0.36, RGBAStop::rgb(0.94, 0.12, 0.42)),
                        (0.42, RGBAStop::rgb(0.98, 0.86, 0.20)),
                        (0.48, RGBAStop::rgb(0.14, 0.92, 0.36)),
                        (0.55, RGBAStop::rgb(0.20, 0.22, 0.26)),
                        (0.68, RGBAStop::rgb(0.76, 0.80, 0.86)),
                        (0.76, RGBAStop::rgb(0.98, 0.99, 1.0)),
                        (0.82, RGBAStop::rgb(0.08, 0.78, 0.98)),
                        (0.89, RGBAStop::rgb(0.96, 0.18, 0.84)),
                        (0.95, RGBAStop::rgb(0.84, 0.88, 0.92)),
                        (1.0, RGBAStop::rgb(1.0, 1.0, 1.0)),
                    ],
                ),
                Palette::OilSlick => {
                    let ramp_in = (t / 0.06).min(1.0);
                    let hue = 0.76 + 2.35 * t;
                    let sat = 0.94 - 0.14 * ((t - 0.85) / 0.15).max(0.0);
                    let val = ramp_in
                        * (0.68
                            + 0.32 * (t * 2.35 * 2.0 * std::f32::consts::PI + 0.5).sin() * 0.5
                            + 0.16 * t);
                    RGBAStop::from_hsv(hue, sat, val.clamp(0.0, 1.0))
                }
            };
        }
        out
    }
}

fn gradient(t: f32, stops: &[(f32, RGBAStop)]) -> RGBAStop {
    let Some(first) = stops.first() else {
        return RGBAStop::BLACK;
    };
    let Some(last) = stops.last() else {
        return RGBAStop::BLACK;
    };
    if t <= first.0 {
        return first.1;
    }
    if t >= last.0 {
        return last.1;
    }
    for pair in stops.windows(2) {
        let (t0, c0) = pair[0];
        let (t1, c1) = pair[1];
        if t >= t0 && t <= t1 {
            let u = (t - t0) / (t1 - t0).max(0.0001);
            return RGBAStop::rgb(
                c0.red + (c1.red - c0.red) * u,
                c0.green + (c1.green - c0.green) * u,
                c0.blue + (c1.blue - c0.blue) * u,
            );
        }
    }
    last.1
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct AudioMapping {
    #[serde(default = "one")]
    pub rms: f32,
    #[serde(default = "one")]
    pub peak: f32,
    #[serde(default = "one")]
    pub bass: f32,
    #[serde(default = "one")]
    pub mid: f32,
    #[serde(default = "one")]
    pub treble: f32,
    #[serde(default = "one")]
    pub flux: f32,
    #[serde(default = "one")]
    pub transient: f32,
}

fn one() -> f32 {
    1.0
}

impl Default for AudioMapping {
    fn default() -> Self {
        Self {
            rms: 1.0,
            peak: 1.0,
            bass: 1.0,
            mid: 1.0,
            treble: 1.0,
            flux: 1.0,
            transient: 1.0,
        }
    }
}

impl AudioMapping {
    pub fn clamped(self) -> Self {
        Self {
            rms: clamp01(self.rms),
            peak: clamp01(self.peak),
            bass: clamp01(self.bass),
            mid: clamp01(self.mid),
            treble: clamp01(self.treble),
            flux: clamp01(self.flux),
            transient: clamp01(self.transient),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VisualParameters {
    #[serde(default = "default_intensity")]
    pub intensity: f32,
    #[serde(default = "default_warp")]
    pub warp: f32,
    #[serde(default = "half")]
    pub rotation: f32,
    #[serde(default = "default_diffusion")]
    pub diffusion: f32,
    #[serde(default = "default_decay")]
    pub decay: f32,
    #[serde(default)]
    pub symmetry: f32,
    #[serde(default = "half")]
    pub center_x: f32,
    #[serde(default = "half")]
    pub center_y: f32,
    #[serde(default = "one")]
    pub audio_influence: f32,
    #[serde(default = "half")]
    pub speed: f32,
    #[serde(default = "one", alias = "gammaLift")]
    pub gamma: f32,
}

fn default_intensity() -> f32 {
    0.8
}
fn default_warp() -> f32 {
    0.35
}
fn half() -> f32 {
    0.5
}
fn default_diffusion() -> f32 {
    0.25
}
fn default_decay() -> f32 {
    0.85
}

impl Default for VisualParameters {
    fn default() -> Self {
        Self {
            intensity: 0.8,
            warp: 0.35,
            rotation: 0.5,
            diffusion: 0.25,
            decay: 0.85,
            symmetry: 0.0,
            center_x: 0.5,
            center_y: 0.5,
            audio_influence: 1.0,
            speed: 0.5,
            gamma: 1.0,
        }
    }
}

impl VisualParameters {
    pub fn speed_multiplier(self) -> f32 {
        Self::speed_multiplier_for(self.speed)
    }

    pub fn speed_multiplier_for(normalized: f32) -> f32 {
        let s = if normalized.is_finite() {
            normalized.clamp(0.0, 1.0)
        } else {
            0.5
        };
        0.10 + 1.90 * s * s
    }

    pub fn clamped(self) -> Self {
        Self {
            intensity: clamp01(self.intensity),
            warp: clamp01(self.warp),
            rotation: clamp01(self.rotation),
            diffusion: clamp01(self.diffusion),
            decay: clamp01(self.decay),
            symmetry: clamp01(self.symmetry),
            center_x: clamp01(self.center_x),
            center_y: clamp01(self.center_y),
            audio_influence: clamp01(self.audio_influence),
            speed: clamp01(self.speed),
            gamma: clamp_gamma(self.gamma),
        }
    }
}

fn clamp_gamma(v: f32) -> f32 {
    if v.is_finite() {
        v.clamp(0.40, 2.20)
    } else {
        1.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PresetField {
    WaveEffect,
    FeedbackEffect,
    TranslationMap,
    DisplayTransform,
    ColorTable,
    Palette,
    PaletteModulation,
    OverwriteSeeding,
    RetroGrid,
    AudioMapping,
    Intensity,
    Warp,
    Rotation,
    Diffusion,
    Decay,
    Symmetry,
    CenterX,
    CenterY,
    AudioInfluence,
    Speed,
}

impl PresetField {
    pub const ALL: &'static [Self] = &[
        Self::WaveEffect,
        Self::FeedbackEffect,
        Self::TranslationMap,
        Self::DisplayTransform,
        Self::ColorTable,
        Self::Palette,
        Self::PaletteModulation,
        Self::OverwriteSeeding,
        Self::RetroGrid,
        Self::AudioMapping,
        Self::Intensity,
        Self::Warp,
        Self::Rotation,
        Self::Diffusion,
        Self::Decay,
        Self::Symmetry,
        Self::CenterX,
        Self::CenterY,
        Self::AudioInfluence,
        Self::Speed,
    ];
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VisualPreset {
    pub schema_version: i32,
    pub id: Uuid,
    pub name: String,
    pub wave_effect: WaveEffect,
    pub feedback_effect: FeedbackEffect,
    pub translation_map: TranslationMap,
    pub display_transform: DisplayTransform,
    pub color_table: ColorTable,
    pub palette: Palette,
    pub palette_modulation: bool,
    pub overwrite_seeding: bool,
    pub retro_grid: bool,
    pub audio_mapping: AudioMapping,
    pub parameters: VisualParameters,
    pub locked_fields: HashSet<PresetField>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawVisualPreset {
    schema_version: Option<i32>,
    id: Option<Uuid>,
    name: Option<String>,
    wave_effect: Option<String>,
    feedback_effect: Option<String>,
    translation_map: Option<String>,
    display_transform: Option<String>,
    color_table: Option<String>,
    palette: Option<Palette>,
    palette_modulation: Option<bool>,
    overwrite_seeding: Option<bool>,
    retro_grid: Option<bool>,
    audio_mapping: Option<AudioMapping>,
    parameters: Option<VisualParameters>,
    locked_fields: Option<HashSet<PresetField>>,
}

impl<'de> Deserialize<'de> for VisualPreset {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let raw = RawVisualPreset::deserialize(deserializer)?;
        let version = raw.schema_version.unwrap_or(1);
        if version > VisualPreset::CURRENT_SCHEMA_VERSION {
            return Err(serde::de::Error::custom(format!(
                "unsupported schema version {version}"
            )));
        }
        let id = raw
            .id
            .ok_or_else(|| serde::de::Error::missing_field("id"))?;
        let name = raw
            .name
            .ok_or_else(|| serde::de::Error::missing_field("name"))?;
        let wave_raw = raw
            .wave_effect
            .ok_or_else(|| serde::de::Error::missing_field("waveEffect"))?;
        let feedback_raw = raw
            .feedback_effect
            .ok_or_else(|| serde::de::Error::missing_field("feedbackEffect"))?;
        let display_raw = raw
            .display_transform
            .ok_or_else(|| serde::de::Error::missing_field("displayTransform"))?;
        let table_raw = raw
            .color_table
            .ok_or_else(|| serde::de::Error::missing_field("colorTable"))?;
        let palette = raw
            .palette
            .ok_or_else(|| serde::de::Error::missing_field("palette"))?;

        let preset = VisualPreset {
            schema_version: version,
            id,
            name,
            wave_effect: Self::migrate_wave(&wave_raw),
            feedback_effect: Self::migrate_feedback(&feedback_raw),
            translation_map: raw
                .translation_map
                .as_deref()
                .and_then(TranslationMap::from_raw)
                .unwrap_or(TranslationMap::None),
            display_transform: Self::migrate_display(&display_raw, version),
            color_table: Self::migrate_color_table(&table_raw),
            palette,
            palette_modulation: raw.palette_modulation.unwrap_or(false),
            overwrite_seeding: raw.overwrite_seeding.unwrap_or(false),
            retro_grid: raw.retro_grid.unwrap_or(false),
            audio_mapping: raw.audio_mapping.unwrap_or_default(),
            parameters: raw.parameters.unwrap_or_default(),
            locked_fields: raw.locked_fields.unwrap_or_default(),
        };
        preset.validated().map_err(serde::de::Error::custom)
    }
}

impl VisualPreset {
    pub const CURRENT_SCHEMA_VERSION: i32 = 3;

    pub fn validated(&self) -> Result<Self, PresetValidationError> {
        if self.schema_version > Self::CURRENT_SCHEMA_VERSION {
            return Err(PresetValidationError::UnsupportedSchema(
                self.schema_version,
            ));
        }
        if self.name.trim().is_empty() {
            return Err(PresetValidationError::InvalidField("name".into()));
        }
        let mut copy = self.clone();
        copy.schema_version = Self::CURRENT_SCHEMA_VERSION;
        copy.parameters = copy.parameters.clamped();
        copy.audio_mapping = copy.audio_mapping.clamped();
        Ok(copy)
    }

    pub fn render_configuration(&self) -> RenderConfiguration {
        RenderConfiguration::from_preset(self)
    }

    fn migrate_wave(raw: &str) -> WaveEffect {
        if let Some(direct) = WaveEffect::from_raw(raw) {
            return direct;
        }
        match raw {
            "line" | "plasma" | "lineVW" | "lineHS" | "lineHL" | "lineVS" | "lineVL" | "lineX"
            | "pete" | "zaphTest" => WaveEffect::Waveform,
            "radial" | "lissa" => WaveEffect::Lissajous,
            "spark" | "lightning1" | "lightning2" => WaveEffect::Lightning,
            "dotHS" | "dotHL" | "dotVL" | "dotVS" | "dotVSSine" => WaveEffect::Dots,
            "spikeS" | "spikeL" | "spike" => WaveEffect::Spikes,
            "walking" | "falling" => WaveEffect::ScanSweep,
            "zippy1" | "zippy2" => WaveEffect::Zippy,
            "lineageSpiral" => WaveEffect::Spiral,
            "lineagePyro" => WaveEffect::Pyro,
            "lineageWarp" => WaveEffect::Warp,
            _ => WaveEffect::Waveform,
        }
    }

    fn migrate_feedback(raw: &str) -> FeedbackEffect {
        if let Some(direct) = FeedbackEffect::from_raw(raw) {
            return direct;
        }
        match raw {
            "flame" | "upSlow" | "upSubtle" | "upFast" => FeedbackEffect::FlameUp,
            "smear" | "leftSlow" | "leftSubtle" | "leftFast" | "rightSlow" | "rightSubtle"
            | "rightFast" => FeedbackEffect::FlameSide,
            "vortex" | "waterSubtle" => FeedbackEffect::Water,
            "diffuse" => FeedbackEffect::Fade,
            "zzz" => FeedbackEffect::RippleShear,
            _ => FeedbackEffect::FlameUp,
        }
    }

    fn migrate_display(raw: &str, schema_version: i32) -> DisplayTransform {
        if schema_version == 1 && raw == "kaleidoscope" {
            return DisplayTransform::Kaleidoscope90;
        }
        if let Some(direct) = DisplayTransform::from_raw(raw) {
            return direct;
        }
        match raw {
            "normal" => DisplayTransform::Upwards,
            "mirrorHorizontal" => DisplayTransform::HorizontalSplitOut,
            "mirrorQuad" => DisplayTransform::Kaleidoscope,
            _ => DisplayTransform::Upwards,
        }
    }

    fn migrate_color_table(raw: &str) -> ColorTable {
        if let Some(direct) = ColorTable::from_raw(raw) {
            return direct;
        }
        match raw {
            "linear" => ColorTable::Identity,
            "bands" => ColorTable::Threshold,
            "solarize" | "absoluteInverse" | "lowRangeInverse" => ColorTable::CenterPeak,
            "pulse" | "pulseAbsolute" => ColorTable::HarmonicPulse,
            "absolute" | "shiftedAbsoluteLow" | "shiftedAbsoluteHigh" | "lowRangeAbsolute" => {
                ColorTable::CenterValley
            }
            _ => ColorTable::Identity,
        }
    }

    pub fn built_ins() -> Vec<VisualPreset> {
        vec![
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111101").unwrap(),
                name: "Classic Fire".into(),
                wave_effect: WaveEffect::Waveform,
                feedback_effect: FeedbackEffect::FlameUp,
                translation_map: TranslationMap::None,
                display_transform: DisplayTransform::Upwards,
                color_table: ColorTable::Identity,
                palette: Palette::Fire,
                palette_modulation: false,
                overwrite_seeding: false,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.85,
                    warp: 0.42,
                    diffusion: 0.35,
                    decay: 0.88,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111102").unwrap(),
                name: "Orbital Vortex".into(),
                wave_effect: WaveEffect::FireFlies,
                feedback_effect: FeedbackEffect::FlameUp,
                translation_map: TranslationMap::Orbit,
                display_transform: DisplayTransform::Upwards,
                color_table: ColorTable::Identity,
                palette: Palette::Electric,
                palette_modulation: false,
                overwrite_seeding: false,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.88,
                    warp: 0.48,
                    diffusion: 0.30,
                    decay: 0.90,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111103").unwrap(),
                name: "Lissajous Kaleidoscope".into(),
                wave_effect: WaveEffect::Lissajous,
                feedback_effect: FeedbackEffect::Water,
                translation_map: TranslationMap::None,
                display_transform: DisplayTransform::Kaleidoscope90,
                color_table: ColorTable::CenterPeak,
                palette: Palette::Ice,
                palette_modulation: false,
                overwrite_seeding: false,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.85,
                    warp: 0.38,
                    diffusion: 0.32,
                    decay: 0.87,
                    symmetry: 0.2,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111104").unwrap(),
                name: "Pyro Burst".into(),
                wave_effect: WaveEffect::Pyro,
                feedback_effect: FeedbackEffect::FlameUp,
                translation_map: TranslationMap::ZoomOut,
                display_transform: DisplayTransform::Upwards,
                color_table: ColorTable::Identity,
                palette: Palette::Ember,
                palette_modulation: false,
                overwrite_seeding: false,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.90,
                    warp: 0.35,
                    diffusion: 0.28,
                    decay: 0.89,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111105").unwrap(),
                name: "Warp Tunnel".into(),
                wave_effect: WaveEffect::Warp,
                feedback_effect: FeedbackEffect::Fade,
                translation_map: TranslationMap::Tunnel,
                display_transform: DisplayTransform::Upwards,
                color_table: ColorTable::HarmonicPulse,
                palette: Palette::Neon,
                palette_modulation: true,
                overwrite_seeding: false,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.86,
                    warp: 0.55,
                    diffusion: 0.20,
                    decay: 0.91,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111106").unwrap(),
                name: "Zippy Plasma".into(),
                wave_effect: WaveEffect::Zippy,
                feedback_effect: FeedbackEffect::Weird,
                translation_map: TranslationMap::Swirl,
                display_transform: DisplayTransform::Kaleidoscope,
                color_table: ColorTable::CenterValley,
                palette: Palette::Psychedelic,
                palette_modulation: true,
                overwrite_seeding: false,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.84,
                    warp: 0.45,
                    diffusion: 0.35,
                    decay: 0.88,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111107").unwrap(),
                name: "Skyline Lightning".into(),
                wave_effect: WaveEffect::Lightning,
                feedback_effect: FeedbackEffect::Skyline,
                translation_map: TranslationMap::Ripple,
                display_transform: DisplayTransform::HorizontalSplitOut,
                color_table: ColorTable::Threshold,
                palette: Palette::Ocean,
                palette_modulation: false,
                overwrite_seeding: false,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.86,
                    warp: 0.40,
                    diffusion: 0.40,
                    decay: 0.86,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111108").unwrap(),
                name: "Blue Fire".into(),
                wave_effect: WaveEffect::FilledRibbon,
                feedback_effect: FeedbackEffect::FlameUp,
                translation_map: TranslationMap::None,
                display_transform: DisplayTransform::Kaleidoscope,
                color_table: ColorTable::Identity,
                palette: Palette::BlueFire,
                palette_modulation: false,
                overwrite_seeding: true,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.92,
                    warp: 0.45,
                    diffusion: 0.36,
                    decay: 0.91,
                    speed: 0.46,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111109").unwrap(),
                name: "Metallic Lightning".into(),
                wave_effect: WaveEffect::Lightning,
                feedback_effect: FeedbackEffect::ChromeCell,
                translation_map: TranslationMap::ZoomOut,
                display_transform: DisplayTransform::Kaleidoscope,
                color_table: ColorTable::HarmonicPulse,
                palette: Palette::Metallic,
                palette_modulation: false,
                overwrite_seeding: true,
                retro_grid: true,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.90,
                    warp: 0.42,
                    diffusion: 0.12,
                    decay: 0.92,
                    speed: 0.48,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111110").unwrap(),
                name: "Solar Flare".into(),
                wave_effect: WaveEffect::Spikes,
                feedback_effect: FeedbackEffect::SolarFlame,
                translation_map: TranslationMap::None,
                display_transform: DisplayTransform::Upwards,
                color_table: ColorTable::Inverse,
                palette: Palette::Solar,
                palette_modulation: false,
                overwrite_seeding: true,
                retro_grid: false,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.92,
                    warp: 0.52,
                    diffusion: 0.34,
                    decay: 0.92,
                    center_y: 0.70,
                    speed: 0.44,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
            VisualPreset {
                schema_version: Self::CURRENT_SCHEMA_VERSION,
                id: Uuid::parse_str("11111111-1111-4111-8111-111111111111").unwrap(),
                name: "Oil Shimmer".into(),
                wave_effect: WaveEffect::Spikes,
                feedback_effect: FeedbackEffect::OilShimmer,
                translation_map: TranslationMap::None,
                display_transform: DisplayTransform::Upwards,
                color_table: ColorTable::HarmonicPulse,
                palette: Palette::OilSlick,
                palette_modulation: false,
                overwrite_seeding: true,
                retro_grid: true,
                audio_mapping: AudioMapping::default(),
                parameters: VisualParameters {
                    intensity: 0.92,
                    warp: 0.55,
                    diffusion: 0.42,
                    decay: 0.93,
                    center_y: 0.92,
                    speed: 0.42,
                    ..VisualParameters::default()
                },
                locked_fields: HashSet::new(),
            },
        ]
    }

    pub fn built_in_ids() -> HashSet<Uuid> {
        Self::built_ins().into_iter().map(|p| p.id).collect()
    }

    pub fn fallback() -> VisualPreset {
        Self::built_ins().into_iter().next().unwrap()
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct RenderConfiguration {
    pub wave_effect: WaveEffect,
    pub feedback_effect: FeedbackEffect,
    pub translation_map: TranslationMap,
    pub display_transform: DisplayTransform,
    pub color_table: ColorTable,
    pub palette: Palette,
    pub palette_modulation: bool,
    pub overwrite_seeding: bool,
    pub retro_grid: bool,
    pub parameters: VisualParameters,
    pub audio_mapping: AudioMapping,
    pub palette_stops: [RGBAStop; 256],
    pub intensity_table_values: [f32; 256],
}

impl RenderConfiguration {
    pub fn from_preset(preset: &VisualPreset) -> Self {
        Self {
            wave_effect: preset.wave_effect,
            feedback_effect: preset.feedback_effect,
            translation_map: preset.translation_map,
            display_transform: preset.display_transform,
            color_table: preset.color_table,
            palette: preset.palette,
            palette_modulation: preset.palette_modulation,
            overwrite_seeding: preset.overwrite_seeding,
            retro_grid: preset.retro_grid,
            parameters: preset.parameters.clamped(),
            audio_mapping: preset.audio_mapping.clamped(),
            palette_stops: PaletteLibrary::stops(preset.palette),
            intensity_table_values: IntensityTableLibrary::values(preset.color_table),
        }
    }
}

pub struct PresetStore {
    presets: Vec<VisualPreset>,
    built_in_ids: HashSet<Uuid>,
    directory: PathBuf,
}

impl PresetStore {
    pub fn default_directory() -> PathBuf {
        if let Some(dirs) = ProjectDirs::from("com", "myekraken", "MyeKraken") {
            dirs.data_local_dir().to_path_buf()
        } else {
            PathBuf::from(".myekraken")
        }
    }

    pub fn new(directory: impl AsRef<Path>) -> Self {
        let mut store = Self {
            presets: Vec::new(),
            built_in_ids: VisualPreset::built_in_ids(),
            directory: directory.as_ref().to_path_buf(),
        };
        store.load();
        store
    }

    pub fn presets(&self) -> &[VisualPreset] {
        &self.presets
    }

    pub fn is_built_in(&self, preset: &VisualPreset) -> bool {
        self.built_in_ids.contains(&preset.id)
    }

    pub fn load(&mut self) {
        let mut loaded = VisualPreset::built_ins();
        let path = self.directory.join("presets.json");
        if let Ok(data) = fs::read(&path) {
            if let Ok(decoded) = serde_json::from_slice::<Vec<VisualPreset>>(&data) {
                for preset in decoded {
                    if let Ok(valid) = preset.validated() {
                        if !self.built_in_ids.contains(&valid.id) {
                            loaded.push(valid);
                        }
                    }
                }
            }
        }
        self.presets = loaded;
    }

    fn save_user_presets(&self) {
        let users: Vec<&VisualPreset> = self
            .presets
            .iter()
            .filter(|p| !self.built_in_ids.contains(&p.id))
            .collect();
        if fs::create_dir_all(&self.directory).is_err() {
            return;
        }
        let Ok(data) = serde_json::to_vec_pretty(&users) else {
            return;
        };
        if let Ok(mut tmp) = tempfile::NamedTempFile::new_in(&self.directory) {
            if tmp.write_all(&data).is_ok() {
                let _ = tmp.persist(self.directory.join("presets.json"));
            }
        }
    }

    pub fn save(&mut self, preset: VisualPreset) -> VisualPreset {
        let sanitized = preset.validated().unwrap_or(preset);
        if self.is_built_in(&sanitized) {
            let mut copy = sanitized;
            copy.id = Uuid::new_v4();
            copy.name = format!("{} Custom", copy.name);
            self.presets.push(copy.clone());
            self.save_user_presets();
            return copy;
        }
        if let Some(slot) = self.presets.iter_mut().find(|p| p.id == sanitized.id) {
            *slot = sanitized.clone();
        } else {
            self.presets.push(sanitized.clone());
        }
        self.save_user_presets();
        sanitized
    }

    pub fn duplicate(&mut self, preset: &VisualPreset) -> VisualPreset {
        let mut copy = preset.clone();
        copy.id = Uuid::new_v4();
        copy.name.push_str(" Copy");
        self.presets.push(copy.clone());
        self.save_user_presets();
        copy
    }

    pub fn delete(&mut self, preset: &VisualPreset) {
        if self.is_built_in(preset) {
            return;
        }
        self.presets.retain(|p| p.id != preset.id);
        self.save_user_presets();
    }
}

#[derive(Clone, Copy, Debug)]
pub struct SplitMix64 {
    state: u64,
}

impl SplitMix64 {
    pub const fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    /// Generates a fresh 64-bit seed from OS randomness (`RandomState`), wall-clock
    /// nanoseconds, and process ID so each app launch starts with an independent sequence.
    pub fn random_seed() -> u64 {
        let mut hasher = RandomState::new().build_hasher();
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        hasher.write_u128(nanos);
        hasher.write_u32(std::process::id());
        let raw = hasher.finish();
        // Mix through one SplitMix64 step to avalanche all bits.
        let mut mixer = Self::new(raw ^ 0xC740_6A53_BEEF_1234);
        mixer.next_u64()
    }

    pub fn from_entropy() -> Self {
        Self::new(Self::random_seed())
    }

    pub fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    pub fn unit(&mut self) -> f32 {
        ((self.next_u64() >> 40) as f32) / ((1u64 << 24) as f32)
    }

    pub fn index(&mut self, count: usize) -> usize {
        if count == 0 {
            0
        } else {
            (self.next_u64() % (count as u64)) as usize
        }
    }
}

pub struct PresetRandomizer;

impl PresetRandomizer {
    pub fn mutate(preset: &VisualPreset, seed: u64) -> VisualPreset {
        let mut rng = SplitMix64::new(seed);
        let mut result = preset.clone();

        // Only randomize main visual effect controls; advanced tuning parameters
        // (speed, audio_influence, intensity, warp, rotation, diffusion, decay,
        // symmetry, center_x/y, gamma) and classic mode toggles are preserved.
        let effect_fields = [
            PresetField::WaveEffect,
            PresetField::FeedbackEffect,
            PresetField::TranslationMap,
            PresetField::DisplayTransform,
            PresetField::ColorTable,
            PresetField::Palette,
            PresetField::PaletteModulation,
        ];

        let mut effect_pool: Vec<PresetField> = effect_fields
            .into_iter()
            .filter(|f| !preset.locked_fields.contains(f))
            .collect();
        let effect_mutations = effect_pool.len().min(2);
        for _ in 0..effect_mutations {
            let idx = rng.index(effect_pool.len());
            let field = effect_pool.remove(idx);
            match field {
                PresetField::WaveEffect => {
                    result.wave_effect =
                        pick_different(&mut rng, WaveEffect::ALL, result.wave_effect);
                }
                PresetField::FeedbackEffect => {
                    result.feedback_effect =
                        pick_different(&mut rng, FeedbackEffect::ALL, result.feedback_effect);
                }
                PresetField::TranslationMap => {
                    result.translation_map =
                        pick_different(&mut rng, TranslationMap::ALL, result.translation_map);
                }
                PresetField::DisplayTransform => {
                    result.display_transform =
                        pick_different(&mut rng, DisplayTransform::ALL, result.display_transform);
                }
                PresetField::ColorTable => {
                    result.color_table =
                        pick_different(&mut rng, ColorTable::ALL, result.color_table);
                }
                PresetField::Palette => {
                    result.palette = pick_different(&mut rng, Palette::ALL, result.palette);
                }
                PresetField::PaletteModulation => {
                    result.palette_modulation = !result.palette_modulation;
                }
                _ => {}
            }
        }

        result
    }
}

fn pick_different<T: Copy + PartialEq>(rng: &mut SplitMix64, all: &[T], current: T) -> T {
    if all.len() <= 1 {
        return current;
    }
    let target = rng.index(all.len() - 1);
    let mut seen = 0;
    for &item in all {
        if item != current {
            if seen == target {
                return item;
            }
            seen += 1;
        }
    }
    current
}

#[derive(Clone, Copy, Debug)]
pub struct AutomaticSelectionController {
    has_heard_audio: bool,
    silence_seconds: f32,
    armed: bool,
    last_sequence: u64,
    stale_seconds: f32,
}

impl Default for AutomaticSelectionController {
    fn default() -> Self {
        Self::new()
    }
}

impl AutomaticSelectionController {
    pub const DEFAULT_SILENCE_THRESHOLD_SECS: f32 = 2.0;

    pub const fn new() -> Self {
        Self {
            has_heard_audio: false,
            silence_seconds: 0.0,
            armed: false,
            last_sequence: 0,
            stale_seconds: 0.0,
        }
    }

    pub fn reset(&mut self) {
        self.has_heard_audio = false;
        self.silence_seconds = 0.0;
        self.armed = false;
        self.stale_seconds = 0.0;
    }

    pub fn is_armed(&self) -> bool {
        self.armed
    }

    /// Watches audio energy across time:
    /// 1. Records once audible music has been heard (`has_heard_audio`).
    /// 2. When silence lasts at least `silence_threshold_secs` (either low `rms`/`peak`
    ///    or a paused/stale audio stream), arms for the next song without switching mid-silence.
    /// 3. The moment audio resumes on the next song, fires once (`true`) and disarms.
    pub fn update(
        &mut self,
        raw_dt: f32,
        features: &AudioFeatureFrame,
        locked: bool,
        silence_threshold_secs: f32,
    ) -> bool {
        if locked {
            self.armed = false;
            self.silence_seconds = 0.0;
            return false;
        }

        let dt = if raw_dt.is_finite() {
            raw_dt.clamp(0.0, 0.25)
        } else {
            1.0 / 60.0
        };
        let threshold = if silence_threshold_secs.is_finite() {
            silence_threshold_secs.clamp(0.5, 10.0)
        } else {
            Self::DEFAULT_SILENCE_THRESHOLD_SECS
        };

        if features.sequence != self.last_sequence {
            self.last_sequence = features.sequence;
            self.stale_seconds = 0.0;
        } else {
            self.stale_seconds += dt;
        }

        let stream_is_stale = self.stale_seconds >= 0.35;
        let is_audible = !stream_is_stale && (features.rms >= 0.04 || features.peak >= 0.06);
        let is_silent = stream_is_stale || (features.rms < 0.03 && features.peak < 0.05);

        if is_audible {
            self.silence_seconds = 0.0;
            self.has_heard_audio = true;
            if self.armed {
                self.armed = false;
                return true;
            }
            return false;
        }

        if is_silent && self.has_heard_audio {
            self.silence_seconds += dt;
            if self.silence_seconds >= threshold {
                self.armed = true;
            }
        }

        false
    }
}

fn clamp01(v: f32) -> f32 {
    if v.is_finite() {
        v.clamp(0.0, 1.0)
    } else {
        0.0
    }
}
