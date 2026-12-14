// MPGS helpers for online card checkout (Hosted Checkout).
// Credentials stay in Edge Function secrets — never shipped to the client.

export type Tier = "vip" | "prime";

export const PLAN_PRICES: Record<Tier, number> = {
  vip: 180,
  prime: 90,
};

export const PLAN_NAMES: Record<Tier, string> = {
  vip: "Safeer Pro (VIP) - 30 days",
  prime: "Safeer Prime - 30 days",
};

export const isTier = (value: unknown): value is Tier =>
  value === "vip" || value === "prime";

/** Neutral Arabic copy — never names the acquiring bank. */
export const ONLINE_CARD_UNAVAILABLE_AR =
  "الدفع بالفيزا أونلاين غير متاح حالياً — يرجى اختيار الدفع عند الاستلام أو إنستا باي";

export const json = (body: unknown, status = 200, headers: HeadersInit = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
  });

export const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export const reply = (body: unknown, status = 200) => json(body, status, CORS);

export type MpgsConfig = {
  merchantId: string;
  apiPassword: string;
  gatewayUrl: string;
  apiVersion: string;
};

export function readMpgsConfig(): MpgsConfig | null {
  const merchantId = (Deno.env.get("BANQUEMISR_MERCHANT_ID") ?? "").trim();
  const apiPassword = (Deno.env.get("BANQUEMISR_API_PASSWORD") ?? "").trim();
  if (!merchantId || !apiPassword) return null;
  const gatewayUrl = (
    Deno.env.get("BANQUEMISR_GATEWAY_URL") ??
      "https://banquemisr.gateway.mastercard.com"
  ).replace(/\/+$/, "");
  const apiVersion = (Deno.env.get("BANQUEMISR_API_VERSION") ?? "72").trim() ||
    "72";
  return { merchantId, apiPassword, gatewayUrl, apiVersion };
}

export function mpgsBasicAuth(config: MpgsConfig): string {
  const token = btoa(`merchant.${config.merchantId}:${config.apiPassword}`);
  return `Basic ${token}`;
}

export function mpgsSessionUrl(config: MpgsConfig): string {
  return `${config.gatewayUrl}/api/rest/version/${config.apiVersion}/merchant/${config.merchantId}/session`;
}

export function mpgsOrderUrl(config: MpgsConfig, orderId: string): string {
  return `${config.gatewayUrl}/api/rest/version/${config.apiVersion}/merchant/${config.merchantId}/order/${encodeURIComponent(orderId)}`;
}

export function checkoutJsUrl(config: MpgsConfig): string {
  return `${config.gatewayUrl}/static/checkout/checkout.min.js`;
}

export class MpgsError extends Error {
  constructor(
    readonly step: string,
    readonly status: number,
    readonly body: string,
  ) {
    super(`MPGS ${step} answered ${status}: ${body}`);
    this.name = "MpgsError";
  }
}

export async function mpgsPostJson(
  url: string,
  config: MpgsConfig,
  body: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  let response: Response;
  try {
    response = await fetch(url, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: mpgsBasicAuth(config),
      },
      body: JSON.stringify(body),
    });
  } catch (error) {
    throw new MpgsError("fetch", 0, `fetch failed: ${String(error)}`);
  }
  const text = await response.text();
  if (!response.ok) throw new MpgsError("http", response.status, text);
  try {
    return JSON.parse(text) as Record<string, unknown>;
  } catch {
    throw new MpgsError("parse", response.status, `not JSON: ${text}`);
  }
}

export async function mpgsGetJson(
  url: string,
  config: MpgsConfig,
): Promise<Record<string, unknown>> {
  let response: Response;
  try {
    response = await fetch(url, {
      method: "GET",
      headers: {
        Authorization: mpgsBasicAuth(config),
      },
    });
  } catch (error) {
    throw new MpgsError("fetch", 0, `fetch failed: ${String(error)}`);
  }
  const text = await response.text();
  if (!response.ok) throw new MpgsError("http", response.status, text);
  try {
    return JSON.parse(text) as Record<string, unknown>;
  } catch {
    throw new MpgsError("parse", response.status, `not JSON: ${text}`);
  }
}

/** Default return URL intercepted by the in-app WebView / deep link. */
export function defaultReturnUrl(transactionId: string): string {
  const base = (Deno.env.get("APP_RETURN_URL") ??
    "https://safeer-market.web.app/payment-result").replace(/\/+$/, "");
  const sep = base.includes("?") ? "&" : "?";
  return `${base}${sep}transaction_id=${encodeURIComponent(transactionId)}`;
}
