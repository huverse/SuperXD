// Bangumi 公开目录的独立 Cloudflare Worker。部署时绑定按 IP 限流的 LIMITER，关闭 observability。
// 不接收账户接口，不用请求头或查询参数指定目标，不记录请求、响应或异常原文。
import type { ForwardLimiter } from './cinema_forward';

interface BangumiEnv {
  LIMITER: ForwardLimiter;
}

export const bangumiMaxBytes = 4 << 20;
export const bangumiMaxImageBytes = 10 << 20;
export const bangumiMaxSearchBytes = 64 << 10;
const searchPath = '/v0/search/subjects';
const userAgent = 'SuperXD/2.0 (https://github.com/huverse/SuperXD)';

const upstreamHost = (path: string): string | null => {
  if (path === searchPath || path === '/calendar' || path === '/v0/episodes' ||
      /^\/v0\/subjects\/[1-9]\d*(?:\/(?:characters|persons|subjects))?$/.test(path)) return 'api.bgm.tv';
  if (path === '/p1/trending/subjects' || path === '/p1/calendar' ||
      /^\/p1\/(?:subjects|characters)\/[1-9]\d*(?:\/comments)?$/.test(path) ||
      /^\/p1\/episodes\/[1-9]\d*\/comments$/.test(path)) return 'next.bgm.tv';
  if (/^\/pic\/(?:[\w.-]+\/)*[\w.-]+$/.test(path)) return 'lain.bgm.tv';
  return null;
};

type ForwardError = 'not_found' | 'method' | 'rate_limited' | 'invalid_search' | 'invalid_query' |
  'redirect' | 'too_large' | 'not_image' | 'timeout' | 'unreachable';

const failure = (status: number, error: ForwardError) =>
  new Response(null, { status, headers: { 'x-forward-error': error, 'cache-control': 'no-store' } });

// 限流绑定不接收 AbortSignal，超时就结束请求，迟到的许可不能触发转发。
const checkLimit = async (limiter: ForwardLimiter, key: string, signal: AbortSignal) => {
  let abort!: () => void;
  const deadline = new Promise<never>((_, reject) => {
    abort = () => reject(signal.reason);
    signal.addEventListener('abort', abort, { once: true });
  });
  try {
    return await Promise.race([limiter.limit({ key }), deadline]);
  } finally {
    signal.removeEventListener('abort', abort);
  }
};

const overflow = new Error('too_large');

// 小回复按需扩容。流式计数不信任上游的 Content-Length，读请求体和响应体共用同一个截止时间。
const readCapped = async (message: Request | Response, limit: number, signal: AbortSignal) => {
  if (Number(message.headers.get('content-length')) > limit) {
    await message.body?.cancel();
    return null;
  }
  let bytes = new Uint8Array(0);
  if (message.body == null) return bytes;
  let size = 0;
  try {
    await message.body.pipeTo(new WritableStream<Uint8Array>({
      write(chunk) {
        const end = size + chunk.byteLength;
        if (end > limit) throw overflow;
        if (end > bytes.length) {
          const next = new Uint8Array(Math.min(limit, Math.max(end, bytes.length * 2)));
          next.set(bytes);
          bytes = next;
        }
        bytes.set(chunk, size);
        size = end;
      },
    }), { signal });
  } catch (error) {
    if (error === overflow) return null;
    throw error;
  }
  return bytes.subarray(0, size);
};

const validSearch = (bytes: Uint8Array): boolean => {
  try {
    const query: unknown = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
    return query != null && typeof query === 'object' && !Array.isArray(query) &&
      Object.keys(query).every((key) => key === 'keyword' || key === 'sort' || key === 'filter');
  } catch {
    return false;
  }
};

export const handleBangumiForward = async (request: Request, env: BangumiEnv, fetcher: typeof fetch = fetch, timeoutMs = 12_000): Promise<Response> => {
  const url = new URL(request.url);
  const host = upstreamHost(url.pathname);
  if (host == null) return failure(404, 'not_found');
  const post = request.method === 'POST' && url.pathname === searchPath;
  if (request.method !== 'GET' && !post) return failure(405, 'method');
  const image = host === 'lain.bgm.tv';
  const signal = AbortSignal.timeout(timeoutMs);
  try {
    const { success } = await checkLimit(env.LIMITER, request.headers.get('cf-connecting-ip') ?? 'unknown', signal);
    if (!success) return failure(429, 'rate_limited');
    for (const key of url.searchParams.keys()) {
      if (!/^(?:limit|offset|subject_id|type|keyword|sort|q|v|\d+)$/.test(key)) return failure(400, 'invalid_query');
    }
    const headers = new Headers({ 'user-agent': userAgent, accept: image ? 'image/*' : 'application/json' });
    let body: Uint8Array<ArrayBuffer> | undefined;
    if (post) {
      const bytes = await readCapped(request, bangumiMaxSearchBytes, signal);
      if (bytes == null) return failure(413, 'too_large');
      if (!validSearch(bytes)) return failure(400, 'invalid_search');
      headers.set('content-type', 'application/json; charset=utf-8');
      body = bytes;
    }
    const upstream = await fetcher('https://' + host + url.pathname + url.search, {
      method: request.method, headers, body, redirect: 'manual', signal,
    });
    if (upstream.status >= 300 && upstream.status < 400) {
      await upstream.body?.cancel();
      return failure(502, 'redirect');
    }
    const type = upstream.headers.get('content-type')?.split(';', 1)[0].trim() ?? '';
    if (image && !/^image\/[\w.+-]+$/i.test(type)) {
      await upstream.body?.cancel();
      return failure(502, 'not_image');
    }
    const bytes = await readCapped(upstream, image ? bangumiMaxImageBytes : bangumiMaxBytes, signal);
    if (bytes == null) return failure(502, 'too_large');
    const reply = new Headers({
      'cache-control': image && upstream.ok ? 'public, max-age=86400' : 'no-store',
      'content-type': image ? type : 'application/json; charset=utf-8',
      'x-content-type-options': 'nosniff',
      'content-security-policy': "default-src 'none'; sandbox",
    });
    const retryAfter = upstream.headers.get('retry-after');
    if (retryAfter != null) reply.set('retry-after', retryAfter);
    return new Response(upstream.body == null ? null : bytes, { status: upstream.status, headers: reply });
  } catch {
    return signal.aborted ? failure(504, 'timeout') : failure(502, 'unreachable');
  }
};

export default { fetch: (request: Request, env: BangumiEnv) => handleBangumiForward(request, env) };
