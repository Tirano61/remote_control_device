# ICE, STUN and TURN on the device (Prompt 49)

Where the tablet gets the ICE servers of each peer connection, what it does when
the backend cannot give them, how long TURN credentials are used, and what was
and was not validated.

Contract: [`docs/backend/ENDPOINTS.md`](backend/ENDPOINTS.md), *GET
/device/remote-sessions/:id/ice-config*, and
[`docs/backend/ICE_TURN_CONFIGURATION.md`](backend/ICE_TURN_CONFIGURATION.md)
(backend Prompt 42, copied from `remote_control_backend` `1bc399e`).

## In one paragraph

When the tablet accepts an offer, it asks the backend for the ICE servers of
that session and builds the peer connection with them: STUN, TURN with temporary
credentials, both or none. It asks once per peer connection, never on a timer.
If the backend cannot answer, credentials issued earlier for the same session
are used while they are valid; otherwise the request is repeated for at most 8 s
and, if nothing comes, the offer is left unanswered and the technician's side
offers again. It never connects without the servers it was refused or could not
obtain. The answer decides *which servers* and nothing else: the authority, the
screen gate and the control gate do not know about it.

**Deploy the backend first.** A backend older than its Prompt 42 answers `404`
for this route, and a `404` is not permission to connect without the
configuration: with one of those, this build answers no offer at all.

---

## Where it sits in a negotiation

```text
webrtc:offer
  │  joined to the room, session live, screen not taken away,
  │  connection never answered; a recovery also needs confirmed authority
  ▼
offer accepted           generation++; the old peer's control and queues go
  ├── GET ice-config     the request leaves
  └── old peer closed    meanwhile
  ▼
answer arrived
  │  same generation?    no: a newer offer, the room left, the session over
  │  a configuration?    no: offer left unanswered, WebRtcFailed
  │  what let the offer in still true?
  ▼
RTCPeerConnection        iceServers, iceTransportPolicy
  ▼
setRemoteDescription → queued ICE → screen → createAnswer → webrtc:answer
```

Nothing before the offer and nothing after the peer is created changed. In
particular the user is asked for their screen only once there is a peer
connection to put it on. Remote candidates that arrive during the request wait
in the queue that already existed.

| Piece | File |
|---|---|
| Servers, credentials, policy | `lib/features/webrtc/domain/entities/webrtc_ice_configuration.dart` |
| What the backend issued, and its validity | `.../entities/issued_ice_configuration.dart` |
| How a request can end | `.../entities/ice_configuration_answer.dart` |
| JSON, validated | `lib/features/webrtc/data/models/ice_configuration_model.dart` |
| HTTP and classification | `.../data/datasources/`, `.../data/repositories/ice_configuration_repository_impl.dart` |
| When to ask, retry and reuse | `lib/features/webrtc/domain/remote_session_ice_configurations.dart` |
| The offer flow | `.../presentation/bloc/webrtc_session/webrtc_session_bloc.dart` |
| Map for `flutter_webrtc` | `.../data/flutter_webrtc_peer_connection_factory.dart` |

`WebRtcSessionBloc` remains the only thing that builds peer connections.

## What is accepted in a `200`

The response is taken whole or refused whole. `IceConfigurationModel` checks:

* `iceServers` is a list of objects, each with a non-empty list of strings in
  `urls`. Empty is valid: nothing is configured.
* every URL is `stun:`/`stuns:` `host[:port]` or `turn:`/`turns:`
  `host[:port][?transport=udp|tcp]`, the forms the backend's own configuration
  accepts. The host is a DNS name, an IPv4 or a bracketed IPv6.
* an entry with a TURN URL has a non-empty `username` and `credential`; one
  with only STUN has neither.
* `iceTransportPolicy` is `all` or `relay`; `relay` needs a TURN server.
* `ttlSeconds` is an integer from 1 s to 7 days and `expiresAt` a date, both
  present exactly when there are credentials.

Nothing is converted: `3600.5`, `"3600"` or a numeric username are errors. The
error names the field and its position, never the value. Unknown extra fields
are ignored, so the backend can add some.

## Answers

| Answer | Classified as | What happens |
|---|---|---|
| `200`, valid | issued | the peer connection is built with it |
| `200`, anything else | malformed | asked again within the budget |
| `401` | — | the shared renewal, once; then the repeat decides |
| `401` after the renewal | refused | no peer, not repeated |
| login `401 DEVICE_CREDENTIAL_REJECTED` | refused | reported once; the session withdraws the authorisation |
| `403`, `404`, `409`, other `4xx` | refused | no peer, not repeated; `/device/remote-sessions/current` is read |
| `429 ICE_CONFIG_RATE_LIMITED` | unavailable | asked again after `retryAfterSeconds`, if that fits in the budget |
| `429` without the code, `408`, `5xx`, `3xx` | unavailable | asked again within the budget |
| timeout, no network, a renewal that could not reach the backend | unavailable | asked again within the budget |
| any, with the device authorisation changed meanwhile | withdrawn | discarded, credentials included |

"Asked again within the budget": attempts of at most 3 s, after 0.5, 1 and then
2 s, for 8 s in all. The console waits 10 s for the answer to a recovery offer
before making another one, so a later answer would be for a connection it has
already replaced. Before waiting for anything, credentials kept from an earlier
negotiation are used if they still can be (next section).

A refusal is final for that offer and drops whatever was kept. `403`, `404` and
`409` contradict what the tablet believes about the session, so
`WebRtcSessionBloc.sessionDoubts` makes `WebRtcCoordinator` ask
`RemoteSessionBloc` for a read. The refusal itself closes nothing: the read
does, if the session is over.

### A difference with the backend's recommendation

`ICE_TURN_CONFIGURATION.md` suggests negotiating with the built-in configuration
on a `404` with the session live, a `500` or a timeout. This client does not, on
purpose (Prompt 49): connecting without TURN because the backend was busy fails
silently on exactly the networks that need a relay, and a `404` cannot be told
from a session that is not this device's. The cost is the deployment order above
and one unanswered offer per failure that outlasts the budget.

## Validity and renewal

`ttlSeconds` is counted from just before the request left, so the time it took is
never counted as validity, on the clock that keeps running while the tablet
sleeps (`CLOCK_BOOTTIME`). `expiresAt` is only checked to be a date: the tablet's
own clock may be wrong.

Credentials are kept in memory for one purpose: a later negotiation of the same
session whose request cannot be answered. They are used only if

```text
they were issued for that same remote session
under the device authorisation in force    DeviceTokenStore.epoch
and have more than 2 minutes left
```

Two minutes, because the TURN server sees them when candidates are gathered,
which is after the user answered Android's screen dialog.

| Moment | What happens |
|---|---|
| first offer of a session | asks |
| any later offer | asks; a recovery never depends on old credentials |
| the credentials of a running connection expire | nothing. No request, and the peer is not touched |
| the session ends, or another one starts | everything kept is dropped, a request on its way is cancelled |
| logout, revocation, re-enrollment | the same, and the epoch makes anything older unusable |

A new credential does nothing for a connection already established, so there is
no renewal timer. An assistance of 90 minutes makes one request; if the Wi-Fi
drops then, the recovery offer gets its own.

## Authority

A configuration is never a reason to do anything:

* it is asked for only after the offer was accepted under the existing rules,
  and a recovery is accepted only with the authority confirmed over REST. After
  a network loss the order is socket → `/current` → room → offer → ice-config;
* when it arrives, the generation and what admitted the offer are checked again;
* transmitting needs the native video gate and its lease; a command needs the
  native control gate and an `ACTIVE`, confirmed session. Neither reads it;
* FINALIZAR, a close, a revocation or leaving the room do not wait for it.

## Concurrency

One request at a time. Two offers of the same session while it is being asked
share it, and only the newest one builds a peer. A request for another session,
or under another device authorisation, abandons the previous one: its HTTP call
is cancelled and its answer goes nowhere. There is no queue of offers: a new one
replaces the one before.

## Secrets

`username` and `credential` exist in the response, in
`RemoteSessionIceConfigurations` while the session lives, and in libwebrtc. They
are never written to storage, put in a bloc state, sent through signaling or
logged. `toString()` of every type that holds them leaves them out, and the
hosts with them. What the log says:

```text
[ice] ice configuration issued for <session>: 1 STUN, 2 TURN (udp, tcp), policy all, valid for 3600 s
[ice] ice configuration unavailable for <session> (attempt 1, retry after 3 s)
[ice] ice configuration of <session> used again: the one issued before is still valid
[ice] ice configuration refused for <session> (sessionClosed)
```

TURN relays packets already encrypted between both ends; the signaling payloads
and the DTLS-SRTP encryption did not change.

## Compatibility

* **Backend with nothing configured** (its default): `iceServers: []`, host
  candidates only, exactly the connection of before.
* **Only STUN**, only TURN, or both: used as they come.
* **`WEBRTC_STUN_URL`** stays, with a narrower meaning. It was the only source of
  ICE servers; now it counts only when the backend answers that it has *none*.
  One server from the backend is enough for the define to be ignored — the two
  are never mixed — and it never covers for a request that failed. It was kept
  because the console still reads its own copy of the same define, and dropping
  it would silently take STUN away from a build made with it against a backend
  that has none. To retire it, set `ICE_STUN_URLS` in the backend and stop
  passing the define. It can only be a STUN URL: a TURN credential in an APK is
  not a credential.
* **`remote_control_web`** does not use its endpoint yet. See *Limitations*.

---

## Tests

| File | What |
|---|---|
| `test/features/webrtc/data/ice_configuration_http_contract_test.dart` | the request, every accepted and refused body, every status, renewal, cancellation, an authorisation withdrawn meanwhile, no secret printed |
| `test/features/webrtc/domain/remote_session_ice_configurations_test.dart` | when it asks, backoff, budget, `429`, reuse and its limits, refusals, cancellation, the development STUN |
| `test/features/webrtc/presentation/webrtc_ice_configuration_test.dart` | the offer flow: order, races, refusals, gates, states without secrets |
| `test/app/ice_configuration_lifecycle_test.dart` | real blocs and coordinators: 90 minutes, Wi-Fi, 409, 404, FINALIZAR, revocation |
| `test/features/webrtc/data/flutter_webrtc_peer_connection_factory_test.dart` | the map given to the plugin |
| `test/integration/ice_configuration_isolated_test.dart` | skipped without `ICE_HARNESS`; next section |

## Validation

2026-12-15. Five different things, not to be taken for one another:

| | Shown by |
|---|---|
| 1. credentials obtained | the host integration and the T10A |
| 2. the peer connection is given them | the same |
| 3. a `relay` candidate is gathered | the T10A |
| 4. the *selected* pair uses the relay | `getStats()` on the T10A and on the other end |
| 5. video and control travel through it | the same pair's counters, decoded frames, command acks, bytes at the TURN port |

### On the host

`ice_configuration_isolated_test.dart`: the production HTTP, Socket.IO, blocs and
coordinators against `remote_control_backend` `1bc399e` on a disposable
PostgreSQL, and coturn 4.19.2. libwebrtc, the screen and the accessibility
service are faked, so it shows 1 and 2 only. 12 of 12:

* **A, L** no TURN: host candidates only, and the offer, answer, candidate and
  activation of always. **B** STUN only: no credentials.
* **C, D, E** what the peer was given is accepted by coturn over UDP and over TCP.
  **F** with one character changed, or the other participant's username, it is
  not.
* **G** a 300 s credential, really waited for: coturn refuses it afterwards,
  nothing was asked in between and nothing torn down, and the recovery of the same
  session gets one coturn accepts.
* **H** device deactivated before the backend issued anything, and after it did
  but before it arrived: no peer either way. **I** session closed while asking: no
  peer; the endpoint then answers `409`.
* **J** a 2.5 s cut: nothing is asked until the authority is confirmed; then one
  request, with its own credentials.
* two `503`, a failure that outlasts the budget, the backend's real `429` (waited
  for as long as it said) and an expired Device JWT.
* **K** no credential or username in what the app or the relay logged.

### On the T10A

`LSTT10M2026081504`, Android 16. A debug build of this branch under another
application id, installed beside the usual app; the isolated backend and coturn on
this machine, over the LAN. `ice_technician.js` was the other end, because the
console does not use its `ice-config` yet. The tablet's `getStats()` was printed
every 3 s by instrumentation that exists only in that test copy.

With the backend's `iceTransportPolicy: all`, two devices on one LAN connect
directly. To prove the relay, the technician dropped every candidate of the tablet
that was not `relay`: that connection exists only if the tablet's own TURN
allocation works.

| Run | Selected pair, as the tablet saw it | |
|---|---|---|
| TURN/UDP | `relay`, `relayProtocol: udp` → `prflx` | RTT 4–7 ms; 1200×1920 video; a command before `ACTIVE` refused, `home`, `recents`, `back`, `swipe` and `tap` done after |
| Wi-Fi off 8 s in it | a new `relay`/udp pair | order seen: socket, `/current`, room, offer, ice-config (0.12 s), answer. Offer to answer 269 ms. Capture reused, no dialog |
| ice-config answering `503`, credentials valid | `relay`/udp | one request, the credentials of before, answered in 269 ms |
| nothing dropped | `host` → `prflx` | the direct path wins, with relay candidates gathered: **a `relay` candidate does not mean a relayed connection** |
| TURN/TCP only, TTL 300 s | `relay`, `relayProtocol: tcp` → `relay` | RTT 4–16 ms |
| the same, 6 min 20 s later | unchanged, same pair | past the expiry: 889 frames decoded, 14 MB, commands done, no request made |
| Wi-Fi off 7 s then | a new `relay`/tcp pair | its own new credentials, answered in 189 ms, capture reused |
| `503` with under 2 min of validity left | none | 6 requests in 7.7 s, offer unanswered, session and capture kept; the next offer answered in 263 ms |
| device deactivated over the relay | — | control and video withdrawn at once, peer closed, MediaProjection stopped in 0.15 s |
| **the technician with no ICE server**, as the console is today | none in 12 s (`checking`) | the tablet had its `relay` candidate and it was not enough |

The TURN port saw it too, both ends counted: 5.3 MB in over UDP in the first
session, 18.7 MB in over TCP in the second. 26,106 lines of the tablet's log, libwebrtc's native
lines included, the relays' logs and the backend's were searched for the 25
credentials coturn saw, their usernames and the shared secret: none.

The user enabled the accessibility service, pressed PERMITIR and accepted the
screen dialog (two assistances). Nothing of that was automated. The test app was
uninstalled afterwards.

## Limitations

* **TURN does not help until `remote_control_web` uses its own endpoint.** The
  last row above: without a STUN or TURN server, Chrome only offers mDNS names,
  which the tablet cannot resolve, so it has no address to open its relay to.
  Where there is a direct path nothing changes.
* **No public TURN server exists.** Everything was measured on one LAN. Two
  networks, carrier NAT or a firewall that blocks UDP were not tested.
* **`turns:`** is accepted and passed on. It was not exercised, nor was which
  certificate authorities the Android side accepts.
* **The backend has to be deployed first**; see the top.
* **An offer left unanswered is silent.** The contract has no way to tell the
  technician why. The console offers again after its deadline: 10 s in a recovery,
  30 s the first time.
* **A credential that was issued cannot be taken back.** After a revocation the
  TURN server accepts it until it expires; it gives access to a relay, not to the
  tablet.
* A relayed connection was seen to outlive its credential by 79 s, on coturn
  4.19.2 (host and T10A). Another server may check the expiry on every refresh;
  the connection would then fail and recover with new ones.
* If TURN is switched on in the backend during an assistance, the tablet learns it
  at the next negotiation, not before.
