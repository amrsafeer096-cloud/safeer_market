// Creates an MPGS Hosted Checkout session for a grocery order or subscription.
//
// POST { order_id: uuid }  OR  { tier: "vip" | "prime" }
// Replies { transaction_id, session_id, checkout_js_url, gateway_url, amount, currency }
//
// Secrets: BANQUEMISR_MERCHANT_ID, BANQUEMISR_API_PASSWORD,
//          BANQUEMISR_GATEWAY_URL (optional), BANQUEMISR_API_VERSION (optional),
//          APP_RETURN_URL (optional).

import { createClient } from "npm:@supabase/supabase-js@2";
import {
  checkoutJsUrl,
  defaultReturnUrl,
  isTier,
  mpgsPostJson,
  mpgsSessionUrl,
  ONLINE_CARD_UNAVAILABLE_AR,
  PLAN_NAMES,
  PLAN_PRICES,
  readMpgsConfig,
  reply,
  CORS,
} from "../_shared/banquemisr.ts";

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response(null, { headers: CORS });
  }
  if (request.method !== "POST") return reply({ error: "POST only" }, 405);

  const config = readMpgsConfig();
  if (!config) {
    return reply({
      error: "method_unavailable",
      message: ONLINE_CARD_UNAVAILABLE_AR,
    }, 503);
  }

  const body = await request.json().catch(() => ({}));
  const orderId = typeof body?.order_id === "string" ? body.order_id : null;
  const tier = body?.tier;
  const isGrocery = orderId != null;

  if (!isGrocery && !isTier(tier)) {
    return reply({ error: "invalid_payload" }, 400);
  }
  if (isGrocery && tier != null) {
    return reply({ error: "invalid_payload" }, 400);
  }

  const userClient = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_ANON_KEY")!,
    {
      global: {
        headers: { Authorization: request.headers.get("Authorization") ?? "" },
      },
    },
  );
  const { data: { user }, error: authError } = await userClient.auth.getUser();
  if (!user) {
    return reply({
      error: "not_signed_in",
      details: authError?.message ?? "No user",
    }, 401);
  }

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  let amount: number;
  let itemName: string;
  let groceryOrderId: string | null = null;

  if (isGrocery) {
    const { data: order, error: orderError } = await admin
      .from("orders")
      .select("id, user_id, total_amount, payment_status")
      .eq("id", orderId)
      .maybeSingle();
    if (orderError || !order) {
      return reply({ error: "order_not_found" }, 404);
    }
    if (order.user_id !== user.id) {
      return reply({ error: "forbidden" }, 403);
    }
    const total = Number(order.total_amount);
    if (!Number.isFinite(total) || total <= 0) {
      return reply({ error: "invalid_order_amount" }, 400);
    }
    amount = Math.round(total * 100) / 100;
    itemName = `Safeer Market Order ${String(order.id).slice(0, 8)}`;
    groceryOrderId = order.id;
    await admin
      .from("orders")
      .update({
        payment_status: "pending",
        payment_method: "visa",
        updated_at: new Date().toISOString(),
      })
      .eq("id", groceryOrderId);
  } else {
    amount = PLAN_PRICES[tier];
    itemName = PLAN_NAMES[tier];
  }

  const { data: transaction, error: insertError } = await admin
    .from("payment_transactions")
    .insert({
      user_id: user.id,
      amount,
      currency: "EGP",
      tier: isGrocery ? null : tier,
      order_id: groceryOrderId,
      status: "pending",
      payment_method: "card",
    })
    .select("id")
    .single();

  if (insertError || !transaction) {
    console.error("payment_transactions insert failed", insertError);
    return reply({
      error: "server_error",
      message: ONLINE_CARD_UNAVAILABLE_AR,
    }, 500);
  }

  const markFailed = () =>
    admin
      .from("payment_transactions")
      .update({ status: "failed", updated_at: new Date().toISOString() })
      .eq("id", transaction.id);

  // MPGS order.id must be unique per attempt — use the payment row id.
  const mpgsOrderId = String(transaction.id);

  try {
    const session = await mpgsPostJson(mpgsSessionUrl(config), config, {
      apiOperation: "INITIATE_CHECKOUT",
      interaction: {
        operation: "PURCHASE",
        merchant: { name: "Safeer Market" },
        returnUrl: defaultReturnUrl(mpgsOrderId),
      },
      order: {
        id: mpgsOrderId,
        amount: amount.toFixed(2),
        currency: "EGP",
        description: itemName,
      },
    });

    const sessionObj = session.session as Record<string, unknown> | undefined;
    const sessionId = sessionObj?.id?.toString() ??
      session["session.id"]?.toString();
    const successIndicator = session.successIndicator?.toString();

    if (!sessionId || !successIndicator) {
      console.error("MPGS session missing fields", session);
      await markFailed();
      return reply({
        error: "gateway_error",
        message: ONLINE_CARD_UNAVAILABLE_AR,
      }, 502);
    }

    await admin
      .from("payment_transactions")
      .update({
        mpgs_session_id: sessionId,
        mpgs_success_indicator: successIndicator,
        mpgs_order_id: mpgsOrderId,
        updated_at: new Date().toISOString(),
      })
      .eq("id", transaction.id);

    return reply({
      transaction_id: transaction.id,
      session_id: sessionId,
      checkout_js_url: checkoutJsUrl(config),
      gateway_url: config.gatewayUrl,
      amount,
      currency: "EGP",
      order_id: groceryOrderId,
    });
  } catch (error) {
    console.error(`MPGS create-session for ${transaction.id} failed`, error);
    await markFailed();
    return reply({
      error: "gateway_error",
      message: ONLINE_CARD_UNAVAILABLE_AR,
    }, 502);
  }
});
