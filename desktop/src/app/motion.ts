// How things move. One small system (MOTION.md): a few durations, three
// curves, and four helpers the views share. Everything animates transform
// and opacity only, through the Web Animations API, so nothing is left on an
// element afterwards and the resting state is always the plain layout.
//
// With `prefers-reduced-motion` nothing here plays: changes simply happen.

import type { RefObject } from "preact";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";

/** Durations in milliseconds. The same numbers are in theme/motion.css as `--t-*`. */
export const T = {
  /** A control going down under the pointer. */
  press: 90,
  /** Hover, focus, a control coming back up, a light changing. */
  quick: 140,
  /** Something that travels: the rail marker, a row closing a gap, a toggle. */
  move: 240,
  /** A card or row arriving. */
  enter: 320,
  /** A card or row leaving. */
  leave: 200,
  /** A board's screen coming up or going dark; a ring leaving a light. */
  slow: 600,
  /** How long an answered request stays, saying what was answered, before it closes. */
  hold: 900,
} as const;

/** Curves. `out`: arrives fast and settles, no overshoot. `in`: leaves. `travel`: between two places. */
export const E = {
  out: "cubic-bezier(.2,.8,.2,1)",
  in: "cubic-bezier(.5,0,.9,.4)",
  travel: "cubic-bezier(.6,0,.2,1)",
} as const;

const query = typeof matchMedia === "function" ? matchMedia("(prefers-reduced-motion: reduce)") : null;

/** True when the user asked for less motion. */
export function still(): boolean {
  return query?.matches ?? false;
}

/** Plays an animation unless motion is off. */
export function play(element: Element | null | undefined, frames: Keyframe[], options: KeyframeAnimationOptions): Animation | null {
  if (!element || still() || typeof element.animate !== "function") return null;
  try {
    return element.animate(frames, { fill: "none", ...options });
  } catch {
    // An engine that cannot animate this (a pseudo-element, say) shows the change at once.
    return null;
  }
}

/** A card or row arriving: up 8 px out of nothing. */
export function enter(element: Element | null, delay = 0): void {
  play(element, [{ opacity: 0, transform: "translateY(8px)" }, { opacity: 1, transform: "none" }], { duration: T.enter, easing: E.out, delay, fill: "backwards" });
}

/**
 * A view that was just gone to: its title first, then its columns, each a
 * moment after the one before. Put the ref on the element that holds the view
 * and name what makes it another view.
 */
export function useArrival<N extends HTMLElement>(view: unknown): RefObject<N | null> {
  const ref = useRef<N>(null);
  useLayoutEffect(() => {
    const root = ref.current;
    if (!root || still()) return;
    const parts: Element[] = [];
    for (const child of Array.from(root.children)) {
      if (child.classList.contains("cols")) parts.push(...Array.from(child.children));
      else parts.push(child);
    }
    parts.forEach((part, index) => enter(part, 50 * index));
  }, [view]);
  return ref;
}

/** A value that changed: the new one rolls in from below. Works on any element; an inline one only fades. */
export function tick(element: Element | null): void {
  play(element, [{ opacity: 0.1, transform: "translateY(45%)" }, { opacity: 1, transform: "none" }], { duration: T.move, easing: E.out });
}

/** Rolls the element in whenever `value` changes after the first render. */
export function useTick<N extends HTMLElement>(value: unknown): RefObject<N | null> {
  const ref = useRef<N>(null);
  const last = useRef(value);
  useLayoutEffect(() => {
    if (last.current === value) return;
    last.current = value;
    tick(ref.current);
  }, [value]);
  return ref;
}

interface Seen {
  node: HTMLElement;
  left: number;
  top: number;
  width: number;
  height: number;
}

/**
 * Children that arrive, leave and change places, for a list the engine
 * rewrites: give each direct child a `data-flow` key and put the returned ref
 * on their parent (which must be `position: relative`).
 *
 * - A child that is new comes in (`enter`).
 * - A child that moved slides from where it was.
 * - A child that is gone stays for a moment where it was, fading, on top of
 *   the list; what was below it slides up meanwhile.
 *
 * `intro` also brings the children in one after another on the first render.
 */
export function useFlow<N extends HTMLElement>(options: { intro?: boolean } = {}): RefObject<N | null> {
  const ref = useRef<N>(null);
  const seen = useRef<Map<string, Seen>>(new Map());
  const first = useRef(true);

  // Before this render touches the list: where everything is now.
  const parent = ref.current;
  if (parent && !still()) {
    const box = parent.getBoundingClientRect();
    const next = new Map<string, Seen>();
    for (const node of Array.from(parent.children) as HTMLElement[]) {
      const key = node.dataset.flow;
      if (!key || node.dataset.ghost) continue;
      const r = node.getBoundingClientRect();
      next.set(key, { node, left: r.left - box.left, top: r.top - box.top, width: r.width, height: r.height });
    }
    seen.current = next;
  }

  useLayoutEffect(() => {
    const list = ref.current;
    if (!list) return;
    const was = seen.current;
    const intro = first.current;
    first.current = false;
    if (still()) return;
    const box = list.getBoundingClientRect();
    const here = new Set<string>();
    let order = 0;
    let moved = false;
    const arriving: HTMLElement[] = [];
    for (const node of Array.from(list.children) as HTMLElement[]) {
      const key = node.dataset.flow;
      if (!key || node.dataset.ghost) continue;
      here.add(key);
      const before = was.get(key);
      if (!before) {
        if (!intro) arriving.push(node);
        else if (options.intro) enter(node, 40 * order);
        order += 1;
        continue;
      }
      const r = node.getBoundingClientRect();
      const dx = before.left - (r.left - box.left);
      const dy = before.top - (r.top - box.top);
      if (Math.abs(dx) > 0.5 || Math.abs(dy) > 0.5) {
        moved = true;
        play(node, [{ transform: `translate(${dx}px,${dy}px)` }, { transform: "none" }], { duration: T.move, easing: E.travel });
      }
    }
    // What arrives waits until what makes room for it is mostly out of the way.
    for (const node of arriving) enter(node, moved ? T.move * 0.55 : 0);
    for (const [key, before] of was) {
      if (here.has(key) || before.node.isConnected) continue;
      // The node the list let go of becomes its own ghost: same pixels, live canvases included.
      const ghost = before.node;
      ghost.dataset.ghost = "1";
      ghost.setAttribute("aria-hidden", "true");
      ghost.inert = true;
      Object.assign(ghost.style, { position: "absolute", left: `${before.left}px`, top: `${before.top}px`, width: `${before.width}px`, height: `${before.height}px`, margin: "0", pointerEvents: "none", zIndex: "-1" });
      list.appendChild(ghost);
      // Under what stays, and gone before what moves up reaches it.
      const gone = play(ghost, [{ opacity: 1, transform: "none" }, { opacity: 0, transform: "scale(.985)" }], { duration: T.leave, easing: E.out, fill: "forwards" });
      if (gone) gone.onfinish = gone.oncancel = () => ghost.remove();
      else ghost.remove();
    }
  });
  return ref;
}

/** Plays `frames` on the element once each time `value` changes after the first render (a light that answers a change). */
export function usePulse<N extends HTMLElement>(value: unknown, frames: Keyframe[], options: KeyframeAnimationOptions): RefObject<N | null> {
  const ref = useRef<N>(null);
  const last = useRef(value);
  useLayoutEffect(() => {
    if (last.current === value) return;
    last.current = value;
    play(ref.current, frames, options);
  }, [value]);
  return ref;
}

/**
 * A marker that travels: put the ref on the container; whenever `active`
 * changes, the marker of the child that now matches `selector` (drawn by its
 * pseudo-elements) starts where the last one was and moves into place. The
 * pseudo-elements need `transform-origin: 0 0`.
 */
export function useMarker<N extends HTMLElement>(active: unknown, selector = ".on", pseudos: string[] = ["::before", "::after"]): RefObject<N | null> {
  const ref = useRef<N>(null);
  const lastRect = useRef<DOMRect | null>(null);
  const lastActive = useRef(active);
  useLayoutEffect(() => {
    const on = ref.current?.querySelector<HTMLElement>(selector) ?? null;
    const now = on?.getBoundingClientRect() ?? null;
    const was = lastRect.current;
    lastRect.current = now;
    if (lastActive.current === active) return;
    lastActive.current = active;
    if (!on || !now || !was || now.width === 0 || now.height === 0) return;
    const from = `translate(${was.left - now.left}px,${was.top - now.top}px) scale(${was.width / now.width},${was.height / now.height})`;
    for (const pseudoElement of pseudos) play(on, [{ transform: from }, { transform: "none" }], { duration: T.move, easing: E.travel, pseudoElement });
  });
  return ref;
}

/** Something in a list that the user answered, kept for a moment after the engine let go of it. */
export interface Held<I, M> {
  item: I;
  /** What the user answered, while it is held; null for everything else. */
  mark: M | null;
}

/**
 * Keeps what the user just answered in its list for `T.hold`, marked with the
 * answer, so the list can say "Allowed" where the request was before it closes.
 * `hold(key, mark)` when the answer is given; `release(key)` if it failed.
 */
export function useHold<I, M>(items: I[], keyOf: (item: I) => string): { list: Held<I, M>[]; hold: (key: string, mark: M) => void; release: (key: string) => void } {
  const [marks, setMarks] = useState<Record<string, { mark: M; item: I; index: number }>>({});
  const timers = useRef<Set<ReturnType<typeof setTimeout>>>(new Set());
  useEffect(() => () => timers.current.forEach(clearTimeout), []);
  const release = (key: string) =>
    setMarks((all) => {
      if (!(key in all)) return all;
      const next = { ...all };
      delete next[key];
      return next;
    });
  const hold = (key: string, mark: M) => {
    const index = items.findIndex((item) => keyOf(item) === key);
    if (index < 0) return;
    setMarks((all) => ({ ...all, [key]: { mark, item: items[index]!, index } }));
    const timer = setTimeout(() => {
      timers.current.delete(timer);
      release(key);
    }, T.hold);
    timers.current.add(timer);
  };
  const list: Held<I, M>[] = items.map((item) => ({ item, mark: marks[keyOf(item)]?.mark ?? null }));
  const present = new Set(items.map(keyOf));
  for (const [key, held] of Object.entries(marks).sort((a, b) => a[1].index - b[1].index)) {
    if (!present.has(key)) list.splice(Math.min(held.index, list.length), 0, { item: held.item, mark: held.mark });
  }
  return { list, hold, release };
}
