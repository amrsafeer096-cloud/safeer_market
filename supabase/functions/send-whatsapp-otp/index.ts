// Sends a 6-digit WhatsApp OTP via Meta Cloud API (template safeer_otp / COPY_CODE).
//
// POST { phone: "010…" | "+2010…" | "2010…" }
// Secrets: WHATSAPP_PHONE_NUMBER_ID, WHATSAPP_ACCESS_TOKEN
//          (+ auto SUPABASE_URL / SUPABASE_ANON_KEY / SUPABASE_SERVICE_ROLE_KEY)

import { createClient } from "npm:@supabase/supabase-js@2";
import {
  CORS,
  MAX_ATTEMPTS,
  OTP_TTL_MINUTES,
  RESEND_COOLDOWN_SECONDS,
  TEMPLATE_LANG,
  TEMPLATE_NAME,
  generateOtp6,
  json,
  toWhatsAppDigits,
} from "../_shared/whatsapp_otp.ts";

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response(null, { headers: CORS });
  }
  if (request.method !== "POST") {
    return json({ error: "POST only" }, 405);
  }

  const phoneId = Deno.env.get("WHATSAPP_PHONE_NUMBER_ID");
  const accessToken = Deno.env.get("WHATSAPP_ACCESS_TOKEN");
  if (!phoneId || !accessToken) {
    return json({
      error: "whatsapp_not_configured",
      details: "Missing WHATSAPP_PHONE_NUMBER_ID or WHATSAPP_ACCESS_TOKEN",
    }, 503);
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
    return json({
      error: "not_signed_in",
      details: authError?.message ?? "No Authorization header",
    }, 401);
  }

  const body = await request.json().catch(() => ({}));
  const phone = toWhatsAppDigits(body?.phone);
  if (!phone || phone.length < 10 || phone.length > 15) {
    return json({ error: "invalid_phone" }, 400);
  }

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  // Rate limit: one send per phone every RESEND_COOLDOWN_SECONDS.
  const since = new Date(Date.now() - RESEND_COOLDOWN_SECONDS * 1000)
    .toISOString();
  const { data: recent, error: recentError } = await admin
    .from("phone_otps")
    .select("id, created_at")
    .eq("phone", phone)
    .gte("created_at", since)
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();

  if (recentError) {
    return json({
      error: "db_error",
      details: recentError.message,
    }, 500);
  }
  if (recent?.created_at) {
    const elapsedMs = Date.now() - new Date(recent.created_at).getTime();
    const waitSec = Math.max(
      1,
      Math.ceil((RESEND_COOLDOWN_SECONDS * 1000 - elapsedMs) / 1000),
    );
    return json({
      error: "rate_limited",
      retry_after_seconds: waitSec,
      details: `انتظر ${waitSec} ثانية قبل إعادة الإرسال`,
    }, 429);
  }

  const otp = generateOtp6();
  const expiresAt = new Date(Date.now() + OTP_TTL_MINUTES * 60 * 1000)
    .toISOString();

  const { error: insertError } = await admin.from("phone_otps").insert({
    phone,
    otp_code: otp,
    expires_at: expiresAt,
    attempts: 0,
    verified: false,
  });
  if (insertError) {
    return json({
      error: "db_error",
      details: insertError.message,
    }, 500);
  }

  // Meta COPY_CODE auth templates: same OTP in body + url button param.
  const waPayload = {
    messaging_product: "whatsapp",
    recipient_type: "individual",
    to: phone,
    type: "template",
    template: {
      name: TEMPLATE_NAME,
      language: { code: TEMPLATE_LANG },
      components: [
        {
          type: "body",
          parameters: [{ type: "text", text: otp }],
        },
        {
          type: "button",
          sub_type: "url",
          index: "0",
          parameters: [{ type: "text", text: otp }],
        },
      ],
    },
  };

  const waRes = await fetch(
    `https://graph.facebook.com/v21.0/${phoneId}/messages`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${accessToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(waPayload),
    },
  );
  const waText = await waRes.text();
  let waJson: Record<string, unknown> = {};
  try {
    waJson = JSON.parse(waText) as Record<string, unknown>;
  } catch {
    /* keep raw */
  }

  if (!waRes.ok) {
    console.error("WhatsApp send failed", waRes.status, waText);
    // Drop the unused OTP so a transient WA failure doesn't burn the cooldown.
    await admin
      .from("phone_otps")
      .delete()
      .eq("phone", phone)
      .eq("otp_code", otp);
    return json({
      error: "whatsapp_send_failed",
      details: (waJson as { error?: { message?: string } })?.error?.message ??
        waText.slice(0, 400),
      status: waRes.status,
    }, 502);
  }

  return json({
    ok: true,
    phone,
    expires_in_seconds: OTP_TTL_MINUTES * 60,
    resend_after_seconds: RESEND_COOLDOWN_SECONDS,
    // Never echo otp_code to the client.
    max_attempts: MAX_ATTEMPTS,
  });
});
