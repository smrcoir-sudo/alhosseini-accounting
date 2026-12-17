// Admin-only user management: create a login, set a new password, or remove a user.
// The caller must be an active admin of their shop: public.members (Al-Hosseini) or,
// with header x-tenant: sahla, public.sahla_members («خدمات السهله»). An admin can only
// change or remove logins that belong to their own shop.
import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-tenant",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const admin = createClient(url, service, { auth: { persistSession: false } });

  // identify caller from their JWT
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  const { data: who, error: whoErr } = await admin.auth.getUser(token);
  if (whoErr || !who?.user) return json({ error: "unauthorized" }, 401);
  const tenant = req.headers.get("x-tenant") === "sahla" ? "sahla" : "";
  const MEMBERS = tenant === "sahla" ? "sahla_members" : "members";
  const ownUser = async (uid: string) => { const { data } = await admin.from(MEMBERS).select("uid").eq("uid", uid).maybeSingle(); return !!data; };
  const { data: me } = await admin.from(MEMBERS).select("role,active").eq("uid", who.user.id).maybeSingle();
  if (!me || !me.active || me.role !== "admin") return json({ error: "forbidden" }, 403);

  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch { return json({ error: "bad_json" }, 400); }
  const action = String(body.action || "");

  if (action === "create") {
    const email = String(body.email || "").trim().toLowerCase();
    const password = String(body.password || "");
    const name = String(body.name || "").trim();
    const role = body.role === "admin" ? "admin" : "user";
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return json({ error: "invalid_email" }, 400);
    if (password.length < 8) return json({ error: "weak_password" }, 400);
    const { data, error } = await admin.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: tenant ? { name, tenant } : { name } });
    if (error) return json({ error: error.message }, 400);
    const uid = data.user!.id;
    const { error: mErr } = await admin.from(MEMBERS).upsert({ uid, email, name, role, active: true });
    if (mErr) return json({ error: mErr.message }, 500);
    return json({ ok: true, uid });
  }

  if (action === "password") {
    const uid = String(body.uid || "");
    const password = String(body.password || "");
    if (password.length < 8) return json({ error: "weak_password" }, 400);
    if (!(await ownUser(uid))) return json({ error: "forbidden" }, 403);
    // a login shared with the other shop can only change its own password
    const otherTbl = tenant === "sahla" ? "members" : "sahla_members";
    const { data: shared } = await admin.from(otherTbl).select("uid").eq("uid", uid).maybeSingle();
    if (shared && uid !== who.user.id) return json({ error: "forbidden" }, 403);
    const { error } = await admin.auth.admin.updateUserById(uid, { password });
    if (error) return json({ error: error.message }, 400);
    return json({ ok: true });
  }

  if (action === "delete") {
    const uid = String(body.uid || "");
    if (uid === who.user.id) return json({ error: "cannot_delete_self" }, 400);
    if (!(await ownUser(uid))) return json({ error: "forbidden" }, 403);
    // a login that also belongs to the other shop is only removed from this shop
    const other = tenant === "sahla" ? "members" : "sahla_members";
    const { data: elsewhere } = await admin.from(other).select("uid").eq("uid", uid).maybeSingle();
    if (elsewhere) { await admin.from(MEMBERS).delete().eq("uid", uid); return json({ ok: true }); }
    const { error } = await admin.auth.admin.deleteUser(uid);
    if (error) return json({ error: error.message }, 400);
    return json({ ok: true });
  }

  return json({ error: "unknown_action" }, 400);
});
