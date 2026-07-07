import { afterEach, describe, expect, it, vi } from 'vitest';
import { NextRequest } from 'next/server';
import { GET, POST } from '../[...path]/route';

function ctx(path: string[]) {
  return { params: Promise.resolve({ path }) };
}

function stubFetch(handler: (url: string, init: RequestInit) => Response) {
  const spy = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === 'string' ? input : input.toString();
    return handler(url, init ?? {});
  });
  vi.stubGlobal('fetch', spy);
  return spy;
}

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
  delete process.env.BACALHAU_API_URL;
});

describe('bacalhau proxy route', () => {
  it('forwards to BACALHAU_API_URL, strips a trailing slash, preserves the query', async () => {
    process.env.BACALHAU_API_URL = 'http://upstream:9999/';
    const spy = stubFetch(
      () =>
        new Response('{"ok":true}', {
          status: 200,
          headers: { 'content-type': 'application/json' },
        }),
    );

    const req = new NextRequest(
      'http://localhost:3000/api/bacalhau/api/v1/orchestrator/jobs?limit=5',
    );
    const res = await GET(req, ctx(['api', 'v1', 'orchestrator', 'jobs']));

    expect(spy).toHaveBeenCalledWith(
      'http://upstream:9999/api/v1/orchestrator/jobs?limit=5',
      expect.objectContaining({ method: 'GET' }),
    );
    expect(res.status).toBe(200);
    expect(res.headers.get('content-type')).toContain('application/json');
  });

  it('percent-encodes path segments so they cannot inject a new URL', async () => {
    process.env.BACALHAU_API_URL = 'http://upstream:9999';
    const spy = stubFetch(() => new Response('{}', { status: 200 }));

    const req = new NextRequest('http://localhost:3000/api/bacalhau/a%20b');
    await GET(req, ctx(['a b']));
    expect(spy).toHaveBeenCalledWith(
      'http://upstream:9999/a%20b',
      expect.anything(),
    );
  });

  it('forwards the body for POST', async () => {
    process.env.BACALHAU_API_URL = 'http://upstream:9999';
    const spy = stubFetch(() => new Response('{}', { status: 201 }));

    const req = new NextRequest(
      'http://localhost:3000/api/bacalhau/api/v1/orchestrator/jobs',
      { method: 'POST', body: '{"Job":"x"}', headers: { 'content-type': 'application/json' } },
    );
    const res = await POST(req, ctx(['api', 'v1', 'orchestrator', 'jobs']));
    expect(res.status).toBe(201);
    expect(spy).toHaveBeenCalledWith(
      'http://upstream:9999/api/v1/orchestrator/jobs',
      expect.objectContaining({ body: '{"Job":"x"}' }),
    );
  });

  it('returns 502 without leaking the internal target or error on upstream failure', async () => {
    process.env.BACALHAU_API_URL = 'http://internal-secret-host:1234';
    vi.spyOn(console, 'error').mockImplementation(() => undefined);
    stubFetch(() => {
      throw new Error('ECONNREFUSED 10.0.0.5:1234');
    });

    const req = new NextRequest('http://localhost:3000/api/bacalhau/api/v1/agent/alive');
    const res = await GET(req, ctx(['api', 'v1', 'agent', 'alive']));
    expect(res.status).toBe(502);

    const body = await res.json();
    expect(body).toEqual({ error: 'bacalhau_proxy_unreachable' });
    const serialized = JSON.stringify(body);
    expect(serialized).not.toContain('internal-secret-host');
    expect(serialized).not.toContain('ECONNREFUSED');
  });
});
