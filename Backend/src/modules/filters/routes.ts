import { and, eq } from "drizzle-orm";
import { Hono } from "hono";
import { db } from "../../db/client";
import { userFilters } from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";

export type FilterCategory =
  | "Monochrome"
  | "Film"
  | "Cinema"
  | "Portrait"
  | "Editorial"
  | "Vintage"
  | "Mood"
  | "Vibrant"
  | "Night"
  | "Minimal";

export type FilterIconKey =
  | "contrast"
  | "film"
  | "movie"
  | "face"
  | "auto_awesome"
  | "wb_sunny"
  | "nights_stay"
  | "palette"
  | "blur_on"
  | "grain"
  | "flare"
  | "landscape"
  | "filter_vintage"
  | "camera"
  | "tonality"
  | "invert_colors";

export interface FilterDefinition {
  id: string;
  name: string;
  category: FilterCategory;
  description: string;
  icon: FilterIconKey;
  swatchHex: string;
  isDefault: boolean;
  matrix: number[];
}

export const SERVER_FILTERS: readonly FilterDefinition[] = [
  // --- 10 Default Pre-Installed Everyday Filters ---
  {
    id: "noir_mono",
    name: "Noir",
    category: "Monochrome",
    description: "Deep-contrast monochrome with crisp shadows",
    icon: "contrast",
    swatchHex: "#1C1C1C",
    isDefault: true,
    matrix: [
      0.34, 0.59, 0.11, 0, -18,
      0.34, 0.59, 0.11, 0, -18,
      0.34, 0.59, 0.11, 0, -18,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "warm_film",
    name: "Warm 400",
    category: "Film",
    description: "Gentle tungsten warmth on 400 stock",
    icon: "film",
    swatchHex: "#C99A6E",
    isDefault: true,
    matrix: [
      1.07, 0.03, 0.0, 0, 6,
      0.01, 1.02, 0.01, 0, 2,
      0.0, 0.02, 0.91, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "crisp_hd",
    name: "Crisp HD",
    category: "Minimal",
    description: "Clean contrast lift with neutral color",
    icon: "camera",
    swatchHex: "#8A929A",
    isDefault: true,
    matrix: [
      1.12, -0.02, -0.02, 0, -5,
      -0.02, 1.12, -0.02, 0, -5,
      -0.02, -0.02, 1.12, 0, -5,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "silver_gelatin",
    name: "Silver",
    category: "Monochrome",
    description: "Balanced darkroom print luminous midtones",
    icon: "tonality",
    swatchHex: "#5C5C5C",
    isDefault: true,
    matrix: [
      0.31, 0.60, 0.09, 0, 6,
      0.30, 0.59, 0.09, 0, 5,
      0.29, 0.58, 0.10, 0, 3,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "golden_hour",
    name: "Golden",
    category: "Film",
    description: "Soft amber late-afternoon daylight grade",
    icon: "wb_sunny",
    swatchHex: "#D9A05B",
    isDefault: true,
    matrix: [
      1.14, 0.06, -0.02, 0, 10,
      0.04, 1.04, -0.02, 0, 4,
      -0.02, 0.0, 0.82, 0, -10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "matte_editorial",
    name: "Matte",
    category: "Editorial",
    description: "Lifted blacks and restrained saturation",
    icon: "blur_on",
    swatchHex: "#6E6A65",
    isDefault: true,
    matrix: [
      0.86, 0.06, 0.03, 0, 18,
      0.04, 0.88, 0.03, 0, 17,
      0.03, 0.05, 0.85, 0, 19,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "nordic_cool",
    name: "Nordic",
    category: "Editorial",
    description: "Steel-blue daylight with muted greens",
    icon: "landscape",
    swatchHex: "#5B788E",
    isDefault: true,
    matrix: [
      0.92, 0.04, 0.02, 0, -4,
      0.02, 0.96, 0.04, 0, 0,
      0.03, 0.08, 1.07, 0, 8,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "portrait_soft",
    name: "Studio Soft",
    category: "Portrait",
    description: "Flattering skin tones and soft lift",
    icon: "face",
    swatchHex: "#D4B19C",
    isDefault: true,
    matrix: [
      1.04, 0.05, 0.01, 0, 8,
      0.02, 1.01, 0.01, 0, 6,
      0.01, 0.02, 0.96, 0, 4,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "cinestill_tungsten",
    name: "Cinestill",
    category: "Cinema",
    description: "Cool tungsten shadows and halation balance",
    icon: "movie",
    swatchHex: "#3C5E73",
    isDefault: true,
    matrix: [
      0.96, 0.02, 0.04, 0, -4,
      0.01, 1.02, 0.05, 0, -2,
      0.03, 0.06, 1.12, 0, 10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "vivid_pro",
    name: "Vivid Pro",
    category: "Vibrant",
    description: "Balanced punchy color without clipping",
    icon: "auto_awesome",
    swatchHex: "#2F80ED",
    isDefault: true,
    matrix: [
      1.18, -0.06, -0.03, 0, -3,
      -0.04, 1.16, -0.04, 0, -3,
      -0.03, -0.05, 1.19, 0, -3,
      0, 0, 0, 1, 0,
    ],
  },

  // --- 40 Server-Installable Studio Filters ---
  {
    id: "portra_400",
    name: "Portra",
    category: "Portrait",
    description: "Creamy highlights with natural warm skin",
    icon: "face",
    swatchHex: "#D9B99B",
    isDefault: false,
    matrix: [
      1.05, 0.04, 0.01, 0, 9,
      0.02, 1.02, 0.02, 0, 7,
      0.0, 0.04, 0.93, 0, 5,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "velvia_vivid",
    name: "Velvia",
    category: "Vibrant",
    description: "Rich slide-film saturation and punch",
    icon: "palette",
    swatchHex: "#1E8449",
    isDefault: false,
    matrix: [
      1.24, -0.10, -0.04, 0, -8,
      -0.06, 1.22, -0.06, 0, -6,
      -0.05, -0.08, 1.25, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "kodachrome",
    name: "Kodachrome",
    category: "Film",
    description: "Classic saturated reds and deep blacks",
    icon: "film",
    swatchHex: "#B04A3A",
    isDefault: false,
    matrix: [
      1.20, 0.02, -0.06, 0, -8,
      -0.02, 1.08, -0.03, 0, -6,
      -0.05, -0.02, 0.96, 0, -10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "tri_x",
    name: "Tri-X",
    category: "Monochrome",
    description: "Punchy street-photography silver grain contrast",
    icon: "grain",
    swatchHex: "#2B2B2B",
    isDefault: false,
    matrix: [
      0.40, 0.52, 0.14, 0, -14,
      0.40, 0.52, 0.14, 0, -14,
      0.40, 0.52, 0.14, 0, -14,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "infrared_bw",
    name: "Infrared",
    category: "Monochrome",
    description: "Red-weighted monochrome darkening blue skies",
    icon: "invert_colors",
    swatchHex: "#3D3D3D",
    isDefault: false,
    matrix: [
      0.72, 0.24, 0.04, 0, -6,
      0.72, 0.24, 0.04, 0, -6,
      0.72, 0.24, 0.04, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "high_key",
    name: "High Key",
    category: "Editorial",
    description: "Airy elevated exposure with crisp whites",
    icon: "flare",
    swatchHex: "#DEDBD6",
    isDefault: false,
    matrix: [
      1.04, 0.02, 0.02, 0, 24,
      0.02, 1.04, 0.02, 0, 24,
      0.02, 0.02, 1.04, 0, 26,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "amber_cinema",
    name: "Amber",
    category: "Cinema",
    description: "Warm highlight balance and neutral shadows",
    icon: "movie",
    swatchHex: "#C47D3B",
    isDefault: false,
    matrix: [
      1.12, 0.05, -0.05, 0, 6,
      0.02, 0.99, 0.02, 0, 0,
      -0.04, 0.08, 0.96, 0, 4,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "deep_emerald",
    name: "Emerald",
    category: "Mood",
    description: "Muted forest greens and cool charcoal",
    icon: "landscape",
    swatchHex: "#2E5A4C",
    isDefault: false,
    matrix: [
      0.88, 0.04, 0.0, 0, -6,
      0.02, 1.08, 0.04, 0, -2,
      0.0, 0.06, 0.98, 0, -4,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "tokyo_night",
    name: "Tokyo Night",
    category: "Night",
    description: "Cool indigo shadows for neon streets",
    icon: "nights_stay",
    swatchHex: "#2B3A67",
    isDefault: false,
    matrix: [
      0.92, 0.0, 0.08, 0, -6,
      0.02, 0.95, 0.08, 0, -4,
      0.08, 0.10, 1.18, 0, 12,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "sahara",
    name: "Sahara",
    category: "Mood",
    description: "Sun-baked sandstone warmth and dust",
    icon: "wb_sunny",
    swatchHex: "#C89B63",
    isDefault: false,
    matrix: [
      1.15, 0.08, 0.0, 0, 10,
      0.05, 1.04, 0.01, 0, 4,
      -0.02, 0.02, 0.78, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "cyber_mono",
    name: "Cyber Mono",
    category: "Monochrome",
    description: "Steely high-acutance cyan-tinted monochrome",
    icon: "contrast",
    swatchHex: "#34495E",
    isDefault: false,
    matrix: [
      0.24, 0.62, 0.12, 0, -10,
      0.28, 0.65, 0.14, 0, -6,
      0.34, 0.68, 0.18, 0, 2,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "pastel_mist",
    name: "Pastel Mist",
    category: "Minimal",
    description: "Soft lifted shadows with gentle color",
    icon: "blur_on",
    swatchHex: "#C9C5CE",
    isDefault: false,
    matrix: [
      0.88, 0.08, 0.04, 0, 22,
      0.05, 0.89, 0.06, 0, 20,
      0.06, 0.06, 0.92, 0, 24,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "bleach_bypass",
    name: "Bleach",
    category: "Cinema",
    description: "Desaturated silver-retained dramatic contrast",
    icon: "movie",
    swatchHex: "#515A5A",
    isDefault: false,
    matrix: [
      0.66, 0.42, 0.10, 0, -14,
      0.16, 0.90, 0.12, 0, -14,
      0.14, 0.40, 0.64, 0, -12,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "velvet",
    name: "Velvet",
    category: "Mood",
    description: "Deep plum-charcoal shadows and warm skin",
    icon: "tonality",
    swatchHex: "#6D4C5E",
    isDefault: false,
    matrix: [
      1.04, 0.02, 0.06, 0, -4,
      0.01, 0.92, 0.04, 0, -6,
      0.06, 0.02, 1.02, 0, 2,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "sepia_silk",
    name: "Sepia Silk",
    category: "Vintage",
    description: "Refined warm archival sepia print",
    icon: "filter_vintage",
    swatchHex: "#947456",
    isDefault: false,
    matrix: [
      0.42, 0.66, 0.16, 0, 8,
      0.34, 0.56, 0.14, 0, 2,
      0.22, 0.42, 0.10, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "arctic",
    name: "Arctic",
    category: "Night",
    description: "Crisp glacier whites and frost blues",
    icon: "nights_stay",
    swatchHex: "#89AFC4",
    isDefault: false,
    matrix: [
      0.90, 0.04, 0.04, 0, 4,
      0.03, 0.99, 0.06, 0, 8,
      0.05, 0.08, 1.14, 0, 16,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "sunset_35",
    name: "Sunset 35",
    category: "Film",
    description: "Glowing rose-gold 35mm twilight warmth",
    icon: "flare",
    swatchHex: "#D4785A",
    isDefault: false,
    matrix: [
      1.16, 0.06, -0.02, 0, 10,
      0.02, 0.96, 0.02, 0, 0,
      0.02, 0.02, 0.88, 0, 4,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "cobalt",
    name: "Cobalt",
    category: "Vibrant",
    description: "Electric deep blues with clean neutrals",
    icon: "palette",
    swatchHex: "#24478F",
    isDefault: false,
    matrix: [
      0.94, 0.02, 0.02, 0, -4,
      0.01, 0.98, 0.06, 0, -2,
      0.04, 0.06, 1.24, 0, 8,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "espresso",
    name: "Espresso",
    category: "Mood",
    description: "Rich dark-roast warmth and velvety blacks",
    icon: "grain",
    swatchHex: "#4E342E",
    isDefault: false,
    matrix: [
      1.04, 0.06, 0.0, 0, -10,
      0.04, 0.96, 0.0, 0, -12,
      0.0, 0.02, 0.80, 0, -16,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "jade",
    name: "Jade",
    category: "Cinema",
    description: "Cool jade shadows with luminous skin",
    icon: "movie",
    swatchHex: "#3E7A70",
    isDefault: false,
    matrix: [
      0.92, 0.04, 0.02, 0, -2,
      0.02, 1.07, 0.06, 0, 4,
      0.0, 0.08, 1.02, 0, 2,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "faded_90s",
    name: "Faded 90s",
    category: "Vintage",
    description: "Soft magenta highlights and washed blacks",
    icon: "filter_vintage",
    swatchHex: "#9E8290",
    isDefault: false,
    matrix: [
      0.92, 0.08, 0.04, 0, 20,
      0.04, 0.88, 0.06, 0, 16,
      0.06, 0.04, 0.90, 0, 22,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "polaroid",
    name: "Polaroid",
    category: "Vintage",
    description: "Instant-film cyan shadows and milky whites",
    icon: "camera",
    swatchHex: "#A8B8B0",
    isDefault: false,
    matrix: [
      0.96, 0.06, 0.02, 0, 14,
      0.04, 0.98, 0.04, 0, 14,
      0.02, 0.06, 0.94, 0, 10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "chrome",
    name: "Chrome",
    category: "Editorial",
    description: "Metallic neutral midtones and crisp highlights",
    icon: "contrast",
    swatchHex: "#7A8288",
    isDefault: false,
    matrix: [
      0.78, 0.24, 0.08, 0, -4,
      0.16, 0.84, 0.10, 0, -4,
      0.14, 0.22, 0.76, 0, -2,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "dusk",
    name: "Dusk",
    category: "Night",
    description: "Quiet twilight violet-blue atmospheric cast",
    icon: "nights_stay",
    swatchHex: "#4D466E",
    isDefault: false,
    matrix: [
      0.96, 0.02, 0.08, 0, -6,
      0.02, 0.92, 0.06, 0, -8,
      0.08, 0.06, 1.12, 0, 10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "solstice",
    name: "Solstice",
    category: "Vibrant",
    description: "Crisp midsummer warmth with vivid greens",
    icon: "wb_sunny",
    swatchHex: "#D69E2E",
    isDefault: false,
    matrix: [
      1.16, 0.04, -0.04, 0, 4,
      0.02, 1.12, -0.04, 0, 2,
      -0.04, 0.0, 0.86, 0, -4,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "obsidian",
    name: "Obsidian",
    category: "Night",
    description: "Low-key deep blacks for night contrast",
    icon: "tonality",
    swatchHex: "#141416",
    isDefault: false,
    matrix: [
      1.10, 0.0, 0.0, 0, -24,
      0.0, 1.10, 0.0, 0, -24,
      0.0, 0.0, 1.12, 0, -20,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "ivory",
    name: "Ivory",
    category: "Minimal",
    description: "Delicate warm-paper brightness and clean fade",
    icon: "auto_awesome",
    swatchHex: "#E8E1D5",
    isDefault: false,
    matrix: [
      1.02, 0.04, 0.01, 0, 18,
      0.02, 1.01, 0.01, 0, 16,
      0.0, 0.02, 0.94, 0, 12,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "crimson",
    name: "Crimson",
    category: "Mood",
    description: "Rich cinema reds with subdued greens",
    icon: "flare",
    swatchHex: "#8C2D2D",
    isDefault: false,
    matrix: [
      1.18, 0.02, 0.0, 0, 4,
      0.0, 0.90, 0.02, 0, -6,
      0.0, 0.02, 0.92, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "lomo",
    name: "Lomo",
    category: "Vintage",
    description: "Cross-processed punch with emerald shadow tint",
    icon: "filter_vintage",
    swatchHex: "#3C7D5A",
    isDefault: false,
    matrix: [
      1.18, -0.04, -0.04, 0, -6,
      -0.02, 1.18, 0.04, 0, -2,
      -0.04, 0.06, 0.94, 0, -8,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "teal_orange",
    name: "Teal Orange",
    category: "Cinema",
    description: "Signature widescreen warm skin, teal shadows",
    icon: "movie",
    swatchHex: "#2F7D85",
    isDefault: false,
    matrix: [
      1.16, 0.04, -0.10, 0, 6,
      0.0, 1.02, 0.06, 0, -2,
      -0.10, 0.14, 1.12, 0, 6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "haze",
    name: "Haze",
    category: "Minimal",
    description: "Soft atmospheric veil and low contrast",
    icon: "blur_on",
    swatchHex: "#B8B5B0",
    isDefault: false,
    matrix: [
      0.84, 0.08, 0.04, 0, 26,
      0.05, 0.85, 0.05, 0, 24,
      0.04, 0.06, 0.84, 0, 24,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "warm_linen",
    name: "Warm Linen",
    category: "Portrait",
    description: "Clean neutral-warm daylight editorial tone",
    icon: "face",
    swatchHex: "#D1C1AE",
    isDefault: false,
    matrix: [
      1.04, 0.03, 0.0, 0, 10,
      0.02, 1.01, 0.01, 0, 8,
      0.0, 0.02, 0.92, 0, 3,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "graphite",
    name: "Graphite",
    category: "Monochrome",
    description: "Smooth charcoal mid-contrast architectural B&W",
    icon: "grain",
    swatchHex: "#424548",
    isDefault: false,
    matrix: [
      0.29, 0.56, 0.11, 0, -4,
      0.29, 0.56, 0.11, 0, -4,
      0.29, 0.56, 0.11, 0, -2,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "ochre",
    name: "Ochre",
    category: "Editorial",
    description: "Earthy mustard warmth with muted blues",
    icon: "palette",
    swatchHex: "#B88B3B",
    isDefault: false,
    matrix: [
      1.10, 0.08, -0.02, 0, 6,
      0.04, 1.03, -0.02, 0, 2,
      -0.04, 0.0, 0.80, 0, -8,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "alpine",
    name: "Alpine",
    category: "Editorial",
    description: "Pure crisp mountain air and cool whites",
    icon: "landscape",
    swatchHex: "#6A91A8",
    isDefault: false,
    matrix: [
      0.95, 0.02, 0.03, 0, 0,
      0.02, 1.04, 0.04, 0, 2,
      0.04, 0.06, 1.12, 0, 6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "copper",
    name: "Copper",
    category: "Vintage",
    description: "Burnished metallic bronze and deep browns",
    icon: "filter_vintage",
    swatchHex: "#9E5B40",
    isDefault: false,
    matrix: [
      1.14, 0.08, -0.02, 0, 4,
      0.02, 0.96, 0.0, 0, -4,
      -0.02, 0.0, 0.78, 0, -10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "indigo",
    name: "Indigo",
    category: "Night",
    description: "Rich midnight blue shadow depth",
    icon: "nights_stay",
    swatchHex: "#313B72",
    isDefault: false,
    matrix: [
      0.88, 0.04, 0.08, 0, -10,
      0.02, 0.92, 0.08, 0, -8,
      0.08, 0.10, 1.16, 0, 10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "slate",
    name: "Slate",
    category: "Minimal",
    description: "Restrained desaturated concrete editorial tone",
    icon: "tonality",
    swatchHex: "#5D6970",
    isDefault: false,
    matrix: [
      0.72, 0.22, 0.08, 0, 2,
      0.16, 0.76, 0.10, 0, 3,
      0.14, 0.20, 0.72, 0, 6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "sunburst",
    name: "Sunburst",
    category: "Vibrant",
    description: "Bright warm contrast with lively yellows",
    icon: "wb_sunny",
    swatchHex: "#E3A739",
    isDefault: false,
    matrix: [
      1.18, 0.08, -0.04, 0, 12,
      0.04, 1.10, -0.02, 0, 6,
      -0.04, 0.0, 0.84, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "shadow",
    name: "Shadow",
    category: "Mood",
    description: "Deep moody low-key grade with cool rolloff",
    icon: "contrast",
    swatchHex: "#262B30",
    isDefault: false,
    matrix: [
      0.98, 0.02, 0.0, 0, -18,
      0.0, 0.99, 0.02, 0, -16,
      0.02, 0.04, 1.04, 0, -10,
      0, 0, 0, 1, 0,
    ],
  },
];

const FILTER_MAP = new Map<string, FilterDefinition>(SERVER_FILTERS.map((f) => [f.id, f]));

export const filtersRoutes = new Hono<{ Variables: AppVariables }>();

filtersRoutes.use("*", authMiddleware);

filtersRoutes.get("/", (c) => {
  const auth = c.get("auth");
  const rows = db
    .select({ filterId: userFilters.filterId })
    .from(userFilters)
    .where(eq(userFilters.userId, auth.userId))
    .all();

  const installedIds = new Set(rows.map((r) => r.filterId));
  return c.json({
    filters: SERVER_FILTERS.map((filter) => ({
      ...filter,
      installed: filter.isDefault || installedIds.has(filter.id),
    })),
  });
});

filtersRoutes.post("/:id/install", (c) => {
  const auth = c.get("auth");
  const filterId = c.req.param("id").trim();
  const filter = FILTER_MAP.get(filterId);
  if (!filter) {
    return c.json({ error: "Filter not found" }, 404);
  }

  db.insert(userFilters)
    .values({
      userId: auth.userId,
      filterId: filter.id,
      installedAt: Date.now(),
    })
    .onConflictDoNothing()
    .run();

  return c.json({
    installed: true,
    filter: {
      ...filter,
      installed: true,
    },
  });
});

filtersRoutes.delete("/:id/uninstall", (c) => {
  const auth = c.get("auth");
  const filterId = c.req.param("id").trim();
  const filter = FILTER_MAP.get(filterId);
  if (!filter) {
    return c.json({ error: "Filter not found" }, 404);
  }
  if (filter.isDefault) {
    return c.json({ error: "Default filters cannot be uninstalled" }, 400);
  }

  db.delete(userFilters)
    .where(and(eq(userFilters.userId, auth.userId), eq(userFilters.filterId, filter.id)))
    .run();

  return c.json({
    installed: false,
    filterId: filter.id,
  });
});
