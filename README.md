# ShipGear

Tracks the equipment fitted to your ships (the game calls them "slaves") and warns
when a ship no longer has the loadout you saved for it.

## Use

A small boat icon is always on screen. A yellow `!` on it means one or more of
your ships does not match its saved loadout; a small repair icon in its corner means
one or more has destroyed parts (whether out or put away). Hover it to see which. Target a ship,
open its equipment window (from the helm, say), or summon one, and the icon opens
into a thin bar:

    (ship icon) "Itsaboat"  <!> (R) [S] v

- **Ship name:** the targeted ship, or the one whose equipment window is open, else
  the ship last summoned that is still out. The bar closes back to the icon when
  there is none. The name is dimmed when the
  ship is put away (or, untargeted, not known to be out).

Carts and other vehicles are "slaves" to the game just as ships are. A slave counts as
a ship once its equipment window has shown it has equipment slots; one with none is
not a ship and nothing is saved for it. So for a new ship the bar opens after you
have opened its equipment window once with it targeted; after that the ship no
longer needs to be targeted (see How it works).

Only your own ships count. The owner comes from the target frame's tooltip text
(`Owner: <name>`, read the way WorldSatNav reads a house's owner); a ship owned by
someone else leaves the bar closed and nothing is saved for it. A tooltip with no
Owner line is taken as yours.
- **Red `<!>`:** the equipment differs from the saved target loadout (an item or its
  grade). Hover for how many slots.
- **Yellow (R):** parts are destroyed. Hover for which, and the Shatigon's Sand
  needed to restore them (read from the items' descriptions).
- **Green [S]:** saves the equipment as the ship's target loadout. Shows once the
  ship's equipment has been seen.
- **v:** opens a list of the missing items under the bar (`^` closes it): each slot
  that differs: the saved item when the slot is empty (red), the fitted item marked
  "wrong location" when something else is in the slot (blue-purple), "remove ..." when
  the saved loadout has the slot empty, and destroyed parts marked "destroyed"
  (yellow). While the ship's
  equipment window is open and something is missing, the list opens by itself, and
  closes again with the window (closing it by hand keeps it closed until next time).

The game only sends a ship's equipment when its equipment window opens, so on
target the bar shows the equipment as last seen. Opening the equipment window reads
it again.

While the bag is open, each ship scroll linked to a ship has the ship's name on its
slot (green: out, grey: put away, blue: not known), the way WorldSatNav labels
treasure maps.

Click the boat icon (or the settings button in the addon manager) to pin the bar
open with no ship targeted (it shows the last ship); click again to unpin. Drag the
bar to move it.

## Files

In `ShipGear/.data/`, per ship (the name with anything but letters, digits, `_` and
`-` turned into `_`), plus `index.dat`, the list of ships with files (addons cannot
list a folder, so this is how the `!` on the boat icon knows every ship):

- `<ship>.lst`: the equipment last seen on the ship.
- `<ship>.tgr`: the target loadout, saved with the save icon.
- `fleet.dat`: `scrolls` (ship -> its summon scroll's `itemType`, bag `slot` and
  `name`) and `state` (ship -> `out` or `away`, as last seen).

Both hold `ship`, `kind` (the ship type number the game gives the window) and
`slots`, keyed `"0"` to `"27"`: `slot` (the slot's name), and for a fitted slot the
item's `name`, `grade`, `itemType` and `restore` (handfuls of sand to restore it).
In `.lst`, a destroyed part also has `dead = "true"`. `ui.dat` holds the window's
position.

## How it works

`X2Slave` is not available to addons, so ShipGear reads the game's own ship equipment
window (`UIC.SLAVE_EQUIPMENT`). Each widget in `equipWnd.slots` holds `slotType`
(0-27) and `info`, the fitted item (nil when empty). These are read as plain fields.
The window's functions are never called: calling `GetSlaveEquipSlotInfo` with no
slot crashed the client (an access violation in `x2game.dll` that `pcall` cannot
catch). Two of them are wrapped, so that when the game calls them ShipGear keeps
what it learns: the slot names (`GetSlaveEquipSlotInfo`) and the ship type
(`InitEquipment`). The wrappers are removed on unload.

The window keeps the last ship's slots after it closes. While closed it is read every
second (and after the slot event) for the ship it was last opened for, unless that
ship is put away: if the game keeps the closed window up to date, changes such as a
part being destroyed show without opening it. A reading with nothing fitted where
there was something is taken as the window being cleared and ignored.

While the equipment window is open it is read every 250 ms, and again 100 ms after
the game's `UPDATE_SLAVE_EQUIPMENT_SLOT` event (the delay lets the window refresh its
slots first). The event also fires with the window closed; then there is no way to
tell which ship changed, so it is only counted.

The window does not say which ship it shows. ShipGear takes, in order:

1. **The targeted ship:** `api.Unit` reports it with type `"slave"`.
2. **The ship last under the mouse** (in the last 2 minutes): the game's `TARGET_OVER`
   event gives `"unit", <id>`. Ids of units that are not targeted cannot be looked up,
   so this only works for a ship targeted earlier in the session. A ship's id changes
   when it is summoned again.
3. **The ship's kind:** the window's `InitEquipment` number (4 for Itsaboat, 3 for
   Rowboat), when exactly one known ship has that kind.

If none of these tells, nothing is saved. The same
happens when another player's ship is targeted. If you target one of your ships and
open another's equipment, the equipment is filed under the targeted ship.

The kind guess cannot tell apart a known ship and a new ship of the same kind that
was never targeted: open a new ship's window with it targeted the first time.

**Out or put away.** The game fires `SLAVE_SPAWN` (not in `api.lua`, no arguments)
when a ship is summoned, together with `BAG_UPDATE(1, slot)` for the scroll used.
A ship scroll's `BAG_UPDATE` without `SLAVE_SPAWN` means the ship was put away. A
scroll (`item_impl = "summon_slave"`, `category = "Ship"`) names the ship's type
(Lutesong Junk), not the ship, so the first ship identified after a summon (targeted,
or its equipment window opened) is linked to that scroll; from then on the scroll
alone tells. The scroll's bag slot is saved too: a scroll `BAG_UPDATE` at another slot
than the saved one is the scroll being moved, not the ship being put away. While the
bag is open, `bagmarks.lua` goes through the bag window's slot buttons
(`slots.btns`) and labels the ship scrolls (`btn:GetInfo()`, as WorldSatNav reads
it), keeping the saved slots right. The buttons are keyed by their place on screen
(`virtualSlotIdx`); the bag slot that `BAG_UPDATE` and `GetBagItemInfo` use is
`btn.realSlotIdx`, and a slot is only saved when `GetBagItemInfo(1, realSlotIdx)` shows
the same item. A ship targeted this session is also checked every 5 s by its unit id,
whose lookup fails once the ship is put away. While the addon is not running nothing
is seen, so the state is only as good as the last event.

`tracker.lua` does the reading, the files and the comparison; `ui.lua` is the bar;
`bagmarks.lua` labels the scrolls in the bag; `diag.lua` shows errors in chat and
keeps them in `data/errors.dat`. `images/save.png` comes from RaidsDB; `repair.png` and
`ship.png` were drawn for ShipGear.

## Releases

Pushing a version tag (`1.0.0` or `v1.0.0`) publishes a GitHub release
(`.github/workflows/release.yml`, as WorldSatNav does); GitHub attaches the source
zip, which leaves out `.github` and `.vscode` (`.gitattributes`). Per-player files
in `.data/` and errors in `data/` are not in the repository (`.gitignore`).

## History

- 1.0.0: first release. Probe and diagnostic code removed; only errors are kept, in
  `data/errors.dat`.
- 0.5.10: small repair icon on the boat icon when any ship has destroyed parts.
- 0.5.9: destroyed parts in the list; the closed equipment window is read for the
  last ship; a ship with an old unit id from before a re-summon is no longer marked
  put away.
- 0.5.8: "wrong location" in blue-purple.
- 0.5.7: missing-items list without the slot names; a slot holding another item shows
  that item as "wrong location".
- 0.5.6: the bar widens to fit the longest line of the missing-items list.
- 0.5.5: a summoned ship opens the bar without being targeted.
- 0.5.4: bag labels use each slot button's `realSlotIdx` (its key is its place on
  screen, not the bag slot).
- 0.5.2: bag labels find the scrolls with `GetBagItemInfo` (the slot button's own
  item info lacks the scroll fields); `data/status.dat` notes what the bag scan found.
- 0.5.1: each ship's scroll slot is saved (a moved scroll no longer reads as the ship
  being put away); ship names on the scrolls in the bag.
- 0.5.0: ships are tracked as out or put away (`SLAVE_SPAWN`, the scroll's
  `BAG_UPDATE`, unit id checks); the name is dimmed when put away and the boat icon's
  tooltip says which ships are out. Spawn probe removed.
- 0.4.3-probe: the spawn probe also logs cast events, `BAG_UPDATE`, guessed spawn and
  cooldown events, and changes on the bag window's slots (the summon cooldown).
- 0.4.2-probe: `spawnprobe.lua` (temporary) looks for a way to tell a ship is summoned
  without its equipment window: bag item changes, lookups of the ship's unit id, head
  markers and chat lines. Results in `data/spawn.dat`.
- 0.4.1: the missing-items list opens by itself while the ship's equipment window is
  open and something is missing.
- 0.4.0: the ship no longer has to be targeted: found from the last mouseover or the
  ship's kind. Scout removed.
- 0.3.6-scout: `scout.lua` (temporary) logged mouseover and interaction events and
  searched the game's windows for ship names. Found: `TARGET_OVER` carries unit ids
  that cannot be looked up; no window holds the ship's name.
- 0.3.5: ships owned by other players are ignored.
- 0.3.4: slaves with no equipment slots (carts...) are not ships.
- 0.3.3: tooltips go below the bar when it is at the top of the screen.
- 0.3.2: the bar can be dragged by its icons.
- 0.3.1: boat icon always shown, yellow `!` when any ship does not match; `index.dat`.
- 0.3.0: thin bar with an expandable list of missing items, shown on target;
  diagnostics in `data/status.dat`.
- 0.2.1: reads again on `UPDATE_SLAVE_EQUIPMENT_SLOT`; yellow repair icon for
  destroyed parts.
- 0.2.0: the window, `.lst` and `.tgr` files, the `<!>` warning.
- 0.1.x: probe builds that found the data above.
