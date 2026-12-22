import { and, eq } from "drizzle-orm";
import { Hono } from "hono";
import { db } from "../../db/client";
import { userFilters } from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";

export interface FilterDefinition {
  id: string;
  name: string;
  category: "mono" | "film" | "editorial" | "cinema";
  description: string;
  isDefault: boolean;
  matrix: number[];
}

export const SERVER_FILTERS: readonly FilterDefinition[] = [
  {
    id: "noir_mono",
    name: "Noir",
    category: "mono",
    description: "Deep-contrast monochrome with crisp shadow rolloff.",
    isDefault: true,
    matrix: [
      0.34, 0.59, 0.11, 0, -18,
      0.34, 0.59, 0.11, 0, -18,
      0.34, 0.59, 0.11, 0, -18,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "silver_gelatin",
    name: "Silver",
    category: "mono",
    description: "Balanced darkroom B&W print with luminous midtones.",
    isDefault: true,
    matrix: [
      0.31, 0.60, 0.09, 0, 6,
      0.30, 0.59, 0.09, 0, 5,
      0.29, 0.58, 0.10, 0, 3,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "warm_film",
    name: "Warm 400",
    category: "film",
    description: "Subtle tungsten warmth inspired by consumer 400 ISO stock.",
    isDefault: true,
    matrix: [
      1.06, 0.03, 0.0, 0, 6,
      0.01, 1.02, 0.01, 0, 2,
      0.0, 0.02, 0.91, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "cinestill_tungsten",
    name: "Tungsten",
    category: "cinema",
    description: "Cool shadow bias with subtle halation-ready highlights.",
    isDefault: false,
    matrix: [
      0.96, 0.02, 0.04, 0, -4,
      0.01, 1.02, 0.05, 0, -2,
      0.03, 0.06, 1.12, 0, 10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "velvia_vivid",
    name: "Velvia",
    category: "film",
    description: "Rich slide-film saturation with punchy contrast.",
    isDefault: false,
    matrix: [
      1.24, -0.10, -0.04, 0, -8,
      -0.06, 1.22, -0.06, 0, -6,
      -0.05, -0.08, 1.25, 0, -6,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "matte_editorial",
    name: "Matte",
    category: "editorial",
    description: "Lifted blacks and restrained saturation for clean portraits.",
    isDefault: false,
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
    category: "editorial",
    description: "Crisp steel-blue daylight grade with desaturated greens.",
    isDefault: false,
    matrix: [
      0.92, 0.04, 0.02, 0, -4,
      0.02, 0.96, 0.04, 0, 0,
      0.03, 0.08, 1.06, 0, 8,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "golden_hour",
    name: "Golden",
    category: "film",
    description: "Soft amber highlights tuned for late-afternoon light.",
    isDefault: false,
    matrix: [
      1.14, 0.06, -0.02, 0, 10,
      0.04, 1.04, -0.02, 0, 4,
      -0.02, 0.0, 0.82, 0, -10,
      0, 0, 0, 1, 0,
    ],
  },
  {
    id: "infrared_bw",
    name: "Infrared",
    category: "mono",
    description: "Red-channel weighted monochrome darkening skies and foliage.",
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
    category: "editorial",
    description: "Airy elevated exposure with crisp neutral whites.",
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
    category: "cinema",
    description: "Warm teal-shadow / amber-highlight cinema balance.",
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
    category: "cinema",
    description: "Muted forest greens and cool charcoal shadows.",
    isDefault: false,
    matrix: [
      0.88, 0.04, 0.0, 0, -6,
      0.02, 1.08, 0.04, 0, -2,
      0.0, 0.06, 0.98, 0, -4,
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
