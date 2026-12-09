// Small pieces every view uses, in the chosen look's own markup (see
// theme/look-b.css): painted icons, a board in its bezel, a screen picture.

import type { TargetedPointerEvent } from "preact";
import { useEffect, useRef, useState } from "preact/hooks";
import bezel from "../assets/img/bezel.png";
import { E, T, usePulse, useTick } from "../app/motion";
import { surfaceCanvas, watchSurface } from "../app/surfaces";
import type { Board } from "../engine/protocol";

/** A painted icon, tinted with the text colour: `<Icon name="usb" size={16} />`. */
export function Icon(props: { name: string; size?: 12 | 14 | 16 | 20 | 24; turn?: 90 | 180 | 270 }) {
  const size = props.size ? ` s${props.size}` : "";
  const turn = props.turn ? ` r${props.turn}` : "";
  return <i class={`ic i-${props.name}${size}${turn}`} />;
}

/**
 * A link inside a sentence. It is an inline element, not a button, so the
 * words around it are set exactly as running text; it still works from the
 * keyboard like a button.
 */
export function TextLink(props: { class?: string; title?: string; action?: string; onClick: () => void; children: preact.ComponentChildren }) {
  return (
    <a
      class={props.class ?? "lnk"}
      href="#"
      role="button"
      title={props.title}
      data-action={props.action}
      draggable={false}
      onClick={(event) => {
        event.preventDefault();
        props.onClick();
      }}
      onKeyDown={(event) => {
        if (event.key === " ") {
          event.preventDefault();
          props.onClick();
        }
      }}
    >
      {props.children}
    </a>
  );
}

/** A number or a short line that rolls over when it changes. */
export function Tick(props: { value: string | number; class?: string; style?: string }) {
  const ref = useTick<HTMLSpanElement>(props.value);
  return (
    <span ref={ref} class={props.class} style={props.style}>
      {props.value}
    </span>
  );
}

/** A light. `ping` lets one ring leave it every few seconds: it asks for something. */
export function Dot(props: { tone?: "att" | "off"; style?: string; ping?: boolean }) {
  return <i class={`dot${props.tone ? ` ${props.tone}` : ""}${props.ping ? " ping" : ""}`} style={props.style} />;
}

/** The light of a board: lit when it is live, hollow when it is away, amber when it is broken. One ring leaves it when it comes to life. */
export function StatusDot(props: { status: Board["status"]; style?: string }) {
  const { status } = props;
  const [ring, setRing] = useState(false);
  const last = useRef(status);
  useEffect(() => {
    const was = last.current;
    last.current = status;
    if (was === status || status !== "live") return;
    setRing(true);
    const timer = setTimeout(() => setRing(false), T.slow);
    return () => clearTimeout(timer);
  }, [status]);
  const tone = status === "live" ? "" : status === "failed" ? " att" : " off";
  return <i class={`dot${tone}${status === "connecting" || status === "flashing" ? " ping" : ring ? " ring" : ""}`} style={props.style} />;
}

/** The class that dims a screen whose board is away or not there yet. */
export function screenClass(status?: Board["status"]): string {
  if (!status || status === "live") return "";
  return status === "connecting" || status === "flashing" ? " wait" : " away";
}

/**
 * The live picture of a board, copied from its surface whenever that changes.
 * The canvas has one pixel per device pixel of its box and the picture is
 * scaled into it with the browser's best filter, so a small mirror is as
 * clean as a scaled image would be, at any window size and display scale.
 */
export function LiveCanvas(props: { board: string; page?: string | null }) {
  // A board that turns to another page: its picture comes up again, like the panel does.
  const ref = usePulse<HTMLCanvasElement>(props.page, [{ opacity: 0.3 }, { opacity: 1 }], { duration: T.move, easing: E.out });
  useEffect(() => {
    const canvas = ref.current;
    if (!canvas) return;
    let width = 0;
    let height = 0;
    const paint = () => {
      const source = surfaceCanvas(props.board);
      if (!source || width === 0) {
        canvas.width = 0;
        canvas.classList.remove("has");
        return;
      }
      if (canvas.width !== width || canvas.height !== height) {
        canvas.width = width;
        canvas.height = height;
      }
      const context = canvas.getContext("2d");
      if (!context) return;
      context.imageSmoothingEnabled = true;
      context.imageSmoothingQuality = "high";
      context.drawImage(source, 0, 0, source.width, source.height, 0, 0, width, height);
      canvas.dataset.picture = `${source.width}x${source.height}`;
      canvas.classList.add("has");
    };
    const sized = new ResizeObserver((entries) => {
      const entry = entries[entries.length - 1];
      const box = entry?.devicePixelContentBoxSize?.[0];
      const ratio = window.devicePixelRatio || 1;
      const w = Math.max(1, Math.round(box ? box.inlineSize : (entry?.contentRect.width ?? 0) * ratio));
      const h = Math.max(1, Math.round(box ? box.blockSize : (entry?.contentRect.height ?? 0) * ratio));
      if (w === width && h === height) return;
      width = w;
      height = h;
      paint();
    });
    try {
      sized.observe(canvas, { box: "device-pixel-content-box" });
    } catch {
      // WebKit has no device-pixel box; the content box times the scale is close enough.
      sized.observe(canvas);
    }
    const stop = watchSurface(props.board, paint);
    return () => {
      sized.disconnect();
      stop();
    };
  }, [props.board]);
  return <canvas ref={ref} data-board={props.board} />;
}

export interface TouchPoint {
  phase: "down" | "move" | "up";
  /** In board pixels, 0..1 of the screen each way. */
  x: number;
  y: number;
}

/**
 * A board in its painted bezel. With `board` the screen is live; with `src`
 * it is a still picture. `onTouch` makes the screen a touch surface.
 */
export function BoardPicture(props: { width?: number; board?: string; page?: string | null; status?: Board["status"]; src?: string; style?: string; pictureStyle?: string; onTouch?: (touch: TouchPoint) => void }) {
  const down = useRef(false);
  const touch = (phase: TouchPoint["phase"]) => (event: TargetedPointerEvent<HTMLDivElement>) => {
    if (!props.onTouch) return;
    if (phase === "move" && !down.current) return;
    const box = event.currentTarget.getBoundingClientRect();
    const x = Math.max(0, Math.min(1, (event.clientX - box.left) / box.width));
    const y = Math.max(0, Math.min(1, (event.clientY - box.top) / box.height));
    if (phase === "down") {
      down.current = true;
      event.currentTarget.setPointerCapture(event.pointerId);
    }
    if (phase === "up") {
      if (!down.current) return;
      down.current = false;
    }
    props.onTouch({ phase, x, y });
  };
  return (
    <div class={`board${screenClass(props.status)}`} style={`${props.width ? `width:${props.width}px;max-width:100%;` : ""}${props.style ?? ""}`}>
      <img class="bz" src={bezel} alt="" draggable={false} />
      <div
        class={`sc${props.onTouch ? " touch" : ""}`}
        onPointerDown={touch("down")}
        onPointerMove={touch("move")}
        onPointerUp={touch("up")}
        onPointerCancel={touch("up")}
      >
        {props.board ? <LiveCanvas board={props.board} page={props.page} /> : props.src ? <img src={props.src} alt="" style={props.pictureStyle} draggable={false} /> : null}
      </div>
    </div>
  );
}

/** A screen without its bezel, as in the page picker and the tray. */
export function ScreenPicture(props: { width?: number; board?: string; page?: string | null; status?: Board["status"]; src?: string | null }) {
  return (
    <div class={`scr${screenClass(props.status)}`} style={props.width ? `width:${props.width}px` : undefined}>
      {props.board ? <LiveCanvas board={props.board} page={props.page} /> : props.src ? <img src={props.src} alt="" draggable={false} /> : null}
    </div>
  );
}

/** "4 min", "1 min", "40 s": how long something has waited. */
export function waited(seconds: number): string {
  if (seconds < 60) return `${Math.max(0, Math.round(seconds))} s`;
  if (seconds < 3600) return `${Math.floor(seconds / 60)} min`;
  return `${Math.floor(seconds / 3600)} h`;
}
