import worker, {
  bangumiMaxBytes, bangumiMaxImageBytes, bangumiMaxSearchBytes, handleBangumiForward,
} from '../edge/bangumi_forward';

const env = { LIMITER: { limit: async () => ({ success: true }) } };
const ask = (path: string, init?: RequestInit) => new Request('https://edge.example.net' + path, init);
const search = (body: string) => ask('/v0/search/subjects', { method: 'POST', body, headers: { 'content-type': 'application/json' } });

const recorder = (reply: () => Response = () => Response.json([])) => {
  const seen: Request[] = [];
  const fetcher: typeof fetch = async (input, init) => {
    seen.push(new Request(input, init));
    return reply();
  };
  return { seen, fetcher };
};

const expectFailure = (reply: Response, status: number, error: string) => {
  expect(reply.status).toBe(status);
  expect(reply.headers.get('x-forward-error')).toBe(error);
  expect(reply.headers.get('cache-control')).toBe('no-store');
  expect(reply.body).toBeNull();
};

describe('Bangumi 公开目录境外转发', () => {
  it.each([
    ['/v0/search/subjects?keyword=%E5%90%88%E6%88%90&limit=30&offset=20', 'api.bgm.tv'],
    ['/calendar', 'api.bgm.tv'],
    ['/p1/trending/subjects?type=2&limit=24&offset=0', 'next.bgm.tv'],
    ['/p1/calendar', 'next.bgm.tv'],
    ['/p1/subjects/12', 'next.bgm.tv'],
    ['/p1/subjects/12/comments?limit=20&offset=5', 'next.bgm.tv'],
    ['/p1/characters/13', 'next.bgm.tv'],
    ['/p1/characters/13/comments', 'next.bgm.tv'],
    ['/p1/episodes/14/comments', 'next.bgm.tv'],
    ['/v0/episodes?subject_id=12&limit=100&offset=0&type=0', 'api.bgm.tv'],
    ['/v0/subjects/12', 'api.bgm.tv'],
    ['/v0/subjects/12/characters', 'api.bgm.tv'],
    ['/v0/subjects/12/persons', 'api.bgm.tv'],
    ['/v0/subjects/12/subjects', 'api.bgm.tv'],
  ])('GET %s 只发往 %s', async (path, host) => {
    const { seen, fetcher } = recorder();
    const reply = await handleBangumiForward(ask(path), env, fetcher);
    expect(reply.status).toBe(200);
    expect(await reply.json()).toEqual([]);
    expect(reply.headers.get('cache-control')).toBe('no-store');
    expect(seen).toHaveLength(1);
    expect(seen[0].url).toBe('https://' + host + path);
    expect(seen[0].method).toBe('GET');
    expect(seen[0].redirect).toBe('manual');
  });

  it('只向搜索接口转一次 POST，保留检索条件，双向重建头且不传客户端凭据、来源和 IP', async () => {
    const body = JSON.stringify({ keyword: '合成', filter: { type: [2], tag: ['测试'] }, sort: 'heat' });
    const request = ask('/v0/search/subjects?limit=24&offset=0', {
      method: 'POST', body,
      headers: {
        'content-type': 'application/json; charset=utf-8', 'user-agent': 'private-device',
        authorization: 'Bearer example', cookie: 'session=example', origin: 'https://client.example',
        referer: 'https://client.example/', 'cf-connecting-ip': '203.0.113.9', 'x-forwarded-for': '203.0.113.9',
        forwarded: 'for=203.0.113.9', 'x-real-ip': '203.0.113.9',
      },
    });
    const { seen, fetcher } = recorder(() => Response.json({ data: [] }, { headers: { 'set-cookie': 'x=1', 'x-forward-error': 'spoof' } }));
    const reply = await handleBangumiForward(request, env, fetcher);
    expect(reply.status).toBe(200);
    expect(reply.headers.get('set-cookie')).toBeNull();
    expect(reply.headers.get('x-forward-error')).toBeNull();
    expect(seen).toHaveLength(1);
    expect(seen[0].url).toBe('https://api.bgm.tv/v0/search/subjects?limit=24&offset=0');
    expect(seen[0].method).toBe('POST');
    expect(await seen[0].text()).toBe(body);
    expect([...seen[0].headers.keys()].sort()).toEqual(['accept', 'content-type', 'user-agent']);
    expect(seen[0].headers.get('user-agent')).toContain('SuperXD');
    expect(seen[0].headers.get('content-type')).toContain('application/json');
  });

  it('拒绝账户、写入、畸形 ID、路径拼接、编码分隔符与其他转发入口', async () => {
    const { seen, fetcher } = recorder();
    for (const path of [
      '/v0/me', '/oauth/access_token', '/v0/users/42/collections/1', '/p1/episodes/1', '/p1/calendar/',
      '/v0/subjects/-1', '/p1/subjects/0', '/p1/subjects/1x', '/v0/subjects/1/comments',
      '/v0/subjects/1/subjects/2', '/v0/subjects/1%2fcharacters', '/pic/', '/pic//evil.example/x',
      '/pic/%2f%2fevil.example/x', '/v1/forward?u=https://evil.example', '//evil.example/calendar',
    ]) {
      expectFailure(await handleBangumiForward(ask(path), env, fetcher), 404, 'not_found');
    }
    for (const [path, method] of [
      ['/calendar', 'POST'], ['/p1/subjects/1/comments', 'POST'], ['/pic/a.jpg', 'HEAD'],
      ['/v0/search/subjects', 'PUT'], ['/v0/subjects/1', 'DELETE'],
    ]) {
      expectFailure(await handleBangumiForward(ask(path, { method }), env, fetcher), 405, 'method');
    }
    expect(seen).toHaveLength(0);
    expectFailure(await worker.fetch(ask('/'), env), 404, 'not_found');
  });

  it('仅在限流绑定内使用客户端地址，配额耗尽不读体、不转发', async () => {
    const { seen, fetcher } = recorder();
    const limit = vi.fn(async (_options: { key: string }) => ({ success: false }));
    const request = search('{}');
    request.headers.set('cf-connecting-ip', '203.0.113.9');
    request.headers.set('x-forwarded-for', '203.0.113.1');
    expectFailure(await handleBangumiForward(request, { LIMITER: { limit } }, fetcher), 429, 'rate_limited');
    expect(limit).toHaveBeenCalledWith({ key: '203.0.113.9' });
    expect(request.bodyUsed).toBe(false);
    expect(seen).toHaveLength(0);
  });

  it('限流不可用时不发出请求，不能用查询串传授权信息或指定转发目标', async () => {
    const { seen, fetcher } = recorder();
    const broken = { LIMITER: { limit: async () => { throw new Error('unavailable'); } } };
    expectFailure(await handleBangumiForward(ask('/calendar'), broken, fetcher), 502, 'unreachable');
    for (const path of ['/calendar?access_token=example', '/p1/calendar?%61uthorization=test', '/pic/a?url=https://other.example/']) {
      expectFailure(await handleBangumiForward(ask(path), env, fetcher), 400, 'invalid_query');
    }
    expect(seen).toHaveLength(0);
  });

  it('搜索体按声明和实际字节分别限量，畸形 JSON 不到上游', async () => {
    const { seen, fetcher } = recorder();
    const declared = search('{}');
    declared.headers.set('content-length', String(bangumiMaxSearchBytes + 1));
    expectFailure(await handleBangumiForward(declared, env, fetcher), 413, 'too_large');
    const streamed = search(JSON.stringify({ keyword: '合'.repeat(bangumiMaxSearchBytes / 2) }));
    expectFailure(await handleBangumiForward(streamed, env, fetcher), 413, 'too_large');
    for (const body of ['<html>', 'null', '[]', '{"access_token":"example"}']) {
      expectFailure(await handleBangumiForward(search(body), env, fetcher), 400, 'invalid_search');
    }
    expect(seen).toHaveLength(0);
  });

  it('图片锁定 lain.bgm.tv，成功只给图片缓存一天，错误响应不缓存', async () => {
    const path = '/pic/cover/l/12/34/5678_example.jpg';
    const { seen, fetcher } = recorder(() => new Response(new Uint8Array([1, 2, 3]), { headers: { 'content-type': 'image/jpeg', 'set-cookie': 'x=1' } }));
    const reply = await handleBangumiForward(ask(path), env, fetcher);
    expect(seen.map((r) => r.url)).toEqual(['https://lain.bgm.tv' + path]);
    expect(reply.status).toBe(200);
    expect(reply.headers.get('content-type')).toBe('image/jpeg');
    expect(reply.headers.get('cache-control')).toBe('public, max-age=86400');
    expect(reply.headers.get('set-cookie')).toBeNull();
    expect(new Uint8Array(await reply.arrayBuffer())).toEqual(new Uint8Array([1, 2, 3]));
    const missing = recorder(() => new Response(null, { status: 404, headers: { 'content-type': 'image/png' } }));
    const failed = await handleBangumiForward(ask(path), env, missing.fetcher);
    expect(failed.status).toBe(404);
    expect(failed.headers.get('cache-control')).toBe('no-store');
    for (const type of ['', 'text/html', 'image/', 'image/jpeg, text/html']) {
      const bad = recorder(() => new Response('bad', { headers: { 'content-type': type } }));
      expectFailure(await handleBangumiForward(ask(path), env, bad.fetcher), 502, 'not_image');
    }
  });

  it('拒绝上游重定向且停止读体，不让客户端或 Worker 继续跟随', async () => {
    for (const path of ['/calendar', '/pic/a.jpg']) {
      const cancel = vi.fn();
      const { seen, fetcher } = recorder(() => new Response(new ReadableStream({ cancel }), {
        status: 302, headers: { location: 'https://evil.example/' },
      }));
      const reply = await handleBangumiForward(ask(path), env, fetcher);
      expectFailure(reply, 502, 'redirect');
      expect(reply.headers.get('location')).toBeNull();
      expect(seen).toHaveLength(1);
      expect(cancel).toHaveBeenCalledOnce();
    }
  });

  it('保留上游状态和 Retry-After，不把上游错误当成本地故障', async () => {
    const { fetcher } = recorder(() => new Response('busy', { status: 429, headers: { 'retry-after': '30' } }));
    const reply = await handleBangumiForward(ask('/calendar'), env, fetcher);
    expect(reply.status).toBe(429);
    expect(reply.headers.get('x-forward-error')).toBeNull();
    expect(reply.headers.get('retry-after')).toBe('30');
    expect(await reply.text()).toBe('busy');
  });

  it('目录和图片分别限制声明、流式累计大小，刚好等于上限可读', async () => {
    for (const [path, limit, type] of [['/calendar', bangumiMaxBytes, 'application/json'], ['/pic/a.jpg', bangumiMaxImageBytes, 'image/jpeg']] as const) {
      const reply = (body: ConstructorParameters<typeof Response>[0], headers: Record<string, string> = {}) => handleBangumiForward(ask(path), env,
        recorder(() => new Response(body, { headers: { 'content-type': type, ...headers } })).fetcher);
      expectFailure(await reply('x', { 'content-length': String(limit + 1) }), 502, 'too_large');
      const cancel = vi.fn();
      expectFailure(await reply(new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(new Uint8Array(limit));
          controller.enqueue(new Uint8Array(1));
        },
        cancel,
      })), 502, 'too_large');
      expect(cancel).toHaveBeenCalledOnce();
      expect((await (await reply(new Uint8Array(limit))).arrayBuffer()).byteLength).toBe(limit);
    }
  });

  it('网络异常不输出日志，超时包括等响应头与读取正文', async () => {
    const log = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const down: typeof fetch = async () => { throw new Error('offline'); };
      expectFailure(await handleBangumiForward(ask('/calendar'), env, down), 502, 'unreachable');
      expect(log).not.toHaveBeenCalled();
      const hanging: typeof fetch = (_input, init) => new Promise((_resolve, reject) => init?.signal?.addEventListener('abort', () => reject(init.signal?.reason)));
      expectFailure(await handleBangumiForward(ask('/calendar'), env, hanging, 20), 504, 'timeout');
      const cancel = vi.fn();
      const slow = recorder(() => new Response(new ReadableStream({ cancel })));
      expectFailure(await handleBangumiForward(ask('/calendar'), env, slow.fetcher, 20), 504, 'timeout');
      expect(cancel).toHaveBeenCalledOnce();
    } finally {
      log.mockRestore();
    }
  });

  it('限流等待也有截止时间，过期后不接着访问上游', async () => {
    const { seen, fetcher } = recorder();
    const waiting = { LIMITER: { limit: async () => {
      await new Promise((resolve) => setTimeout(resolve, 60));
      return { success: true };
    } } };
    expectFailure(await handleBangumiForward(ask('/calendar'), waiting, fetcher, 10), 504, 'timeout');
    await new Promise((resolve) => setTimeout(resolve, 80));
    expect(seen).toHaveLength(0);
  });
});
