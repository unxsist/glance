// A place the old app has and this one does not yet. Only reachable with the
// sample engine, which shows the whole rail as the mock-ups draw it.

import type { Place } from "../app/route";

export function NotYet(props: { place: Place }) {
  return (
    <>
      <div class="th">
        <h1>{props.place.name}</h1>
        <p>Not in this app yet</p>
      </div>
      <p class="dim" style="width:470px">
        This part of Glance has not moved into the new app. Until it has, the engine's browser studio and the glancectl command do the same job.
      </p>
    </>
  );
}
