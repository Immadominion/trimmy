/** Solana's answer when the node asked has not reached `minContextSlot` yet. */
const MIN_CONTEXT_SLOT_NOT_REACHED = -32016;
/** Refusals are a few hundred bytes; anything larger is a real answer. */
const MAX_REFUSAL_BYTES = 2_048;
const WAITS_MS = [250, 400, 600, 900];

function pause(ms: number, signal: AbortSignal | null | undefined): Promise<void> {
  return new Promise(resolve => {
    const done = () => { clearTimeout(timer); signal?.removeEventListener('abort', done); resolve(); };
    const timer = setTimeout(done, ms);
    if (signal?.aborted) done(); else signal?.addEventListener('abort', done, {once: true});
  });
}

async function isBehind(response: Response): Promise<boolean> {
  if (!response.body) return false;
  const reader = response.body.getReader(), chunks: Uint8Array[] = [];
  let size = 0;
  try {
    for (;;) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > MAX_REFUSAL_BYTES) return false;
      chunks.push(part.value);
    }
    const payload: unknown = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    const error = payload !== null && typeof payload === 'object' ? (payload as {error?: unknown}).error : undefined;
    return error !== null && typeof error === 'object' && (error as {code?: unknown}).code === MIN_CONTEXT_SLOT_NOT_REACHED;
  } catch { return false; } finally { void reader.cancel().catch(() => undefined); }
}

/** A provider's nodes are often a slot or two apart, so a read that must be at
 * least as new as the last one can reach a node that is briefly behind. Asks
 * again for a moment before passing the refusal on. Only reads that carry
 * `minContextSlot` are repeated; anything that sends a transaction never is. */
export function waitForContextSlot(fetcher: typeof fetch, wait: typeof pause = pause): typeof fetch {
  return async (url, init) => {
    let response = await fetcher(url, init);
    if (typeof init?.body !== 'string' || !init.body.includes('"minContextSlot"') || init.body.includes('"sendTransaction"')) return response;
    for (const ms of WAITS_MS) {
      if (!await isBehind(response.clone()) || init.signal?.aborted) return response;
      await wait(ms, init.signal);
      if (init.signal?.aborted) return response;
      void response.body?.cancel().catch(() => undefined);
      response = await fetcher(url, init);
    }
    return response;
  };
}
