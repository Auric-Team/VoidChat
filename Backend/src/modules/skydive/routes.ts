import { Hono } from "hono";
import { type AppVariables, authMiddleware } from "../../middleware/auth";
import type { SkydiveRelayManager } from "./relay";

export function createSkydiveRoutes(relay: SkydiveRelayManager) {
  const routes = new Hono<{ Variables: AppVariables }>();

  routes.use("*", authMiddleware);

  routes.get("/info", (c) => {
    const { userId } = c.get("auth");
    return c.json(relay.getInfo(userId));
  });

  return routes;
}
