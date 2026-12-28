# The name of the tablet (alias)

The person using the tablet can give it a name, `Balanza Planta Norte`, that
helps the technician tell it apart. An admin can change it too.

Contract: [ENDPOINTS.md](../backend/ENDPOINTS.md#put-devicealias), "Alias rules"
and "The name the tablet receives", copied from `remote_control_backend` 3f4ebb3.

## On the main screen

| | Shown |
|---|---|
| Nombre de la tablet | the alias, or `Sin nombre`, with Editar / Agregar |
| Dispositivo | the `publicId`, always |
| Nombre administrativo | `name`, unless it is the `publicId`: that is what the backend sends when the device has none |

The form opens in place, not in a dialog, which would cover PERMITIR or
FINALIZAR. In landscape the identifier and the administrative name go under the
logo: in the assistance's column they pushed FINALIZAR off a T10A.

## When it is read and saved

* Opening the form reads `GET /device-auth/check-status`: no event tells the
  tablet that an admin changed the alias. If that fails, the last known one can
  still be edited. What the user has written is never replaced.
* Saving is one `PUT /device/alias`, repeated once only after renewing an expired
  Device JWT. The form is locked meanwhile.

| Answer | What happens |
|---|---|
| `200` | the alias it carries is shown |
| `400`, second `401`, other 4xx | not saved; the text stays |
| `429 DEVICE_ALIAS_RATE_LIMITED` | saving is locked for `retryAfterSeconds` |
| none, 5xx, 3xx, or a body that is not the contract's | check-status is read before saying anything |

After a save without an answer:

| check-status | What the user is told |
|---|---|
| has the new alias | saved |
| has another | which one, and that the change may still arrive |
| fails too | it could not be confirmed, and it may still arrive |

The doubt is kept when the form is closed, and checked again when the realtime
channel reconnects or the form is opened. The save is never sent again by itself.

## Known risk: a delayed save replaces a newer name

A save without an answer may be lost, stored, or still on its way. Giving up on it
in the tablet does not stop it:

1. The user saves `Balanza 1`. The network holds the request and the tablet stops
   waiting.
2. The user, or an admin, saves `Balanza 2`. The backend confirms it.
3. The request with `Balanza 1` arrives. The backend stores it, because it keeps
   the last one it commits and `PUT /device/alias` says nothing about order.

The tablet ends up called `Balanza 1`. Only the name is affected: not the
identifier, the enrollment or an assistance. The technician would read an old name,
so `publicId` is what identifies the tablet.

What the user reads, in red, after step 1:

| check-status | Text |
|---|---|
| answers with another name | «El servidor no respondió al guardar. El nombre actual es «X», pero tu cambio todavía podría llegar más tarde.» |
| answers without a name | «El servidor no respondió al guardar. Ahora la tablet figura sin nombre, pero tu cambio todavía podría llegar más tarde.» |
| fails | «No se pudo confirmar si el cambio de nombre se guardó. Todavía podría llegar más tarde.» |

The form stays open with what was written, and the notice remains if it is closed.
If the name turns up when the realtime channel reconnects, the notice becomes
«Nombre guardado.» or «Nombre quitado.»; when the form is opened, the notice goes
and the form shows that name.

What the user is **not** told:

* Once a later save is confirmed (step 2), the screen says «Nombre guardado.» and
  the doubt about the earlier one is dropped. If step 3 happens, nothing announces
  it: the main screen keeps `Balanza 2` until the form is opened or the application
  starts again.
* A later notice takes the place of the doubt, for example «No se pudo consultar el
  nombre actual. Se muestra el último conocido.» The doubt is still checked when the
  channel reconnects.
* The doubt is in memory. If the application is closed, it starts with the name the
  backend has and no notice.

**To recover:** open the form, which reads the stored name, and save the right one.
After a notice, it is worth opening it again a few minutes later.

The application cannot close this by itself: waiting longer or saving again only
changes the odds. It needs the backend to refuse a save older than the stored one,
for example with a version the tablet sends back. That is a change of contract, not
made here.

## Why it has its own bloc

`DeviceAliasBloc` lives as long as the main screen. `DeviceSessionBloc` keeps the
identity it started with: a new READY there makes `DeviceRealtimeCoordinator` ask
the channel to start again. The draft is in the bloc because a rotation rebuilds
the text field.

## Tests

`test/integration/device_alias_isolated_test.dart` runs against a real backend on
a disposable PostgreSQL (`DEVICE_JWT_EXPIRES_IN=5s`); its header has the variables.

On a T10A (2026-12-28, a debug copy with its own application id, a disposable
backend and a test technician): saving, removing, an admin's change, a save that
arrived 30 s later, rotation while writing, and all of it during an ACTIVE session
with screen and control, on the same socket and peer connection. The user checked
TalkBack by ear. Production 1.2.0 (3)
carries it. Not tried on a device: the release build, a phone, enlarged text.
