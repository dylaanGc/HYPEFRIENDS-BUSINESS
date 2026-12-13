import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const allowedOrigins = new Set([
  "https://dylaangc.github.io",
  "https://hypefriendscr.com",
]);

type Reminder = {
  id: string;
  email: string;
  drop_name: string;
  drop_available_at: string;
  attempt_count: number;
};

function secureEquals(left: string, right: string): boolean {
  if (left.length !== right.length) return false;
  let difference = 0;
  for (let index = 0; index < left.length; index += 1) {
    difference |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return difference === 0;
}

function escapeHtml(value: string): string {
  return value.replace(/[&<>'"]/g, (character) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    "'": "&#39;",
    '"': "&quot;",
  })[character]!);
}

function respond(request: Request, status: number, body: Record<string, unknown>) {
  const origin = request.headers.get("Origin") ?? "";
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...(allowedOrigins.has(origin) ? { "Access-Control-Allow-Origin": origin } : {}),
      "Access-Control-Allow-Methods": "POST, OPTIONS",
      "Access-Control-Allow-Headers": "content-type, x-cron-secret",
    },
  });
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") {
    return respond(request, 204, {});
  }
  if (request.method !== "POST") {
    return respond(request, 405, { error: "Método no permitido." });
  }

  const expectedSecret = Deno.env.get("DROP_REMINDER_CRON_SECRET") ?? "";
  const suppliedSecret = request.headers.get("x-cron-secret") ?? "";
  if (!expectedSecret || !secureEquals(suppliedSecret, expectedSecret)) {
    return respond(request, 401, { error: "No autorizado." });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const resendApiKey = Deno.env.get("RESEND_API_KEY");
  const fromEmail = Deno.env.get("DROP_REMINDER_FROM_EMAIL");
  const storeUrl = Deno.env.get("DROP_REMINDER_STORE_URL") ?? "https://hypefriendscr.com/#drops";
  if (!supabaseUrl || !serviceRoleKey || !resendApiKey || !fromEmail) {
    console.error("Missing drop reminder sender configuration.");
    return respond(request, 503, { error: "El emisor de recordatorios no está configurado." });
  }

  const db = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await db.rpc("claim_due_drop_reminders", { p_limit: 50 });
  if (error) {
    console.error("Drop reminder claim:", error.message);
    return respond(request, 503, { error: "No se pudieron cargar los recordatorios pendientes." });
  }

  let sent = 0;
  let failed = 0;
  for (const reminder of (data ?? []) as Reminder[]) {
    const launchDate = new Intl.DateTimeFormat("es-CR", {
      dateStyle: "long",
      timeStyle: "short",
      timeZone: "America/Costa_Rica",
    }).format(new Date(reminder.drop_available_at));
    const dropName = escapeHtml(reminder.drop_name);
    const safeStoreUrl = escapeHtml(storeUrl);
    let deliveryError: string | null = null;

    try {
      const response = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: {
          Authorization: `Bearer ${resendApiKey}`,
          "Content-Type": "application/json",
          "Idempotency-Key": `drop-reminder-${reminder.id}`,
        },
        body: JSON.stringify({
          from: fromEmail,
          to: [reminder.email],
          subject: `${reminder.drop_name} ya está disponible`,
          text: `${reminder.drop_name} ya está disponible. El lanzamiento fue programado para ${launchDate}. Visita ${storeUrl}`,
          html: `<p>¡${dropName} ya está disponible!</p><p>El lanzamiento estaba programado para ${escapeHtml(launchDate)}.</p><p><a href="${safeStoreUrl}">Visita HYPEFRIENDS</a></p><p>Recibes este mensaje porque solicitaste un recordatorio en nuestra tienda.</p>`,
        }),
      });
      if (!response.ok) {
        deliveryError = `El proveedor de correo respondió HTTP ${response.status}.`;
      }
    } catch (error) {
      deliveryError = error instanceof Error ? error.message.slice(0, 500) : "Error de conexión con el proveedor.";
    }

    if (deliveryError) {
      failed += 1;
      const attempts = reminder.attempt_count;
      const delayMinutes = Math.min(60, 2 ** Math.min(attempts, 6));
      const { error: updateError } = await db.from("web_drop_reminders").update({
        status: attempts >= 8 ? "failed" : "pending",
        next_attempt_at: new Date(Date.now() + delayMinutes * 60_000).toISOString(),
        last_error: deliveryError,
        updated_at: new Date().toISOString(),
      }).eq("id", reminder.id).eq("status", "processing");
      if (updateError) console.error("Drop reminder failure update:", updateError.message);
      continue;
    }

    const { error: updateError } = await db.from("web_drop_reminders").update({
      status: "sent",
      sent_at: new Date().toISOString(),
      last_error: null,
      updated_at: new Date().toISOString(),
    }).eq("id", reminder.id).eq("status", "processing");
    if (updateError) {
      console.error("Drop reminder sent update:", updateError.message);
      failed += 1;
      continue;
    }
    sent += 1;
  }

  return respond(request, 200, { sent, failed });
});
