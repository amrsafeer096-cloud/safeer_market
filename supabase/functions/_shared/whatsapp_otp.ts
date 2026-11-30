/** Shared helpers for WhatsApp OTP Edge Functions. */

export const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...CORS },
  });

/** Western digits only (strips +, spaces, dashes). */
export function digitsOnly(raw: unknown): string {
  return String(raw ?? "").replace(/\D+/g, "");
}

/**
 * Canonical WhatsApp / OTP key: country+national, no `+`.
 * Egypt: `01012345678` / `+201012345678` → `201012345678`.
 */
export function toWhatsAppDigits(raw: unknown): string {
  let digits = digitsOnly(raw);
  if (!digits) return "";

  // 00CC… → CC…
  if (digits.startsWith("00")) digits = digits.slice(2);

  // Local Egyptian mobile 01[0125]XXXXXXXX → 201…
  if (/^01[0125]\d{8}$/.test(digits)) {
    return `20${digits.slice(1)}`;
  }

  // Already 2010… / 2011… / 2012… / 2015…
  if (/^201[0125]\d{8}$/.test(digits)) {
    return digits;
  }

  // Bare 10-digit Egyptian mobile without leading 0
  if (/^1[0125]\d{8}$/.test(digits)) {
    return `20${digits}`;
  }

  return digits;
}

export function generateOtp6(): string {
  const n = crypto.getRandomValues(new Uint32Array(1))[0]! % 1_000_000;
  return n.toString().padStart(6, "0");
}

export const OTP_TTL_MINUTES = 15;
export const RESEND_COOLDOWN_SECONDS = 60;
export const MAX_ATTEMPTS = 5;
export const TEMPLATE_NAME = "safeer_otp";
export const TEMPLATE_LANG = "ar";
