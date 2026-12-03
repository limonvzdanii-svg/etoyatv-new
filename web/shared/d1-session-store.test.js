const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const createD1SessionStore = require("./d1-session-store");

class FakeStore extends EventEmitter {}

function createStore() {
  return new (createD1SessionStore({ Store: FakeStore }))({
    url: "http://127.0.0.1:8787",
    token: "test-token",
    expiration: 30 * 24 * 60 * 60 * 1000
  });
}

function callStore(method, ...args) {
  return new Promise((resolve, reject) => {
    args.push((error, value) => error ? reject(error) : resolve(value));
    method(...args);
  });
}

test("set stores the session and expiration in Unix seconds", async () => {
  const store = createStore();
  const originalFetch = global.fetch;
  let request;

  global.fetch = async (url, options) => {
    request = { url: String(url), options };
    return new Response(JSON.stringify({ ok: true }), { status: 200 });
  };

  try {
    const expires = new Date("2030-01-02T03:04:05.000Z");
    const session = { cookie: { expires: expires.toISOString() }, user: { id: 7 } };
    await callStore(store.set.bind(store), "sid/with space", session);

    assert.equal(
      request.url,
      "http://127.0.0.1:8787/internal/sessions/sid%2Fwith%20space"
    );
    assert.equal(request.options.method, "PUT");
    assert.equal(request.options.headers.authorization, "Bearer test-token");
    assert.deepEqual(JSON.parse(request.options.body), {
      session,
      expires: Math.round(expires.getTime() / 1000)
    });
  } finally {
    global.fetch = originalFetch;
  }
});

test("touch updates expiration without sending session data", async () => {
  const store = createStore();
  const originalFetch = global.fetch;
  let request;

  global.fetch = async (url, options) => {
    request = options;
    return new Response(JSON.stringify({ ok: true }), { status: 200 });
  };

  try {
    const expires = new Date("2030-01-02T03:04:05.000Z");
    await callStore(store.touch.bind(store), "sid", { cookie: { expires } });

    assert.equal(request.method, "PATCH");
    assert.deepEqual(JSON.parse(request.body), {
      expires: Math.round(expires.getTime() / 1000)
    });
  } finally {
    global.fetch = originalFetch;
  }
});

test("get returns null for a missing session", async () => {
  const store = createStore();
  const originalFetch = global.fetch;

  global.fetch = async () => new Response(
    JSON.stringify({ session: null }),
    { status: 200 }
  );

  try {
    assert.equal(await callStore(store.get.bind(store), "missing"), null);
  } finally {
    global.fetch = originalFetch;
  }
});

test("remote session APIs must use HTTPS", () => {
  const D1Store = createD1SessionStore({ Store: FakeStore });
  assert.throws(() => new D1Store({
    url: "http://example.com",
    token: "test-token"
  }), /must use HTTPS/);
});
