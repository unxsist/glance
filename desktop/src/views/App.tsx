import { connected } from "../app/session";
import { Connect } from "./Connect";
import { Shell } from "./Shell";

export function App() {
  return <div class="frame">{connected.value ? <Shell /> : <Connect />}</div>;
}
