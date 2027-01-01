import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-telegram-bot-api-secret-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "POST required" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return reply({ error: "Server configuration is incomplete" }, 500);

  const db = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });

  let input: Record<string, unknown>;
  try { input = await req.json(); } catch { return reply({ error: "Invalid JSON body" }, 400); }

  // Telegram webhook callbacks are accepted only from the configured bot webhook secret and admin account.
  if (input.callback_query) {
    const webhookSecret = Deno.env.get("TELEGRAM_WEBHOOK_SECRET");
    const adminUserId = Deno.env.get("TELEGRAM_ADMIN_USER_ID");
    if (!webhookSecret || req.headers.get("x-telegram-bot-api-secret-token") !== webhookSecret) {
      return reply({ error: "Unauthorized Telegram webhook" }, 401);
    }
    const callback = input.callback_query as {
      id?: string; data?: string; from?: { id?: number };
      message?: { chat?: { id?: number }; message_id?: number };
    };
    if (!adminUserId || String(callback.from?.id ?? "") !== adminUserId) return reply({ error: "Admin only" }, 403);
    const match = /^wallet:([0-9a-f-]{36}):(approve|reject|paid)$/.exec(callback.data ?? "");
    if (!match) return reply({ error: "Invalid wallet action" }, 400);
    const [, requestId, action] = match;
    const { data, error } = await db.rpc("miniapp_wallet_admin_action", { p_request: requestId, p_action: action });
    const token = Deno.env.get("TELEGRAM_BOT_TOKEN");
    if (callback.id && token) {
      await fetch(`https://api.telegram.org/bot${token}/answerCallbackQuery`, {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ callback_query_id: callback.id, text: error ? error.message : "Request updated" }),
      });
    }
    if (error) return reply({ error: error.message }, 400);
    if (token && callback.message?.chat?.id && callback.message.message_id) {
      const status = action === "approve" ? "APPROVED" : action === "paid" ? "MARKED PAID" : "REJECTED";
      await fetch(`https://api.telegram.org/bot${token}/editMessageReplyMarkup`, {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chat_id: callback.message.chat.id, message_id: callback.message.message_id, reply_markup: { inline_keyboard: [] } }),
      });
      await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chat_id: callback.message.chat.id, text: `Wallet request ${requestId}: ${status}. Balance updated securely.` }),
      });
    }
    return reply({ ok: true });
  }

  const authorization = req.headers.get("Authorization") ?? "";
  if (!authorization.startsWith("Bearer ")) return reply({ error: "Please log in first" }, 401);
  const authClient = createClient(url, anon, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: auth, error: authError } = await authClient.auth.getUser();
  if (authError || !auth.user) return reply({ error: "Your session is invalid. Please log in again." }, 401);

  const action = String(input.action ?? "");
  if (!action) return reply({ success: true, message: "Bingo server authenticated", user_id: auth.user.id });

  const adminUserId = Deno.env.get("ETHIBINGO_ADMIN_USER_ID");
  if (action === "admin_status") {
    return reply({ success: true, is_admin: !!adminUserId && auth.user.id === adminUserId });
  }
  if (action === "admin_gift") {
    if (!adminUserId || auth.user.id !== adminUserId) return reply({ error: "Admin access only" }, 403);
    const playerKey = String(input.player ?? "").trim();
    const amount = Number(input.amount);
    const note = String(input.note ?? "Admin gift").trim();
    if (!playerKey || !Number.isFinite(amount) || amount <= 0 || amount > 100000) {
      return reply({ error: "Enter a valid player ID or phone number and gift amount." }, 400);
    }
    let profileQuery = db.from("miniapp_player_profiles").select("user_id,player_number,phone");
    profileQuery = /^\d+$/.test(playerKey)
      ? profileQuery.eq("player_number", Number(playerKey))
      : profileQuery.eq("phone", playerKey);
    const { data: target, error: lookupError } = await profileQuery.maybeSingle();
    if (lookupError || !target) return reply({ error: "Player account not found." }, 404);
    const { data: gift, error: giftError } = await db.rpc("miniapp_admin_gift", {
      p_user: target.user_id, p_amount: amount, p_note: note,
    });
    if (giftError) return reply({ error: giftError.message }, 400);
    return reply({ success: true, player_number: target.player_number, balance: gift.balance });
  }

  if (action === "wallet_submit") {
    const token = Deno.env.get("TELEGRAM_BOT_TOKEN");
    const adminChatId = Deno.env.get("TELEGRAM_ADMIN_CHAT_ID");
    if (!token || !adminChatId) return reply({ error: "Admin Telegram notifications are not configured yet." }, 503);
    const type = String(input.request_type ?? "");
    const method = String(input.payment_method ?? "");
    const amount = Number(input.amount);
    const reference = String(input.reference_or_account ?? "").trim();
    const { data, error } = await db.rpc("miniapp_wallet_submit", {
      p_user: auth.user.id, p_type: type, p_method: method, p_amount: amount, p_reference: reference,
    });
    if (error) return reply({ error: error.message }, 400);

    const { data: profile } = await db.from("miniapp_player_profiles")
      .select("player_number,phone").eq("user_id", auth.user.id).maybeSingle();
    const label = type === "deposit" ? "DEPOSIT REQUEST" : "WITHDRAWAL REQUEST";
    const actionButtons = type === "deposit"
      ? [[{ text: "Approve deposit", callback_data: `wallet:${data.id}:approve` }, { text: "Reject", callback_data: `wallet:${data.id}:reject` }]]
      : [[{ text: "Mark as paid", callback_data: `wallet:${data.id}:paid` }, { text: "Reject / refund", callback_data: `wallet:${data.id}:reject` }]];
    const message = [
      `ETHI-BINGO ${label}`, `Request: ${data.id}`,
      `Player ID: ${profile?.player_number ?? "unknown"}`,
      `Phone: ${profile?.phone ?? "not available"}`,
      `Amount: ETB ${amount.toFixed(2)}`, `Method: ${method}`,
      `${type === "deposit" ? "Transaction reference" : "Payout account"}: ${reference}`,
      type === "withdraw" ? "The amount is reserved from the player's available balance." : "Verify the payment in your payment provider before approving.",
    ].join("\n");
    const sent = await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ chat_id: adminChatId, text: message, reply_markup: { inline_keyboard: actionButtons } }),
    });
    if (!sent.ok) {
      await db.rpc("miniapp_wallet_admin_action", { p_request: data.id, p_action: "reject" });
      return reply({ error: "Telegram could not receive the request. No balance was credited; try again later." }, 502);
    }
    return reply({ success: true, request_id: data.id, status: "pending" });
  }

  const room = Number(input.room_id);
  if (!Number.isInteger(room) || room < 1 || room > 8) return reply({ error: "Choose a room from 1 to 8" }, 400);
  let result;
  try {
    switch (action) {
      case "state": result = await db.rpc("miniapp_bingo_state", { p_room: room }); break;
      case "join": {
        const current = await db.rpc("miniapp_bingo_state", { p_room: room });
        if (current.error) return reply({ error: current.error.message }, 400);
        if (current.data?.status === "running") {
          return reply({ success: true, spectator: true, state: current.data });
        }
        result = await db.rpc("miniapp_bingo_join", { p_room: room, p_user: auth.user.id });
        break;
      }
      case "choose":
        if (!Array.isArray(input.cards) || input.cards.length > 10) return reply({ error: "Choose up to 10 cards" }, 400);
        result = await db.rpc("miniapp_bingo_choose", { p_room: room, p_user: auth.user.id, p_cards: input.cards });
        break;
      case "enter":
        result = await db.rpc("miniapp_bingo_enter", { p_room: room, p_user: auth.user.id });
        break;
      case "tick": result = await db.rpc("miniapp_bingo_tick", { p_room: room }); break;
      case "claim":
        if (!Number.isInteger(input.card_number)) return reply({ error: "A valid card number is required" }, 400);
        result = await db.rpc("miniapp_bingo_claim_and_pay", { p_room: room, p_user: auth.user.id, p_card_number: input.card_number });
        break;
      default: return reply({ error: "Unknown action" }, 400);
    }
    if (result.error) return reply({ error: result.error.message }, 400);
    // The database may discover that a waiting room has already started while
    // processing join. Preserve the spectator flag at the API response level.
    if (action === "join" && result.data?.spectator) {
      return reply({ success: true, spectator: true, state: result.data });
    }
    return reply({ success: true, state: result.data });
  } catch (error) {
    return reply({ error: error instanceof Error ? error.message : "Server error" }, 500);
  }
});

function reply(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}
