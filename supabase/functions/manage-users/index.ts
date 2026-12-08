// Admin-only user manager for the QA tool.
// Creates real sign-in accounts (default password "iteroqa"), lists them with
// their email, changes a person's name or role, and resets the password.
// Only a signed-in account whose profile role is 'admin' can use it.
import { createClient } from "npm:@supabase/supabase-js@2";

const DEFAULT_PASSWORD = "iteroqa";
const ROLES = ["admin", "evaluator", "backup", "trainer"];
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const fail = (message: string, status = 400) => reply({ error: message }, status);

// Staff sign in as name@itero.qa, admins as name@admin.qa.
const domainFor = (role: string) => (role === "admin" ? "admin.qa" : "itero.qa");

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return fail("Use POST", 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const service = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // Who is calling: must be signed in and have the admin role.
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token) return fail("Sign in first", 401);
  const { data: who, error: whoErr } = await service.auth.getUser(token);
  if (whoErr || !who?.user) return fail("Sign in first", 401);
  const me = who.user.id;
  const { data: myProfile } = await service.from("profiles").select("role").eq("id", me).maybeSingle();
  if (!myProfile || myProfile.role !== "admin") return fail("Only the admin can manage users", 403);

  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch { return fail("Bad request"); }
  const action = String(body.action || "");

  if (action === "list") {
    const { data: profiles, error } = await service.from("profiles")
      .select("id, display_name, role, shared_people").order("display_name");
    if (error) return fail(error.message, 500);
    const emails: Record<string, { email: string; last: string | null }> = {};
    for (let page = 1; page <= 20; page++) {
      const { data, error: e } = await service.auth.admin.listUsers({ page, perPage: 200 });
      if (e) return fail(e.message, 500);
      for (const u of data.users) emails[u.id] = { email: u.email || "", last: u.last_sign_in_at || null };
      if (data.users.length < 200) break;
    }
    return reply({
      users: (profiles || []).map((p) => ({
        ...p,
        email: emails[p.id]?.email || "",
        last_sign_in_at: emails[p.id]?.last || null,
      })),
    });
  }

  if (action === "create") {
    const name = String(body.display_name || "").trim();
    const role = String(body.role || "");
    const username = String(body.username || "").trim().toLowerCase();
    if (!name) return fail("Write the person's name");
    if (!ROLES.includes(role)) return fail("Pick a role");
    if (!/^[a-z0-9][a-z0-9._-]{0,40}$/.test(username)) return fail("The user can only have letters, numbers, dots, - and _");
    const email = username + "@" + domainFor(role);
    const { data: created, error } = await service.auth.admin.createUser({
      email, password: DEFAULT_PASSWORD, email_confirm: true, user_metadata: { display_name: name },
    });
    if (error || !created?.user) {
      const msg = error?.message || "Could not create the account";
      return fail(/already/i.test(msg) ? email + " already exists" : msg, 409);
    }
    const { error: pErr } = await service.from("profiles")
      .upsert({ id: created.user.id, display_name: name, role }, { onConflict: "id" });
    if (pErr) {
      // No half-made accounts: without a profile the person couldn't use the app.
      await service.auth.admin.deleteUser(created.user.id);
      return fail(pErr.message, 500);
    }
    return reply({ user: { id: created.user.id, email, display_name: name, role } });
  }

  if (action === "update") {
    const id = String(body.id || "");
    const patch: Record<string, unknown> = {};
    if (body.display_name !== undefined) {
      const name = String(body.display_name || "").trim();
      if (!name) return fail("Write the person's name");
      patch.display_name = name;
    }
    if (body.role !== undefined) {
      const role = String(body.role || "");
      if (!ROLES.includes(role)) return fail("Pick a role");
      if (id === me && role !== "admin") return fail("You can't take the admin role away from yourself");
      patch.role = role;
    }
    if (!id || !Object.keys(patch).length) return fail("Nothing to change");
    const { data, error } = await service.from("profiles").update(patch).eq("id", id)
      .select("id, display_name, role").maybeSingle();
    if (error) return fail(error.message, 500);
    if (!data) return fail("That user no longer exists", 404);
    return reply({ user: data });
  }

  if (action === "reset_password") {
    const id = String(body.id || "");
    if (!id) return fail("Pick a user");
    const { error } = await service.auth.admin.updateUserById(id, { password: DEFAULT_PASSWORD });
    if (error) return fail(error.message, 500);
    return reply({ ok: true });
  }

  return fail("Unknown action");
});
