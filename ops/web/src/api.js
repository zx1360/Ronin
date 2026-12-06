// Monarch 同源 HTTP 请求与静态资源鉴权封装，bootstrap 下发的 API 密钥仅驻留内存。

import { onScopeDispose } from 'vue';

let apiKey = '';

/** 更新后续请求与资源 URL 使用的内存密钥，空值清除密钥。 */
export function setApiKey(key) {
  apiKey = (key || '').trim();
}

/** 供 <img src> 等无法附加请求头的资源拼装带密钥的 URL。 */
export function assetUrl(path) {
  if (!apiKey) return path;
  return `${path}${path.includes('?') ? '&' : '?'}api_key=${encodeURIComponent(apiKey)}`;
}

// 有响应时保留 HTTP status 与解析后的 body，供调用方判断错误码。
class ApiError extends Error {
  constructor(message, status, body) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.body = body;
  }
}

async function request(method, path, options = {}) {
  const { body, signal, timeoutMs = 60000 } = options;
  signal?.throwIfAborted();
  const multipart = body instanceof FormData;
  const headers = { Accept: 'application/json' };
  if (apiKey) headers['X-API-Key'] = apiKey;
  // FormData 的 Content-Type 由浏览器附带 boundary 生成。
  if (body !== undefined && !multipart) headers['Content-Type'] = 'application/json';

  const controller = new AbortController();
  const timer = timeoutMs > 0 ? setTimeout(() => controller.abort(), timeoutMs) : null;
  const abort = () => controller.abort();
  if (signal) {
    if (signal.aborted) controller.abort();
    else signal.addEventListener('abort', abort, { once: true });
  }

  let response, text;
  try {
    response = await fetch(path, {
      method,
      headers,
      body: body === undefined ? undefined : multipart ? body : JSON.stringify(body),
      signal: controller.signal,
      cache: 'no-store',
    });
    text = await response.text();
  } catch (error) {
    // 调用方取消按 AbortError 传播，内部超时归为 ApiError。
    if (signal?.aborted) throw new DOMException('请求已取消', 'AbortError');
    throw new ApiError(error.name === 'AbortError' ? '请求超时或已取消' : `网络请求失败: ${error.message}`);
  } finally {
    if (timer) clearTimeout(timer);
    signal?.removeEventListener('abort', abort);
  }

  let payload = null;
  if (text) {
    try {
      payload = JSON.parse(text);
    } catch {
      payload = null;
    }
  }

  if (!response.ok) {
    const detail = payload && typeof payload.error === 'string' ? `: ${payload.error}` : '';
    const hint = response.status === 401 ? '（API 密钥缺失或失效）' : '';
    throw new ApiError(`HTTP ${response.status}${detail}${hint}`, response.status, payload);
  }

  if (payload === null || typeof payload !== 'object') {
    throw new ApiError('服务器未返回有效 JSON 数据', response.status, payload);
  }
  // HTTP 成功仍可能返回业务失败，调用方统一走异常分支。
  if (payload.ok === false) {
    throw new ApiError(payload.error || '操作失败', response.status, payload);
  }
  return payload;
}

function createApi(signal) {
  const send = (method, path, options = {}) => request(method, path, {
    ...options,
    signal: signal && options.signal ? AbortSignal.any([signal, options.signal]) : signal || options.signal,
  });
  return {
    signal,
    get: (path, options) => send('GET', path, options),
    // POST、PUT、PATCH 缺省请求体统一发送 JSON 空对象 {}。
    post: (path, body, options) => send('POST', path, { ...options, body: body ?? {} }),
    put: (path, body, options) => send('PUT', path, { ...options, body: body ?? {} }),
    patch: (path, body, options) => send('PATCH', path, { ...options, body: body ?? {} }),
    del: (path, options) => send('DELETE', path, options),
  };
}

/** 供 bootstrap 使用的默认客户端，也是 saveSettings 与 revealMedia 未传客户端时的回退，无作用域取消信号。 */
export const api = createApi();

/** 返回绑定当前组件/Effect 作用域的客户端，卸载时自动中止所有在途请求。 */
export function useApi() {
  const controller = new AbortController();
  onScopeDispose(() => controller.abort());
  return createApi(controller.signal);
}
