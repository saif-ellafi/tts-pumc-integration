# PUM Companion for Tabletop Simulator

Puts the characters, locations, battle maps, character sheets and decks of the story open in [PUM Companion](https://jeansenvaars.itch.io/plot-unfolding-machine) on your Tabletop Simulator table.

Requires the **PUM Companion** desktop app (Windows, macOS or Linux), running on the same computer as Tabletop Simulator 2.0.

## How to use it

1. In PUM Companion, open **Settings → Integrations** and turn on **Connect to Tabletop Simulator**. Then open a story.
2. Subscribe to [PUM Companion on the Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3856760214). In Tabletop Simulator, put its **PUM Companion** object on your table and click it.
3. Tabletop Simulator asks whether it may connect to your computer. Allow it.

A window lists what the story has:

* **Characters**: click one to place it as a standing figure with its cover. The eye beside a name shows its sheet images on screen. The clipboard lays them on the table as pages: hold **ALT** over one to read it, and turn the mouse wheel to zoom in. Both are also in the figure's right-click menu.
* **Locations**: click one to lay out its map, or its cover if it has no map, for figures to stand on. If it has both, the picture beside its name lays out the cover. If the map has a visible square grid in PUM Companion's image editor, the table's grid is set to match it, and pieces snap to its cells. Without one, resize the map as you like.
* **Decks**: the cards icon beside **Locations** lists the decks in play, if you have the app's Decks & Cards extra. Click one to place it as a single face-down deck, to shuffle, draw and deal like any other. Cards with their own back keep it, and the rest show the deck's cover.

Pieces land near the middle of what you're looking at. Choosing a location, sheets or a deck already on the table takes you to them. The sizes at the bottom of the window apply to the figures, sheets, maps and cards you place next.

The dice at the top of the window turns sending rolls on and off. While it's gold, dice rolled on the table with **R**, or by shaking them, go to the log of the open story. Dice rolled together are one entry, from the character picked in PUM Companion's log.

**-** shrinks the window to a small **PUMC** button, and **X** closes it. To open it again after closing, click the object, or right-click the table and choose **PUM Companion**.

Right-click a character and choose **Lay flat** to turn the figure into a flat token. Right-click a location's cover and choose **Stand up** to turn it into a figure, such as a marker on a larger map. Either can be turned back the same way. Battle maps and sheets always lie flat.

Right-click a piece and choose **Refresh from PUM** after changing its picture in PUM Companion. The table's grid follows a map when you move it. After resizing one, right-click it and choose **Match grid**. Lock a map with **L** once it's where you want it.

## Good to know

* The table only ever adds dice rolls to your story, and only while the dice button is on.
* A deck comes whole, including cards already drawn in the app. From then on the two are separate: drawing on the table changes nothing in the app.
* A roll has no modifiers, and dice without numbers and coins aren't sent.
* Pictures come from your own computer, so other players at a multiplayer table don't see them.
* Hex grids aren't matched.

## Development

`src/pum_companion.lua` is the code inside the object. To change it, open the object's scripting editor in Tabletop Simulator, paste the new code, and choose **Save & Play**. Then update the Workshop item from that table.

## License

[MIT License](./LICENSE.md)
