// Asking the engine again and again while a view is open: what the state
// does not carry (Wi-Fi, a page being made, the self-test) is fetched this way.

import { useEffect, useRef, useState } from "preact/hooks";

export interface Polled<T> {
  data: T | null;
  /** Why the last try failed, in the engine's words; null after a good one. */
  error: string | null;
  /** Ask now, without waiting for the next turn. */
  reload: () => void;
}

/** Calls `load` now and every `every` ms while mounted (0: once), and again when `key` changes. */
export function usePoll<T>(load: () => Promise<T>, every: number, key: unknown = null): Polled<T> {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);
  const run = useRef<() => void>(() => {});
  useEffect(() => {
    let alive = true;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let busy = false;
    const go = async () => {
      if (timer) clearTimeout(timer);
      timer = null;
      if (busy) return;
      busy = true;
      try {
        const next = await load();
        if (!alive) return;
        setData(next);
        setError(null);
      } catch (e) {
        if (alive) setError(e instanceof Error ? e.message : String(e));
      } finally {
        busy = false;
        if (alive && every > 0) timer = setTimeout(() => void go(), every);
      }
    };
    run.current = () => void go();
    void go();
    return () => {
      alive = false;
      if (timer) clearTimeout(timer);
    };
  }, [key]);
  return { data, error, reload: () => run.current() };
}
