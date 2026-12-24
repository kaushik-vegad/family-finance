// Emails someone who has been invited to a Family Workspace.
//
// Called by the app, right after it creates the invite, as the signed-in
// person. The database decides whether they may (prepare_invite_email): there
// must be an open invite from a workspace they manage, and there are daily
// limits. So this cannot be used to email just anyone, or to send other text.
//
// Secrets (Edge Functions > Secrets):
//   INVITE_SMTP_USER      the Gmail address that sends
//   INVITE_SMTP_PASSWORD  a Google app password, not the account's password
// Port 465: Supabase does not allow 25 and 587.

import { createClient } from "npm:@supabase/supabase-js@2";
import nodemailer from "npm:nodemailer@6";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function publishableKey(req: Request): string | null {
  const several = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
  if (several) {
    try {
      const keys = JSON.parse(several) as Record<string, string>;
      if (keys.default) return keys.default;
    } catch {
      // Use one of the others.
    }
  }
  return req.headers.get("apikey") ?? Deno.env.get("SUPABASE_ANON_KEY") ?? null;
}

/** A name people chose themselves: one line, and never a web address. */
export function safeName(value: unknown, instead: string): string {
  const name = String(value ?? "")
    // deno-lint-ignore no-control-regex
    .replace(/[\u0000-\u001f\u007f\u2028\u2029<>"]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 80);
  if (!name || /:\/\/|www\.|@|[^\s.]\.[\p{L}]{2,}/iu.test(name)) return instead;
  return name;
}

export async function handle(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed." }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const key = publishableKey(req);
  const user = Deno.env.get("INVITE_SMTP_USER");
  // Google shows app passwords in groups of four.
  const password = Deno.env.get("INVITE_SMTP_PASSWORD")?.replace(/\s+/g, "");
  const authorization = req.headers.get("Authorization");
  if (!authorization) return json({ error: "Sign in first." }, 401);
  if (!url || !key || !user || !password) {
    return json({ sent: false, reason: "not_set_up" });
  }

  let householdId = "";
  let email = "";
  try {
    const body = await req.json();
    householdId = String(body.household_id ?? "");
    email = String(body.email ?? "").trim().toLowerCase();
  } catch {
    return json({ error: "Bad request." }, 400);
  }
  if (
    !/^[0-9a-f-]{36}$/i.test(householdId) ||
    !/^[^@\s,;<>"]+@[^@\s,;<>"]+\.[^@\s,;<>"]+$/.test(email)
  ) {
    return json({ error: "Bad request." }, 400);
  }

  // As the person who asked, so the database can check who they are.
  const client = createClient(url, key, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await client.rpc("prepare_invite_email", {
    p_household_id: householdId,
    p_email: email,
  });
  const invite = Array.isArray(data) ? data[0] : null;
  if (error || !invite) {
    console.error("not sent:", error?.code ?? "no invite");
    return json({
      sent: false,
      reason: error?.code === "54000" ? "limit" : "refused",
    });
  }

  const workspace = safeName(invite.household_name, "a Family Workspace");
  const inviter = safeName(invite.invited_by_name, "Someone in your family");
  const link = String(invite.app_link ?? "");
  const lines = [
    `${inviter} invited you to "${workspace}" on Family Finance.`,
    "",
    ...(link.startsWith("https://") ? [`Get the app: ${link}`] : []),
    `Sign in, or sign up, with ${email} and tap Join. You do not need a code.`,
    "",
    "The invite is open for 7 days. If you do not know who sent it, ignore this email.",
  ];

  try {
    const transport = nodemailer.createTransport({
      host: Deno.env.get("INVITE_SMTP_HOST") ?? "smtp.gmail.com",
      port: Number(Deno.env.get("INVITE_SMTP_PORT") ?? "465"),
      secure: true,
      auth: { user, pass: password },
      connectionTimeout: 10000,
      greetingTimeout: 10000,
      socketTimeout: 15000,
    });
    await transport.sendMail({
      from: { name: "Family Finance", address: user },
      to: { name: "", address: email },
      subject: `${inviter} invited you to ${workspace}`,
      text: lines.join("\n"),
    });
    return json({ sent: true });
  } catch (failure) {
    // The code says what is wrong (EAUTH: the app password); no addresses.
    console.error("mail server:", (failure as { code?: string }).code ?? "failed");
    return json({ sent: false, reason: "mail" });
  }
}

if (import.meta.main) Deno.serve(handle);
