// Small pieces every view uses, in the chosen look's own markup (see
// theme/look-b.css): painted icons, a board in its bezel, a screen picture.

import type { TargetedPointerEvent } from "preact";
import { useEffect, useRef } from "preact/hooks";
import bezel from "../assets/img/bezel.png";
import { surfaceCanvas, watchSurface } from "../app/surfaces";

/** A painted icon, tinted with the text colour: `<Icon name="usb" size={16} />`. */
export function Icon(props: { name: string; size?: 12 | 14 | 16 | 20 | 24; turn?: 90 | 180 | 270 }) {
  const size = props.size ? ` s${props.size}` : "";
  const turn = props.turn ? ` r${props.turn}` : "";
  return <i class={`ic i-${props.name}${size}${turn}`} />;
}

export function Dot(props: { tone?: "att" | "off"; style?: string }) {
  return <i class={`dot${props.tone ? ` ${props.tone}` : ""}`} style={props.style} />;
}

/** The live picture of a board, copied from its surface whenever that changes. */
export function LiveCanvas(props: { board: string }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const paint = () => {
      const canvas = ref.current;
      const source = surfaceCanvas(props.board);
      if (!canvas) return;
      if (!source) {
        canvas.width = 0;
        return;
      }
      if (canvas.width !== source.width || canvas.height !== source.height) {
        canvas.width = source.width;
        canvas.height = source.height;
      }
      canvas.getContext("2d")?.drawImage(source, 0, 0);
    };
    paint();
    return watchSurface(props.board, paint);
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
export function BoardPicture(props: { width: number; board?: string; src?: string; style?: string; screenStyle?: string; onTouch?: (touch: TouchPoint) => void }) {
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
    <div class="board" style={`width:${props.width}px;${props.style ?? ""}`}>
      <img class="bz" src={bezel} alt="" draggable={false} />
      <div
        class={`sc${props.onTouch ? " touch" : ""}`}
        style={props.screenStyle}
        onPointerDown={touch("down")}
        onPointerMove={touch("move")}
        onPointerUp={touch("up")}
        onPointerCancel={touch("up")}
      >
        {props.board ? <LiveCanvas board={props.board} /> : props.src ? <img src={props.src} alt="" draggable={false} /> : null}
      </div>
    </div>
  );
}

/** A screen without its bezel, as in the page picker and the tray. */
export function ScreenPicture(props: { width: number; board?: string; src?: string | null }) {
  return (
    <div class="scr" style={`width:${props.width}px`}>
      {props.board ? <LiveCanvas board={props.board} /> : props.src ? <img src={props.src} alt="" draggable={false} /> : null}
    </div>
  );
}

/** "4 min", "1 min", "40 s": how long something has waited. */
export function waited(seconds: number): string {
  if (seconds < 60) return `${Math.max(0, Math.round(seconds))} s`;
  if (seconds < 3600) return `${Math.floor(seconds / 60)} min`;
  return `${Math.floor(seconds / 3600)} h`;
}
