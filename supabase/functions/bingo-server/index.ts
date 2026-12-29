import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "POST required" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return reply({ error: "Server configuration is incomplete" }, 500);

  const authorization = req.headers.get("Authorization") ?? "";
  if (!authorization.startsWith("Bearer ")) return reply({ error: "Please log in first" }, 401);

  const authClient = createClient(url, anon, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: auth, error: authError } = await authClient.auth.getUser();
  if (authError || !auth.user) return reply({ error: "Your session is invalid. Please log in again." }, 401);

  let input: { action?: string; room_id?: number; cards?: unknown; card_number?: number };
  try { input = await req.json(); } catch { return reply({ error: "Invalid JSON body" }, 400); }
  // The existing app performs an authenticated connection check with an empty body.
  if (!input.action) return reply({ success: true, message: "Bingo server authenticated", user_id: auth.user.id });

  const room = Number(input.room_id);
  if (!Number.isInteger(room) || room < 1 || room > 8) return reply({ error: "Choose a room from 1 to 8" }, 400);

  const db = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  let result;
  try {
    switch (input.action) {
      case "state":
        result = await db.rpc("miniapp_bingo_state", { p_room: room });
        break;
      case "join":
        result = await db.rpc("miniapp_bingo_join", { p_room: room, p_user: auth.user.id });
        break;
      case "choose":
        if (!Array.isArray(input.cards) || input.cards.length < 1 || input.cards.length > 10) {
          return reply({ error: "Choose between 1 and 10 cards" }, 400);
        }
        result = await db.rpc("miniapp_bingo_choose", {
          p_room: room, p_user: auth.user.id, p_cards: input.cards,
        });
        break;
      case "tick":
        result = await db.rpc("miniapp_bingo_tick", { p_room: room });
        break;
      case "claim":
        if (!Number.isInteger(input.card_number)) return reply({ error: "A valid card number is required" }, 400);
        result = await db.rpc("miniapp_bingo_claim", {
          p_room: room, p_user: auth.user.id, p_card_number: input.card_number,
        });
        break;
      default:
        return reply({ error: "Unknown action" }, 400);
    }
    if (result.error) return reply({ error: result.error.message }, 400);
    return reply({ success: true, state: result.data });
  } catch (error) {
    return reply({ error: error instanceof Error ? error.message : "Server error" }, 500);
  }
});

function reply(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status, headers: { ...cors, "Content-Type": "application/json" },
  });
}
