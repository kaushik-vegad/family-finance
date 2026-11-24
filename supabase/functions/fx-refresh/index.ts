import { createClient } from "npm:@supabase/supabase-js@2";

const SUPPORTED_CURRENCIES = [
  "INR", "USD", "EUR", "GBP",
  "AED", "CAD", "AUD", "SGD",
];

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

type ProviderRate = {
  date: string;
  base: string;
  quote: string;
  rate: number;
};

function getKey(
  pluralName: string,
  singularName: string,
  legacyName: string,
): string | null {
  const plural = Deno.env.get(pluralName);

  if (plural) {
    try {
      const keys = JSON.parse(plural) as Record<string, string>;
      if (keys.default) return keys.default;
    } catch {
      // Try the other supported environment variables.
    }
  }

  return Deno.env.get(singularName) ??
    Deno.env.get(legacyName) ??
    null;
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
    },
  });
}

function isValidDate(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;

  const date = new Date(`${value}T00:00:00.000Z`);

  return !Number.isNaN(date.getTime()) &&
    date.toISOString().slice(0, 10) === value;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed." }, 405);
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const publishableKey = getKey(
      "SUPABASE_PUBLISHABLE_KEYS",
      "SUPABASE_PUBLISHABLE_KEY",
      "SUPABASE_ANON_KEY",
    );
    const secretKey = getKey(
      "SUPABASE_SECRET_KEYS",
      "SUPABASE_SECRET_KEY",
      "SUPABASE_SERVICE_ROLE_KEY",
    );

    if (!supabaseUrl || !publishableKey || !secretKey) {
      console.error("Supabase function environment is incomplete.");
      return jsonResponse({
        error: "Server configuration is incomplete.",
      }, 500);
    }

    const authorization = req.headers.get("Authorization");

    if (!authorization?.startsWith("Bearer ")) {
      return jsonResponse({ error: "Login required." }, 401);
    }

    // User client: all user-facing reads remain protected by RLS.
    const userClient = createClient(
      supabaseUrl,
      publishableKey,
      {
        global: {
          headers: { Authorization: authorization },
        },
        auth: {
          persistSession: false,
          autoRefreshToken: false,
        },
      },
    );

    const { data: userData, error: userError } =
      await userClient.auth.getUser();

    if (userError || !userData.user) {
      return jsonResponse({ error: "Invalid login session." }, 401);
    }

    const body = await req.json().catch(() => ({})) as {
      householdId?: string;
      rateDate?: string;
      fromDate?: string;
      toDate?: string;
    };

    const householdId = body.householdId;

    if (
      typeof householdId !== "string" ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
        .test(householdId)
    ) {
      return jsonResponse({ error: "Invalid household ID." }, 400);
    }

    // Read household through the signed-in user's RLS permissions.
    const { data: household, error: householdError } =
      await userClient
        .from("households")
        .select("id, base_currency")
        .eq("id", householdId)
        .maybeSingle();

    if (householdError || !household) {
      return jsonResponse({
        error: "Household not found or access denied.",
      }, 403);
    }

    // Only owners and admins can trigger rate updates.
    const { data: membership, error: membershipError } =
      await userClient
        .from("household_members")
        .select("role")
        .eq("household_id", householdId)
        .eq("user_id", userData.user.id)
        .maybeSingle();

    if (
      membershipError ||
      !membership ||
      !["owner", "admin"].includes(membership.role)
    ) {
      return jsonResponse({
        error: "Only household owners and admins can refresh rates.",
      }, 403);
    }

    const baseCurrency = String(household.base_currency).toUpperCase();

    if (!SUPPORTED_CURRENCIES.includes(baseCurrency)) {
      return jsonResponse({
        error: "Household base currency is not supported.",
      }, 400);
    }


    // Support latest rates, one historical date, or a date range.
    const rateDate = body.rateDate ?? null;
    const fromDate = body.fromDate ?? null;
    const toDate = body.toDate ?? null;

    const today = new Date().toISOString().slice(0, 10);

    const hasRange = fromDate !== null || toDate !== null;

    if (rateDate !== null && hasRange) {
      return jsonResponse({
        error: "Use either rateDate or fromDate/toDate, not both.",
      }, 400);
    }

    if (
      rateDate !== null &&
      (
        typeof rateDate !== "string" ||
        !isValidDate(rateDate) ||
        rateDate > today
      )
    ) {
      return jsonResponse({ error: "Invalid rate date." }, 400);
    }

    if (
      hasRange &&
      (
        typeof fromDate !== "string" ||
        typeof toDate !== "string" ||
        !isValidDate(fromDate) ||
        !isValidDate(toDate) ||
        fromDate > toDate ||
        toDate > today
      )
    ) {
      return jsonResponse({
        error: "Invalid historical date range.",
      }, 400);
    }

    if (hasRange && fromDate !== null && toDate !== null) {
      const rangeDays = (
        Date.parse(`${toDate}T00:00:00.000Z`) -
        Date.parse(`${fromDate}T00:00:00.000Z`)
      ) / 86400000;

      if (rangeDays > 365) {
        return jsonResponse({
          error: "Maximum historical range is 366 calendar days.",
        }, 400);
      }
    }

    const quoteCurrencies = SUPPORTED_CURRENCIES.filter(
      (currency) => currency !== baseCurrency,
    );

    const endpoint = new URL(
      "https://api.frankfurter.dev/v2/rates",
    );

    endpoint.searchParams.set("base", baseCurrency);
    endpoint.searchParams.set("quotes", quoteCurrencies.join(","));

    if (rateDate) {
      endpoint.searchParams.set("date", rateDate);
    } else if (fromDate && toDate) {
      endpoint.searchParams.set("from", fromDate);
      endpoint.searchParams.set("to", toDate);
    }

    const providerResponse = await fetch(endpoint, {
      signal: AbortSignal.timeout(30000),
    });

    if (!providerResponse.ok) {
      console.error(
        "Frankfurter provider error:",
        providerResponse.status,
      );

      return jsonResponse({
        error: "Exchange-rate provider could not return rates.",
      }, 502);
    }

    const providerData: unknown = await providerResponse.json();

    if (!Array.isArray(providerData)) {
      return jsonResponse({
        error: "Unexpected exchange-rate response.",
      }, 502);
    }

    type StoredRate = {
      rate_date: string;
      base_currency: string;
      quote_currency: string;
      rate: number;
      provider: string;
    };

    // Include the observation date in the key so historical rates
    // for the same currency are all retained.
    const rates = new Map<string, StoredRate>();

    for (const raw of providerData) {
      const item = raw as ProviderRate;

      if (
        item.base?.toUpperCase() !== baseCurrency ||
        !quoteCurrencies.includes(item.quote?.toUpperCase()) ||
        !isValidDate(item.date) ||
        !Number.isFinite(Number(item.rate)) ||
        Number(item.rate) <= 0
      ) {
        continue;
      }

      if (rateDate && item.date > rateDate) {
        continue;
      }

      if (toDate && item.date > toDate) {
        continue;
      }

      // Frankfurter may include the most recent observation before
      // the range start, useful for weekends and holidays.
      if (fromDate) {
        const earliestAcceptedDate = new Date(
          Date.parse(`${fromDate}T00:00:00.000Z`) -
            14 * 86400000,
        ).toISOString().slice(0, 10);

        if (item.date < earliestAcceptedDate) continue;
      }

      const quoteCurrency = item.quote.toUpperCase();

      const key = `${item.date}:${baseCurrency}:${quoteCurrency}`;

      rates.set(key, {
        rate_date: item.date,
        base_currency: baseCurrency,
        quote_currency: quoteCurrency,
        rate: Number(item.rate),
        provider: "Frankfurter",
      });
    }

    const rateRows = Array.from(rates.values());


    if (rateRows.length === 0) {
      return jsonResponse({
        error: "No valid exchange rates were returned.",
      }, 502);
    }

    // Admin client is used only for the protected rate-cache write.
    const adminClient = createClient(
      supabaseUrl,
      secretKey,
      {
        auth: {
          persistSession: false,
          autoRefreshToken: false,
        },
      },
    );

    // Save in batches to avoid sending an oversized database request.
    for (let index = 0; index < rateRows.length; index += 500) {
      const batch = rateRows.slice(index, index + 500);

      const { error: saveError } = await adminClient
        .from("fx_rates")
        .upsert(batch, {
          onConflict: "rate_date,base_currency,quote_currency",
        });

      if (saveError) {
        console.error("FX database write failed:", saveError.message);

        return jsonResponse({
          error: "Could not save all exchange rates.",
        }, 500);
      }
    }

        return jsonResponse({
      success: true,
      householdId,
      baseCurrency,
      requestedDate: rateDate,
      requestedRange: fromDate && toDate
        ? { fromDate, toDate }
        : null,
      observationDates: [
        ...new Set(rateRows.map((row) => row.rate_date)),
      ].sort(),
      ratesSaved: rateRows.length,
      missingCurrencies: quoteCurrencies.filter(
        (currency) => !rateRows.some(
          (row) => row.quote_currency === currency,
        ),
      ),
      provider: "Frankfurter",
    });
  } catch (error) {
    console.error("FX refresh failed:", error);

    return jsonResponse({
      error: "Exchange-rate refresh failed.",
    }, 500);
  }
});
