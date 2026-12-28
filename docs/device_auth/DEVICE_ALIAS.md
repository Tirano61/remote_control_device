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

**Known limit.** A save that got no answer can reach the backend after a later one
and replace it: the last one committed stays, and the contract has no version to
prevent it. Opening the form again shows what is stored.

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
TalkBack by ear. Not tried on a device: the release build, a phone, enlarged text.
