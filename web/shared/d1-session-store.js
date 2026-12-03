const DEFAULT_EXPIRATION_MS = 24 * 60 * 60 * 1000;
const REQUEST_TIMEOUT_MS = 5000;

function getExpirationSeconds(session, fallbackExpirationMs) {
  const cookie = session && session.cookie;
  let expires = cookie && (cookie.expires || cookie._expires);

  if (!expires) {
    expires = Date.now() + fallbackExpirationMs;
  }

  const timestamp = expires instanceof Date
    ? expires.getTime()
    : new Date(expires).getTime();

  if (!Number.isFinite(timestamp)) {
    throw new Error("Session has an invalid cookie expiration");
  }

  return Math.floor(timestamp / 1000);
}

module.exports = function createD1SessionStore(sessionModule) {
  const Store = sessionModule && sessionModule.Store;
  if (typeof Store !== "function") {
    throw new TypeError("An express-session module is required");
  }

  return class D1SessionStore extends Store {
    constructor(options = {}) {
      super();

      const baseUrl = String(options.url || process.env.D1_SESSION_API_URL || "")
        .trim()
        .replace(/\/+$/, "");
      const token = String(options.token || process.env.D1_SESSION_API_TOKEN || "").trim();

      if (!baseUrl || !token) {
        throw new Error("D1 session store requires D1_SESSION_API_URL and D1_SESSION_API_TOKEN");
      }

      let parsedUrl;
      try {
        parsedUrl = new URL(baseUrl);
      } catch {
        throw new Error("D1_SESSION_API_URL must be a valid absolute URL");
      }

      const isLocal = ["localhost", "127.0.0.1", "::1"].includes(parsedUrl.hostname);
      if (parsedUrl.protocol !== "https:" && !(isLocal && parsedUrl.protocol === "http:")) {
        throw new Error("D1 session API must use HTTPS except for localhost development");
      }

      this.baseUrl = baseUrl;
      this.token = token;
      this.expiration = Number.isFinite(options.expiration)
        ? options.expiration
        : DEFAULT_EXPIRATION_MS;
    }

    _sessionUrl(sessionId) {
      return `${this.baseUrl}/internal/sessions/${encodeURIComponent(sessionId)}`;
    }

    async _request(method, sessionId, payload) {
      const headers = {
        authorization: `Bearer ${this.token}`,
        accept: "application/json"
      };

      const options = {
        method,
        headers,
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS)
      };

      if (payload !== undefined) {
        headers["content-type"] = "application/json";
        options.body = JSON.stringify(payload);
      }

      const response = await fetch(this._sessionUrl(sessionId), options);
      const text = await response.text();
      let body = {};

      if (text) {
        try {
          body = JSON.parse(text);
        } catch {
          throw new Error(`D1 session API returned invalid JSON (HTTP ${response.status})`);
        }
      }

      if (!response.ok) {
        throw new Error(`D1 session API request failed (HTTP ${response.status})`);
      }

      return body;
    }

    get(sessionId, callback) {
      this._request("GET", sessionId)
        .then((result) => callback(null, result.session || null))
        .catch((error) => callback(error));
    }

    set(sessionId, session, callback) {
      let expires;
      try {
        expires = getExpirationSeconds(session, this.expiration);
      } catch (error) {
        callback(error);
        return;
      }

      this._request("PUT", sessionId, { session, expires })
        .then(() => callback())
        .catch((error) => callback(error));
    }

    touch(sessionId, session, callback) {
      let expires;
      try {
        expires = getExpirationSeconds(session, this.expiration);
      } catch (error) {
        callback(error);
        return;
      }

      this._request("PATCH", sessionId, { expires })
        .then(() => callback())
        .catch((error) => callback(error));
    }

    destroy(sessionId, callback) {
      this._request("DELETE", sessionId)
        .then(() => callback())
        .catch((error) => callback(error));
    }
  };
};
