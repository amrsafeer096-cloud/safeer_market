// Verifies a WhatsApp OTP and marks the phone as verified.
//
// POST { phone, code, user_id? }
// On success: phone_otps.verified=true, upsert verified_phones,
//             profiles.phone_verified=true when user_id is known.

import { createClient } from "npm:@supabase/supabase-js@2";
import {
  CORS,
  MAX_ATTEMPTS,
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
  const code = String(body?.code ?? "").replace(/\D+/g, "");
  const userId = typeof body?.user_id === "string" && body.user_id
    ? body.user_id
    : user.id;

  if (!phone || phone.length < 10) {
    return json({ error: "invalid_phone" }, 400);
  }
  if (!/^\d{6}$/.test(code)) {
    return json({ error: "invalid_code" }, 400);
  }

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  const nowIso = new Date().toISOString();
  const { data: row, error: fetchError } = await admin
    .from("phone_otps")
    .select("id, otp_code, expires_at, attempts, verified")
    .eq("phone", phone)
    .eq("verified", false)
    .gt("expires_at", nowIso)
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();

  if (fetchError) {
    return json({ error: "db_error", details: fetchError.message }, 500);
  }
  if (!row) {
    return json({
      error: "otp_not_found",
      details: "لا يوجد كود صالح — اطلب كوداً جديداً",
    }, 404);
  }

  const attempts = Number(row.attempts ?? 0);
  if (attempts >= MAX_ATTEMPTS) {
    return json({
      error: "too_many_attempts",
      details: "تم تجاوز عدد المحاولات — اطلب كوداً جديداً",
    }, 429);
  }

  if (String(row.otp_code) !== code) {
    const nextAttempts = attempts + 1;
    await admin
      .from("phone_otps")
      .update({ attempts: nextAttempts })
      .eq("id", row.id);
    return json({
      error: "wrong_code",
      attempts_left: Math.max(0, MAX_ATTEMPTS - nextAttempts),
      details: "كود غير صحيح",
    }, 400);
  }

  const { error: markError } = await admin
    .from("phone_otps")
    .update({ verified: true, attempts: attempts + 1 })
    .eq("id", row.id);
  if (markError) {
    return json({ error: "db_error", details: markError.message }, 500);
  }

  const verifiedAt = new Date().toISOString();
  const { error: upsertError } = await admin.from("verified_phones").upsert(
    {
      phone,
      user_id: userId,
      verified_at: verifiedAt,
    },
    { onConflict: "phone" },
  );
  if (upsertError) {
    return json({ error: "db_error", details: upsertError.message }, 500);
  }

  // Best-effort profile flag (column may be missing on older schemas).
  const { error: profileError } = await admin
    .from("profiles")
    .update({ phone_verified: true })
    .eq("id", userId);
  if (profileError) {
    console.warn("profiles.phone_verified update skipped", profileError.message);
  }

  return json({
    ok: true,
    phone,
    verified_at: verifiedAt,
  });
});
