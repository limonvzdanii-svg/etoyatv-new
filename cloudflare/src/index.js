const JSON_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store"
};

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: JSON_HEADERS
  });
}

function authorized(request, env) {
  const expected = env.INTERNAL_API_TOKEN;
  if (!expected) return false;

  const supplied = request.headers.get("authorization") || "";
  return supplied === `Bearer ${expected}`;
}

function getSessionId(request, url) {
  const fromPath = url.pathname.match(/^\/internal\/sessions\/([^/]+)$/);
  if (!fromPath) return null;

  try {
    return decodeURIComponent(fromPath[1]);
  } catch {
    return null;
  }
}

async function handleSession(request, env, url) {
  const sid = getSessionId(request, url);
  if (!sid || sid.length > 512) return json({ error: "invalid_session_id" }, 400);

  if (request.method === "GET") {
    const row = await env.DB.prepare(
      "SELECT sess, expires FROM sessions WHERE sid = ? AND expires > ?"
    ).bind(sid, Date.now()).first();

    if (!row) return json({ session: null });
    return json({ session: JSON.parse(row.sess), expires: row.expires });
  }

  if (request.method === "PUT") {
    let payload;
    try {
      payload = await request.json();
    } catch {
      return json({ error: "invalid_json" }, 400);
    }

    if (!payload || typeof payload.session !== "object" || payload.session === null ||
        !Number.isFinite(payload.expires) || payload.expires <= Date.now()) {
      return json({ error: "invalid_session_payload" }, 400);
    }

    await env.DB.prepare(
      `INSERT INTO sessions (sid, sess, expires, updated_at)
       VALUES (?, ?, ?, ?)
       ON CONFLICT(sid) DO UPDATE SET
         sess = excluded.sess,
         expires = excluded.expires,
         updated_at = excluded.updated_at`
    ).bind(sid, JSON.stringify(payload.session), payload.expires, Date.now()).run();

    return json({ ok: true });
  }

  if (request.method === "DELETE") {
    await env.DB.prepare("DELETE FROM sessions WHERE sid = ?").bind(sid).run();
    return json({ ok: true });
  }

  return json({ error: "method_not_allowed" }, 405);
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === "GET" && url.pathname === "/health") {
      try {
        await env.DB.prepare("SELECT 1 AS ok").first();
        return json({ ok: true, service: "etoyatv-d1-api", database: "connected" });
      } catch {
        return json({ ok: false, service: "etoyatv-d1-api", database: "unavailable" }, 503);
      }
    }

    if (!url.pathname.startsWith("/internal/")) {
      return json({ error: "not_found" }, 404);
    }

    if (!authorized(request, env)) {
      return json({ error: "unauthorized" }, 401);
    }

    if (url.pathname.startsWith("/internal/sessions/")) {
      try {
        return await handleSession(request, env, url);
      } catch (error) {
        console.error("D1 session operation failed:", error);
        return json({ error: "internal_error" }, 500);
      }
    }

    return json({ error: "not_found" }, 404);
  }
};
