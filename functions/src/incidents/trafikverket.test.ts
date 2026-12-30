/**
 * Unit coverage for the live Trafikverket fetcher's resilience paths
 * (issue #664): a hung/slow API is bounded by a fetch timeout, and a non-JSON
 * 200 (HTML maintenance/error page, truncated body) throws a *diagnosable*
 * error carrying a body snippet — instead of an opaque JSON parse error that
 * files as a bare `Error` in the server-error reports.
 *
 * Pure unit test: global `fetch` is stubbed, so it never hits the live API and
 * never touches Firestore. `../firebase` is mocked so importing the entry-point
 * module does not initialise the Admin SDK (getDatabase() would otherwise throw
 * without a database URL).
 */
import { afterEach, describe, expect, it, vi } from 'vitest';

vi.mock('../firebase', () => ({
  db: {},
  adminAuth: {},
  adminStorage: {},
  adminRtdb: {},
}));

import {
  changesSince,
  FETCH_TIMEOUT_MS,
  httpFetcher,
  isTransientFetchError,
  runTrafikverketSync,
} from './trafikverket';

const okHeaders = { 'content-type': 'application/json' };

function stubFetch(impl: typeof fetch): void {
  vi.stubGlobal('fetch', vi.fn(impl));
}

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

/** Invokes the fetcher expecting rejection and returns the thrown Error. */
async function captureError(authKey: string): Promise<Error> {
  try {
    await httpFetcher(authKey);
  } catch (e) {
    return e as Error;
  }
  throw new Error('expected httpFetcher to reject, but it resolved');
}

describe('httpFetcher (Trafikverket live fetcher)', () => {
  it('throws a descriptive non-JSON error with a body snippet on a non-JSON 200', async () => {
    const body =
      '<html><head><title>503 Service Unavailable</title></head>' +
      '<body>The Trafikverket API is temporarily down for maintenance.</body></html>';
    stubFetch(
      async () => new Response(body, { status: 200, headers: { 'content-type': 'text/html' } }),
    );

    const err = await captureError('secret-key');
    expect(err.message).toMatch(/Trafikverket API returned non-JSON body:/);
    // The snippet is drawn from the RESPONSE body only — never the auth key,
    // which lives solely in the request body.
    expect(err.message).toMatch(/503 Service Unavailable/);
    // The underlying parse error is preserved on `cause` for full context in
    // the server-error report.
    expect(err.cause).toBeInstanceOf(SyntaxError);
  });

  it('caps the non-JSON snippet at 200 characters', async () => {
    const body = 'x'.repeat(500);
    stubFetch(
      async () => new Response(body, { status: 200, headers: { 'content-type': 'text/plain' } }),
    );

    const err = await captureError('secret-key');
    expect(err).toBeInstanceOf(Error);
    const snippet = err.message.replace('Trafikverket API returned non-JSON body: ', '');
    expect(snippet.length).toBe(200);
  });

  it('never echoes the auth key in the non-JSON error (no request-body leak)', async () => {
    const authKey = 'super-secret-auth-key-12345';
    stubFetch(
      async () =>
        new Response('not json at all', { status: 200, headers: { 'content-type': 'text/plain' } }),
    );

    const err = await captureError(authKey);
    expect(err.message).not.toContain(authKey);
  });

  it('throws a status error including a response-body snippet on a non-OK response (#678)', async () => {
    // On a 400 the API body names the invalid field/reason — the exact detail
    // that was never logged and made #678 hard to diagnose. The thrown error
    // must carry a snippet of it so the next occurrence is self-diagnosing.
    const body = "Invalid field reference 'Deviation.PublicationTime' in INCLUDE";
    stubFetch(
      async () => new Response(body, { status: 400, headers: { 'content-type': 'text/plain' } }),
    );

    const err = await captureError('secret-key');
    expect(err.message).toContain('Trafikverket API responded 400');
    expect(err.message).toContain(body); // the body naming the bad field is surfaced
  });

  it('caps the non-OK body snippet at 200 characters and never echoes the auth key', async () => {
    const authKey = 'super-secret-auth-key-98765';
    stubFetch(
      async () =>
        new Response('y'.repeat(500), { status: 500, headers: { 'content-type': 'text/plain' } }),
    );

    const err = await captureError(authKey);
    const snippet = err.message.replace('Trafikverket API responded 500: ', '');
    expect(snippet.length).toBe(200);
    // The snippet is drawn from the RESPONSE body only — the auth key lives
    // solely in the request body and must never leak into the error.
    expect(err.message).not.toContain(authKey);
  });

  it('parses and returns a valid JSON body', async () => {
    const payload = { RESPONSE: { RESULT: [{ Situation: [] }] } };
    stubFetch(
      async () => new Response(JSON.stringify(payload), { status: 200, headers: okHeaders }),
    );

    await expect(httpFetcher('secret-key')).resolves.toEqual(payload);
  });

  it('bounds the request with its own AbortSignal.timeout and surfaces the abort as a reportable TimeoutError', async () => {
    // vitest/sinon fake timers do NOT drive AbortSignal.timeout (it is not
    // backed by the mockable setTimeout — verified empirically), so we cannot
    // advance a fake clock to fire the real 30s signal. Instead we spy on
    // AbortSignal.timeout to (a) assert httpFetcher requests exactly the 30s
    // bound, and (b) substitute a fast REAL timeout signal so the SAME
    // abort → TimeoutError path fires without a 30s wait. The DOMException a
    // short AbortSignal.timeout raises is byte-for-byte the one the 30s signal
    // would raise, so the assertion is faithful. This test has teeth: removing
    // the `signal: AbortSignal.timeout(...)` line from httpFetcher makes the
    // spy assertion fail (and the fetch never receives a signal to abort).
    const requestedTimeouts: number[] = [];
    const realTimeout = AbortSignal.timeout.bind(AbortSignal);
    const timeoutSpy = vi.spyOn(AbortSignal, 'timeout').mockImplementation((ms: number) => {
      requestedTimeouts.push(ms);
      return realTimeout(5); // fast real signal, same TimeoutError semantics
    });

    // The stub honors the exact signal httpFetcher passes it: it rejects with
    // that signal's own abort reason when it fires — i.e. the internal signal,
    // not one supplied by the test to fetch.
    stubFetch(
      (_input, init) =>
        new Promise<Response>((_resolve, reject) => {
          const signal = init?.signal;
          if (!signal) {
            // No signal wired (e.g. the `signal:` line was removed) — reject
            // fast so the spy assertion below fails cleanly instead of hanging.
            reject(new Error('httpFetcher passed no AbortSignal to fetch'));
            return;
          }
          signal.addEventListener('abort', () => reject(signal.reason as Error));
        }),
    );

    const err = await captureError('secret-key');
    expect(timeoutSpy).toHaveBeenCalledWith(FETCH_TIMEOUT_MS);
    expect(requestedTimeouts).toContain(FETCH_TIMEOUT_MS);
    expect(err).toBeInstanceOf(Error);
    expect((err as DOMException).name).toBe('TimeoutError');
  });
});

describe('isTransientFetchError (fetch-failure classification)', () => {
  it('classifies a timeout / abort by name', () => {
    expect(isTransientFetchError(new DOMException('timed out', 'TimeoutError'))).toBe(true);
    expect(isTransientFetchError(new DOMException('aborted', 'AbortError'))).toBe(true);
  });

  it('classifies a network failure by direct code', () => {
    expect(isTransientFetchError(Object.assign(new Error('reset'), { code: 'ECONNRESET' }))).toBe(
      true,
    );
    expect(isTransientFetchError(Object.assign(new Error('dns'), { code: 'EAI_AGAIN' }))).toBe(
      true,
    );
  });

  it('classifies an undici socket failure nested on cause.code', () => {
    const err = Object.assign(new TypeError('fetch failed'), {
      cause: Object.assign(new Error('read ECONNRESET'), { code: 'ECONNRESET' }),
    });
    expect(isTransientFetchError(err)).toBe(true);
  });

  it('falls back to the generic undici "fetch failed" TypeError', () => {
    expect(isTransientFetchError(new TypeError('fetch failed'))).toBe(true);
  });

  it('does NOT classify a bad-data / programmer error as transient', () => {
    expect(isTransientFetchError(new Error('Trafikverket API responded 400: bad field'))).toBe(
      false,
    );
    expect(isTransientFetchError(new SyntaxError('Unexpected token in JSON'))).toBe(false);
    expect(isTransientFetchError('nope')).toBe(false);
    expect(isTransientFetchError(null)).toBe(false);
  });
});

describe('runTrafikverketSync — transient upstream fetch handling (issue #1002)', () => {
  it('does NOT throw when the fetcher times out; returns a skipped result', async () => {
    // The exact DOMException a tripped AbortSignal.timeout raises. Previously
    // this escaped runTrafikverketSync → the wrapped handler → crashed the
    // scheduled job and filed a server-error report. It must now be swallowed
    // into a no-op skip so the next scheduled run simply retries.
    const timeout = new DOMException('The operation was aborted due to timeout', 'TimeoutError');
    const fetcher = vi.fn().mockRejectedValue(timeout);

    const result = await runTrafikverketSync(new Date(), 'secret-key', fetcher);

    expect(fetcher).toHaveBeenCalledOnce();
    expect(result.skipped).toBe(true);
    expect(result.upserted).toBe(0);
    expect(result.created).toBe(0);
    expect(result.missingDeleted).toBe(0);
  });

  it('does NOT throw on a transient network error surfaced via cause.code', async () => {
    const netErr = Object.assign(new TypeError('fetch failed'), {
      cause: Object.assign(new Error('read ECONNRESET'), { code: 'ECONNRESET' }),
    });
    const result = await runTrafikverketSync(
      new Date(),
      'secret-key',
      vi.fn().mockRejectedValue(netErr),
    );
    expect(result.skipped).toBe(true);
  });

  it('rethrows a genuinely unexpected (non-transient) fetch error unchanged', async () => {
    const boom = new Error('unexpected programmer error');
    await expect(
      runTrafikverketSync(new Date(), 'secret-key', vi.fn().mockRejectedValue(boom)),
    ).rejects.toThrow('unexpected programmer error');
  });
});

describe('Trafikverket change feed', () => {
  it('bounds extra reads if a change query returns the national dataset', async () => {
    const fetcher = async () => ({ RESPONSE: { RESULT: [{ Situation: Array(500).fill({}) }] } });
    const result = await runTrafikverketSync(new Date(), 'test', fetcher, new Date());
    expect(result).toMatchObject({ skipped: true, upserted: 0, missingDeleted: 0 });
  });

  it('overlaps consecutive windows and keeps two full reconciliations per hour', async () => {
    expect(changesSince(new Date('2026-04-04T11:00:20Z'))).toBeUndefined();
    expect(changesSince(new Date('2026-04-04T11:30:25Z'))).toBeUndefined();
    expect(
      changesSince(new Date('2026-04-04T11:31:05Z'), new Date('2026-04-04T11:30:00Z')),
    ).toBeUndefined();
    const since = changesSince(new Date('2026-04-04T11:31:00Z'));
    const fetcher = vi.fn(async () => ({ RESPONSE: { RESULT: [{ Situation: [] }] } }));
    const result = await runTrafikverketSync(new Date(), 'test', fetcher, since);
    expect(fetcher).toHaveBeenCalledWith('test', new Date('2026-04-04T11:28:00Z'));
    expect(result).toMatchObject({ reconciliationSkipped: 'changes-only', missingDeleted: 0 });
  });
});
