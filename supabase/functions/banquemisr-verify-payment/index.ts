// Verifies Hosted Checkout resultIndicator against the stored successIndicator
// (and optionally MPGS order status), then settles the payment_transactions row
// and marks the grocery order / subscription paid when approved.
//
// POST { transaction_id: uuid, result_indicator?: string }

import { createClient } from "npm:@supabase/supabase-js@2";
import {
  CORS,
  mpgsGetJson,
  mpgsOrderUrl,
  ONLINE_CARD_UNAVAILABLE_AR,
  readMpgsConfig,
  reply,
} from "../_shared/banquemisr.ts";

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response(null, { headers: CORS });
  }
  if (request.method !== "POST") return reply({ error: "POST only" }, 405);

  const body = await request.json().catch(() => ({}));
  const transactionId = typeof body?.transaction_id === "string"
    ? body.transaction_id.trim()
    : "";
  const resultIndicator = typeof body?.result_indicator === "string"
    ? body.result_indicator.trim()
    : "";

  if (!transactionId) {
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
  const { data: { user } } = await userClient.auth.getUser();
  if (!user) return reply({ error: "not_signed_in" }, 401);

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  const { data: tx, error: txError } = await admin
    .from("payment_transactions")
    .select(
      "id, user_id, amount, currency, tier, order_id, status, mpgs_success_indicator, mpgs_order_id",
    )
    .eq("id", transactionId)
    .maybeSingle();

  if (txError || !tx) {
    return reply({ error: "transaction_not_found" }, 404);
  }
  if (tx.user_id !== user.id) {
    return reply({ error: "forbidden" }, 403);
  }

  if (tx.status === "success") {
    return reply({
      transaction_id: tx.id,
      status: "success",
      order_id: tx.order_id,
    });
  }

  const config = readMpgsConfig();
  if (!config) {
    return reply({
      error: "method_unavailable",
      message: ONLINE_CARD_UNAVAILABLE_AR,
      status: "failed",
    }, 503);
  }

  const storedIndicator = (tx.mpgs_success_indicator ?? "").toString();
  let indicatorMatch = false;
  if (resultIndicator && storedIndicator) {
    indicatorMatch = resultIndicator === storedIndicator;
  }

  let gatewayPaid = false;
  const mpgsOrderId = (tx.mpgs_order_id ?? tx.id).toString();
  try {
    const order = await mpgsGetJson(mpgsOrderUrl(config, mpgsOrderId), config);
    const status = String(order.status ?? "").toUpperCase();
    const result = String(order.result ?? "").toUpperCase();
    gatewayPaid = status === "CAPTURED" ||
      status === "SUCCESS" ||
      result === "SUCCESS";
    // Some responses nest transaction results under order / transaction.
    const nested = order.transaction as Record<string, unknown> | undefined;
    if (!gatewayPaid && nested) {
      const nestedResult = String(nested.result ?? "").toUpperCase();
      gatewayPaid = nestedResult === "SUCCESS";
    }
  } catch (error) {
    console.error(`MPGS order inquiry for ${mpgsOrderId} failed`, error);
    // Fall back to indicator match alone when inquiry is unavailable.
  }

  const paid = indicatorMatch || gatewayPaid;
  if (!paid) {
    if (resultIndicator && storedIndicator && !indicatorMatch) {
      await admin
        .from("payment_transactions")
        .update({
          status: "failed",
          updated_at: new Date().toISOString(),
        })
        .eq("id", tx.id);
      return reply({
        transaction_id: tx.id,
        status: "failed",
        order_id: tx.order_id,
      });
    }
    return reply({
      transaction_id: tx.id,
      status: "pending",
      order_id: tx.order_id,
    });
  }

  const { data: settled, error: settleError } = await admin.rpc(
    "settle_online_card_payment",
    {
      p_transaction_id: tx.id,
      p_gateway_txn_id: resultIndicator || mpgsOrderId,
    },
  );

  if (settleError) {
    console.error("settle_online_card_payment failed", settleError);
    // Fallback: mark paid directly when RPC is not yet migrated.
    await admin
      .from("payment_transactions")
      .update({
        status: "success",
        paid_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
      })
      .eq("id", tx.id);

    if (tx.order_id) {
      await admin
        .from("orders")
        .update({
          payment_status: "paid",
          payment_method: "visa",
          status: "preparing",
          updated_at: new Date().toISOString(),
        })
        .eq("id", tx.order_id)
        .in("status", ["pending", "processing", "new", "preparing"]);
    }

    if (tx.tier === "vip" || tx.tier === "prime") {
      const plan = tx.tier === "vip" ? "pro" : "prime";
      const { data: profile } = await admin
        .from("profiles")
        .select("subscription_plan, subscription_expiry")
        .eq("id", tx.user_id)
        .maybeSingle();
      let expiry = new Date();
      expiry.setDate(expiry.getDate() + 30);
      if (
        profile?.subscription_plan === plan &&
        profile?.subscription_expiry
      ) {
        const current = new Date(profile.subscription_expiry);
        if (current > new Date()) {
          expiry = new Date(current);
          expiry.setDate(expiry.getDate() + 30);
        }
      }
      await admin.from("profiles").upsert({
        id: tx.user_id,
        subscription_plan: plan,
        subscription_expiry: expiry.toISOString(),
      });
    }

    return reply({
      transaction_id: tx.id,
      status: "success",
      order_id: tx.order_id,
      settled: "fallback",
    });
  }

  return reply({
    transaction_id: tx.id,
    status: (settled as { status?: string })?.status ?? "success",
    order_id: tx.order_id,
  });
});
