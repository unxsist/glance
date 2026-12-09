# The overhead page

The aircraft in the sky around you, on a scope with you in the middle: who it is, where it comes from and goes to, how high and how fast, and where to look. The page id is `overhead`.

![The sky over a harbour](img/screens/overhead.gif)

The pictures on this page show invented flights around the Statue of Liberty.

**The page is off until you tell it where you are.** To show the sky above you it has to ask a public service what flies near a place, and that place goes to the service with every request. What is sent, to whom and how often is spelled out [below](#what-leaves-your-computer), and `glancectl overhead` prints the same for your own settings.

**Not yet seen on a real board.** The page was built on a computer without a board, against recorded answers. Three requests were made to the real services to check that their answers have the documented shape. What that leaves open is listed [at the end](#what-is-not-verified).

## What it shows

![Nearest aircraft](img/screens/overhead.png) ![One you picked](img/screens/overhead-selected.png)

- **The scope**: north is up, you are the ring in the middle, the three circles are a third, two thirds and all of the range. Each aircraft is drawn where it is, pointing where it flies, with a short trail of where it was. Brighter is lower. Airliners, light aircraft and helicopters have their own shapes.
- **The readout** is the nearest aircraft, or the one you picked (it gets brackets on the scope and a line from you to it):
  - the **callsign** (`UAL2207`), or the registration when it sends none;
  - the **type** (`B38M`, `BOEING 737 MAX 8`);
  - the **route** when it is known: `ORD ✈ EWR` with the cities under it. For an aircraft that is not on an airline flight this line is its operator, when the data has one;
  - **altitude** with a mark for climbing or descending, **speed** over the ground and **heading**;
  - the **distance** and compass direction from you, and under it where to look: `LOOK NE, 11° UP` is north-east, eleven degrees above the horizon.
- **The footer** names the data service and says whether the picture is live or how old it is.

Between two answers of the service the aircraft keep moving along their tracks, so the scope does not jump every ten seconds.

![A light aircraft, in miles](img/screens/overhead-light.png) ![A busy sky](img/screens/overhead-busy.png)

An aircraft that sends an emergency code (7700 emergency, 7600 radio failure, 7500 hijack code) is read out before the nearest and drawn in red. That is what its transponder says; the page knows nothing more.

![Emergency code](img/screens/overhead-emergency.png) ![Quiet sky](img/screens/overhead-empty.png)

With nothing in range the page says the sky is quiet and names the last aircraft it saw. When the service does not answer, the last picture stays and the footer counts how old it is; after two minutes without an answer the scope is cleared and the page says there is no data and why (`offline`, `timed out`, `asked to slow down`).

![Old data](img/screens/overhead-stale.png) ![No data](img/screens/overhead-lost.png)

### Gestures

| Gesture | What happens |
|---|---|
| Tap an aircraft | It is read out, and stays selected while it is in range. |
| Tap anywhere else | The next aircraft outwards; after the farthest, the nearest again. |
| Hold | The range: 10, 25 or 50 nautical miles (19, 46, 93 km). |

A range chosen by hand holds until the page is rebuilt; the range in the settings is where it starts.

## Turning it on

```
glancectl overhead set 40.6892 -74.0445
glancectl overhead show
```

The two numbers are your latitude and longitude in decimal degrees, south and west negative. Any map shows them: right-click a place in most map applications. The street is not needed; the nearest town centre does as well, and the page is then right to within the distance between you and that centre.

`set` answers with exactly what will be sent:

```
Location   40.6892, -74.0445  (kept in the configuration on this computer)
Range      25 NM (46 KM)   units metric   aircraft on the ground hidden

While a board shows the page, Glance asks adsb.fi every 10 seconds:
  https://opendata.adsb.fi/api/v3/lat/40.7/lon/-74.0/dist/30
  That carries 40.7, -74.0: your location rounded to one decimal of a degree, a cell about
  11 km tall, and 5 NM more than the range so nothing in range is missed. Distances are worked out here.
For the airline flight being read out it asks adsbdb.com for the route, at most once a day per flight:
  https://api.adsbdb.com/v0/callsign/<callsign>   (the callsign, nothing about you)
Each request names itself "glance (+https://github.com/unxsist/glance)" and sends no cookie, account or key.
Like every request, it comes from your internet address. Data: https://adsb.fi, for personal, non-commercial use.
```

`show` adds the page to a board (`--board NAME` for another than the first) and switches to it. The page is not among the pages a new board gets.

| Command | |
|---|---|
| `glancectl overhead` | What is set, and what is sent to which service. |
| `glancectl overhead set LAT LON` | Turn the page on for this place. |
| `glancectl overhead set --range 10\|25\|50` | The range the page starts with, in nautical miles. |
| `glancectl overhead set --units metric\|imperial\|aviation` | km, m and km/h; miles, feet and mph; or nautical miles, feet (flight levels above 18,000 ft) and knots. |
| `glancectl overhead set --ground on\|off` | Show aircraft on the ground too. Off by default. |
| `glancectl overhead set --routes on\|off` | Look up routes at adsbdb.com. On by default. |
| `glancectl overhead set --source adsb.fi\|adsb.lol` | Which service is asked. |
| `glancectl overhead show` | Put the page on a board and switch to it. |
| `glancectl overhead off` | Forget the location. The page asks nobody anything until you set one again. |

The commands talk to the running engine; when none runs they change the configuration file and the engine reads it at its next start.

## What leaves your computer

Nothing, until you set a location. After that, only while a board is showing the page:

| To | What | How often |
|---|---|---|
| [adsb.fi](https://adsb.fi) (`opendata.adsb.fi`) | Your location **rounded to one decimal of a degree**, and a radius: the range plus 5 nautical miles. | Every 10 seconds while the page is on a board. Never while it is not. |
| [adsbdb.com](https://www.adsbdb.com) (`api.adsbdb.com`) | The callsign of the airline flight being read out. Nothing about you. | Once per flight, at most once a day, and only for a flight that stayed selected for a second and a half. |

With `--source adsb.lol` the first row goes to [adsb.lol](https://adsb.lol) (`api.adsb.lol`) instead, every 3 minutes. With `--routes off` the second row does not happen.

Every request also carries what any request on the internet carries: your internet address. The services see that whatever Glance does. Glance adds a `User-Agent` of `glance (+https://github.com/unxsist/glance)` so the service can tell what is asking, `Accept-Language: en`, and nothing else: no account, no key, no cookie (cookies a service sets are not kept), no name of you or your computer.

### How precise the location is, and why that is enough

The request has one decimal: `40.7, -74.0` for the statue at `40.6892, -74.0445`. One decimal of a degree names a cell 11 km from north to south and, from west to east, 8.5 km at 40 degrees north, 7 km at 50 and 5.5 km at 60. That is a town or a city district. It does not name a street or a house, and it is about what your internet address already tells the service.

The cell does not change from one request to the next, so a thousand requests tell the service nothing more than the first.

The page loses nothing by it. The rounded point is at most 4.3 nautical miles (8 km) from where you really are, so the request asks for 5 more than the range and nothing in range is missed. Distances, directions and "where to look" are then worked out on your computer from the location you typed, which stays in the configuration file. The service's own distance and bearing, which are measured from the rounded point, are not used.

Two more decimals would add nothing to the page, so they are not sent.

Two things rounding does not hide, said plainly:

- **When you look.** Requests are made only while the page is on a board, so the service can see at which hours that is.
- **Routes.** The callsigns asked of adsbdb.com are those of flights near you. Someone holding a long list of them, and the flights' tracks, could work out roughly what region they were asked from. `glancectl overhead set --routes off` asks nothing of adsbdb.com; the page then shows the operator's name where it would show the route.

In sparsely populated country a cell of 11 by 7 km can hold few houses. If that is where you live and it matters to you, give `set` the coordinates of the nearest town instead of your own.

### The services' limits and terms

| Service | Published limit | What Glance does |
|---|---|---|
| adsb.fi open data | 1 request a second on the public endpoints. Requests that fail with 400, 401, 403, 404 or 429 count against you. Personal, non-commercial use; cite adsb.fi with a link to its home page. | One request every 10 seconds, never two within 2 seconds, one board or five. The page footer names `ADSB.FI`; this page and the README link to it. |
| adsb.lol | 500 requests a day (the `x-ratelimit-limit` header of its answers on 2026-12-08). | One request every 3 minutes: 480 a day if the page never leaves the board. |
| adsbdb.com | No number is published. Route data may not be copied into another database. | One request per flight you look at, never two within 2 seconds, answers kept in memory for a day and never written to disk. |

When a request fails, the wait before the next one doubles each time (20, 40, 80, 160 seconds) up to 5 minutes. A `429 Too Many Requests` waits at least a minute, and as long as the service's `Retry-After` says when it sends one. There is no automatic switch from one service to the other: your location goes to the service you chose and to no other.

The terms above are the services' own and can change; the commercial-use restriction is theirs, not Glance's. Read [adsb.fi's](https://github.com/adsbfi/opendata) before using the page for anything other than your own desk.

### Is the route right?

Not always. A callsign says which flight number an aircraft flies under, and the route database says which airports that number usually connects. Airlines reuse numbers and fly them the other way round. Glance checks one thing: a route that would take the aircraft far out of its way to be where it is now (London to Paris, seen over New York) is not shown. A wrong route that passes the check is shown as it came.

## Settings

In `config.json` (see [runtime.md](runtime.md#configuration)), written by `glancectl overhead`:

```json
"overhead": {
  "latitude": 40.6892,
  "longitude": -74.0445,
  "rangeNm": 25,
  "units": "metric",
  "ground": false,
  "source": "adsb.fi",
  "routes": true
}
```

| Key | Meaning | Default |
|---|---|---|
| `latitude`, `longitude` | Where you are, in decimal degrees. Kept here in full; requests carry it rounded. Without both, the page is off. | none |
| `rangeNm` | The range the page starts with: 10, 25 or 50 nautical miles. | 25 |
| `units` | `metric`, `imperial` or `aviation`. | `metric` |
| `ground` | Show aircraft on the ground. | `false` |
| `source` | `adsb.fi` or `adsb.lol`. Any other value means `adsb.fi`: there is no setting for an address of your own. | `adsb.fi` |
| `routes` | Look up routes at adsbdb.com. | `true` |

Removing the section, or `glancectl overhead off`, turns the page off again; it then shows how to turn it on.

![Before a location is set](img/screens/overhead-setup.png)

## API

On the control API ([agent-api.md](agent-api.md) describes the token and the port), all with the bearer token:

| Request | |
|---|---|
| `GET /v1/overhead` | The settings, `configured`, and under `sends` what they make Glance send: `service`, `site`, `url`, the rounded `latitude` and `longitude` as text, `radiusNm`, `everySeconds`, `userAgent`, and `routes` when route lookups are on. `requests` counts the requests since the engine started. |
| `POST /v1/overhead` | Set or change: `{"latitude", "longitude", "rangeNm", "units", "ground", "source", "routes"}`, any of them; the first time the location is required. 400 for a value that is not allowed. |
| `DELETE /v1/overhead` | Forget the location. |
| `POST /v1/overhead/show` | `{"board": "name or id"}`, or no body for the first board: add the page to it and switch to it. |

## On the link

A full repaint is 36 KB (42 KB with forty aircraft on the scope), 13 to 19 KB on boards that take DEFLATE. The sweep and the moving aircraft run at four frames a second and cost 6 KB/s with seven aircraft, 11 KB/s with forty and 4 KB/s with an empty sky, of the 30 KB/s a page may use (`glance-sim linkcost overhead --fps 4 --seconds 20`). At most forty aircraft are drawn, nearest first; the header counts all of them.

## For the engine

- `OverheadScreen(source:)` draws from an `OverheadSource`; the engine sets `ExtrasServices.overhead` to its `OverheadFeed`, and until then it is `NoOverhead`, the setup state.
- `OverheadFeed` asks only from `snapshot(at:rangeNm:)`, which a page calls when it draws: a page nobody shows asks nothing, and there is no timer. Its requests go through an `OverheadTransport`; `GlanceEngine.Options.overheadTransport` replaces the network in tests.
- The aircraft art is `icon-plane`, `icon-plane-light` and `icon-helicopter` at 48 px (`art/jobs/icons_h.prompt`), turned to the heading in steps of ten degrees and tinted by the theme.

## What is not verified

- **A real board.** Every state was rendered and looked at in the simulator, and the link cost is the simulator's measurement, not a board's.
- **macOS.** The page was built and tested on Linux. On macOS the requests go through the system's `URLSession`; that it sends exactly the headers the tests saw on Linux (no cookie, no extra language or identifying header) was not checked there.
- **The sky above you.** The real services were asked three times in all, for the area of the Statue of Liberty: once each at adsb.fi, adsb.lol and adsbdb.com, on 2026-12-08, to check the shape of their answers. Everything else ran on answers written by hand in that shape. How the page looks over a quiet countryside, or under an approach path with a hundred aircraft in range, was only tried with invented data.
- **The services staying as they are.** They are run by volunteers, need no key today, and can change their limits, their terms or their addresses. If adsb.fi starts refusing requests the page says `NO DATA` and why; it does not find another service by itself.
- **Routes.** Whether the route shown is the one the aircraft is flying was not checked against anything.
- **A whole day.** No run was longer than a few minutes; the request counting over hours is from tests with a made-up clock.
