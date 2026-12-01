// Sseddume Labs: "team-admin" Edge Function.
// Creates shops and worker accounts, resets passwords, disables workers.
// It runs on Supabase's servers, where the secret service key is available automatically.
// The phones never see that key.
import { createClient } from "npm:@supabase/supabase-js@2";

// IMPORTANT: deploy this function with "Verify JWT" switched OFF. Newer Supabase projects use
// publishable keys (sb_publishable_...), which the platform's JWT check does not understand.
// The function does its own checks: create_shop needs the activation code, and every other
// action needs a valid, active owner login.
const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ACTIVATION_CODE = Deno.env.get("ACTIVATION_CODE") ?? "";

// The secret (service) key is supplied to the function by Supabase. Newer projects provide it as
// SUPABASE_SECRET_KEYS, older ones as SUPABASE_SERVICE_ROLE_KEY. You may also add your own
// secret named SB_SERVICE_KEY to override both.
function serviceKey(): string {
  const custom = Deno.env.get("SB_SERVICE_KEY");
  if (custom) return custom;
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    if (typeof keys.default === "string") return keys.default;
    const first = Object.values(keys)[0];
    if (typeof first === "string") return first;
  } catch (_e) {
    // fall through to the older name
  }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
}

const admin = createClient(SUPABASE_URL, serviceKey(), {
  auth: { persistSession: false, autoRefreshToken: false },
});

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const reply = (body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status: 200,
    headers: { ...cors, "Content-Type": "application/json" },
  });
const fail = (code: string) => reply({ error: code });

const USER_RE = /^[a-z0-9._-]{2,30}$/;
const ROLES = ["manager", "cashier", "stock"];
const PERMS = [
  "sell", "voidSale", "viewCost", "editProducts", "stockIn", "adjustStock", "customers",
  "creditOverride", "reports", "profit", "orders", "expenses", "deleteData", "suppliers", "closeCash",
];

const emailFor = (username: string, code: string) => `${username}@${code.toLowerCase()}.sseddume.app`;

function randomCode(): string {
  const chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // no 0/O/1/I to avoid mistakes
  const bytes = crypto.getRandomValues(new Uint8Array(6));
  let s = "";
  for (const b of bytes) s += chars[b % chars.length];
  return s;
}

function normPerms(v: unknown): string | null {
  if (v === null || v === undefined) return null;
  const list = Array.isArray(v) ? v.map(String) : String(v).split(",");
  return list.filter((p) => PERMS.includes(p)).join(",");
}

// The logged-in person making the request (must be an active member).
// deno-lint-ignore no-explicit-any
async function caller(req: Request): Promise<any | null> {
  const token = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
  const { data, error } = await admin.auth.getUser(token);
  if (error || !data.user) return null;
  const { data: m } = await admin.from("members").select("*").eq("user_id", data.user.id).maybeSingle();
  return m && m.active ? m : null;
}

// deno-lint-ignore no-explicit-any
async function createShop(b: any) {
  if (!ACTIVATION_CODE || String(b.activation_code ?? "") !== ACTIVATION_CODE) {
    return fail("bad_activation_code");
  }
  const username = String(b.username ?? "").toLowerCase();
  const password = String(b.password ?? "");
  const shopName = String(b.shop_name ?? "").trim();
  const displayName = String(b.display_name ?? "").trim();
  const localId = String(b.local_id ?? "");
  if (!USER_RE.test(username) || password.length < 6 || !shopName || !displayName || !localId) {
    return fail("bad_input");
  }

  let code = "";
  for (let i = 0; i < 10; i++) {
    code = randomCode();
    const { data } = await admin.from("shops").select("id").eq("code", code).maybeSingle();
    if (!data) break;
  }
  const { data: shop, error: e1 } = await admin.from("shops").insert({ code, name: shopName }).select().single();
  if (e1 || !shop) return fail("create_failed");

  const { data: created, error: e2 } = await admin.auth.admin.createUser({
    email: emailFor(username, code),
    password,
    email_confirm: true,
  });
  if (e2 || !created.user) {
    await admin.from("shops").delete().eq("id", shop.id);
    return fail("create_failed");
  }
  const { error: e3 } = await admin.from("members").insert({
    user_id: created.user.id,
    shop_id: shop.id,
    local_id: localId,
    username,
    display_name: displayName,
    role: "owner",
    active: true,
  });
  if (e3) {
    await admin.auth.admin.deleteUser(created.user.id);
    await admin.from("shops").delete().eq("id", shop.id);
    return fail("create_failed");
  }
  return reply({ ok: true, shop_id: shop.id, shop_code: code });
}

// Create a worker, or change one (password, permissions, role, disable). Owner only.
// deno-lint-ignore no-explicit-any
async function upsertMember(me: any, b: any) {
  if (me.role !== "owner") return fail("not_allowed");
  const localId = String(b.local_id ?? "");
  if (!localId) return fail("bad_input");

  const { data: shop } = await admin.from("shops").select("code").eq("id", me.shop_id).single();
  const { data: ex } = await admin.from("members").select("*").eq("shop_id", me.shop_id).eq("local_id", localId).maybeSingle();

  if (!ex) {
    const username = String(b.username ?? "").toLowerCase();
    const password = String(b.password ?? "");
    const role = String(b.role ?? "");
    const displayName = String(b.display_name ?? "").trim();
    if (!USER_RE.test(username) || password.length < 6 || !ROLES.includes(role) || !displayName) {
      return fail("bad_input");
    }
    const { data: dup } = await admin.from("members").select("user_id").eq("shop_id", me.shop_id).eq("username", username).maybeSingle();
    if (dup) return fail("username_taken");
    const { data: created, error } = await admin.auth.admin.createUser({
      email: emailFor(username, shop!.code),
      password,
      email_confirm: true,
    });
    if (error || !created.user) return fail("create_failed");
    const { error: e2 } = await admin.from("members").insert({
      user_id: created.user.id,
      shop_id: me.shop_id,
      local_id: localId,
      username,
      display_name: displayName,
      role,
      perms: normPerms(b.perms),
      active: b.active !== false,
    });
    if (e2) {
      await admin.auth.admin.deleteUser(created.user.id);
      return fail("create_failed");
    }
    return reply({ ok: true });
  }

  const upd: Record<string, unknown> = {};
  const authUpd: Record<string, unknown> = {};
  const isOwner = ex.role === "owner";
  if (b.display_name) upd.display_name = String(b.display_name).trim();
  if ("perms" in b && !isOwner) upd.perms = normPerms(b.perms);
  if (b.role && !isOwner) {
    if (!ROLES.includes(String(b.role))) return fail("bad_input");
    upd.role = String(b.role);
  }
  if (b.password) {
    if (String(b.password).length < 6) return fail("bad_input");
    authUpd.password = String(b.password);
  }
  if (typeof b.active === "boolean" && !isOwner) {
    upd.active = b.active;
    authUpd.ban_duration = b.active ? "none" : "876000h";
  }
  if (Object.keys(authUpd).length) {
    const { error } = await admin.auth.admin.updateUserById(ex.user_id, authUpd);
    if (error) return fail("update_failed");
  }
  if (Object.keys(upd).length) {
    const { error } = await admin.from("members").update(upd).eq("user_id", ex.user_id);
    if (error) return fail("update_failed");
  }
  return reply({ ok: true });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json();
    if (body.action === "ping") return reply({ ok: true });
    if (body.action === "create_shop") return await createShop(body);
    const me = await caller(req);
    if (!me) return fail("not_allowed");
    if (body.action === "upsert_member") return await upsertMember(me, body);
    return fail("bad_input");
  } catch (_e) {
    return fail("server_error");
  }
});
