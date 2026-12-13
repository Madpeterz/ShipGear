# ShipGear

Remembers the gear you want on each of your ships and tells you when something is
missing, in the wrong slot, or destroyed.

## Install

1. Download the latest release zip from the Releases page.
2. Unzip it into `Documents/AAClassic/Addon/` and make sure the folder is named
   `ShipGear` (rename it if it came out as `ShipGear-1.0.0`).
3. Start the game and turn ShipGear on in the addon manager.

A small boat icon appears on screen. Drag it wherever you like.

## Getting started with your first ship

1. **Summon your ship** and **target it**.
2. **Open its equipment window** (from the helm, for example). The ShipGear bar opens
   next to the boat icon with your ship's name.
3. **Fit the gear you want** on the ship.
4. **Click the green save button `[S]`** on the bar. This is now the ship's saved
   loadout.

That's it. From now on ShipGear compares the ship against that loadout whenever it
sees it. Change your mind about the gear? Fit the new setup and press `[S]` again.

> Do steps 1–2 once for every new ship. After ShipGear has met a ship you no longer
> need to target it: summoning it or opening its equipment window is enough.

## Reading the bar

    (boat) "Itsaboat"  <!> (R) [S] v

| You see | Meaning |
|---|---|
| Ship name | The ship being shown. Dimmed when the ship is put away. |
| Red `<!>` | Gear differs from the saved loadout. Hover for details. |
| Yellow `(R)` | Some parts are destroyed. Hover to see which, and how much Shatigon's Sand you need to restore them. |
| Green `[S]` | Save the current gear as this ship's loadout. |
| `v` | Open the list of what to fix (`^` closes it). |

The fix list shows:

- **Red item:** missing — put it in.
- **Blue-purple "wrong location":** something else is in that slot.
- **"remove ...":** this slot should be empty.
- **Yellow "destroyed":** part needs restoring.

The list pops open by itself when you open the equipment window and something needs
fixing.

## The boat icon

Even with no ship around, the boat icon keeps watch over all your ships:

- **Yellow `!`** — at least one ship doesn't match its saved loadout.
- **Small repair icon** — at least one ship has destroyed parts.

Hover the icon to see which ships. Click it to keep the bar open (shows the last
ship); click again to close.

## Bonus: ship names on scrolls

With your bag open, each ship summon scroll is labelled with its ship's name:
**green** = ship is out, **grey** = put away, **blue** = unknown.

## Good to know

- The game only sends gear info when the equipment window is open, so the bar shows
  gear **as last seen**. Open the equipment window to refresh it.
- Only your own ships are tracked. Carts and other vehicles are ignored.
- If you have two ships of the same type, target a new one the first time you open
  its equipment window, so ShipGear doesn't mix them up.

Developer and technical notes: [DEVELOPMENT.md](DEVELOPMENT.md).
