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

function getSessionId(url) {
  const match = url.pathname.match(/^\/internal\/sessions\/([^/]+)$/);
  if (!match) return null;

  try {
    return decodeURIComponent(match[1]);
  } catch {
    return null;
  }
}

async function handleSession(request, env, url) {
  const sessionId = getSessionId(url);
  if (!sessionId || sessionId.length > 128) {
    return json({ error: "invalid_session_id" }, 400);
  }

  // express-mysql-session stores expires as Unix seconds, not milliseconds.
  const nowSeconds = Math.floor(Date.now() / 1000);

  if (request.method === "GET") {
    const row = await env.DB.prepare(
      "SELECT data, expires FROM sessions WHERE session_id = ? AND expires > ?"
    ).bind(sessionId, nowSeconds).first();

    if (!row) return json({ session: null });
    return json({ session: JSON.parse(row.data), expires: row.expires });
  }

  if (request.method === "PUT") {
    let payload;
    try {
      payload = await request.json();
    } catch {
      return json({ error: "invalid_json" }, 400);
    }

    if (!payload || typeof payload.session !== "object" || payload.session === null ||
        Array.isArray(payload.session) || !Number.isSafeInteger(payload.expires) ||
        payload.expires <= nowSeconds) {
      return json({ error: "invalid_session_payload" }, 400);
    }

    await env.DB.prepare(
      `INSERT INTO sessions (session_id, data, expires)
       VALUES (?, ?, ?)
       ON CONFLICT(session_id) DO UPDATE SET
         data = excluded.data,
         expires = excluded.expires`
    ).bind(sessionId, JSON.stringify(payload.session), payload.expires).run();

    return json({ ok: true });
  }

  if (request.method === "PATCH") {
    let payload;
    try {
      payload = await request.json();
    } catch {
      return json({ error: "invalid_json" }, 400);
    }

    if (!payload || !Number.isSafeInteger(payload.expires) ||
        payload.expires <= nowSeconds) {
      return json({ error: "invalid_expiration" }, 400);
    }

    await env.DB.prepare(
      "UPDATE sessions SET expires = ? WHERE session_id = ?"
    ).bind(payload.expires, sessionId).run();

    return json({ ok: true });
  }

  if (request.method === "DELETE") {
    await env.DB.prepare("DELETE FROM sessions WHERE session_id = ?")
      .bind(sessionId).run();
    return json({ ok: true });
  }

  return json({ error: "method_not_allowed" }, 405);
}

export default {
  async scheduled(controller, env, ctx) {
    const nowSeconds = Math.floor(Date.now() / 1000);
    ctx.waitUntil(
      env.DB.prepare("DELETE FROM sessions WHERE expires <= ?")
        .bind(nowSeconds)
        .run()
    );
  },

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
