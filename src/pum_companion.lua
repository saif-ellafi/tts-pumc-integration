-- PUM Companion for Tabletop Simulator.
-- Asks the PUM Companion app, on this computer, for the open story's
-- characters, locations, sheets and decks, and puts them on the table. With
-- the dice button on, what is rolled here goes to the story's log. It changes
-- nothing else in the app.

local BASE_URL = "http://127.0.0.1:28733"
-- The answers this script can read. The app says which one it speaks.
local PROTOCOL = 1
local ROWS = 8
-- Side of a map's grid cell on the table, the size Tabletop Simulator's own
-- grid starts with. Smaller when the map would outgrow the table.
local CELL = 2
local MAP_LENGTH = 30
local MAP_MAX_LENGTH = 60
-- A location without a map is its cover: a place for tokens to stand on, with
-- room beside it for others.
local COVER_LENGTH = 12
-- The most a sheet measures on the table, on its short and its long side, at
-- the window's x1.
local SHEET_SHORT = 2
local SHEET_LONG = 3.2
-- What Tabletop Simulator makes every card, however wide, at the window's x1.
local CARD_HEIGHT = 3.1
local SIZE_STEP, SIZE_LEAST, SIZE_MOST = 0.25, 0.25, 4
-- The room the sheet view takes beside the window, on a screen 1080 high.
local VIEW_WIDTH = 1440
local VIEW_HEIGHT = 980
local SCROLLBAR = 24
-- From the pointer, on the window's name or Sheet button at the right of the
-- screen, into the view. They suit a view of one map up to the whole table.
local NAME_INTO_VIEW = 12
local SHEET_INTO_VIEW = 17
-- And toward the player, as the window is in the upper half of the screen.
local DOWN_INTO_VIEW = 4
local HIGHLIGHT = {0.72, 0.6, 0.39}
-- In seconds: how long rolled dice surely move, and when to stop waiting for
-- one that never lies still.
local ROLL_LEAST, ROLL_MOST = 0.5, 30

local NO_ANSWER = "PUM Companion isn't answering. In the app, open a story and turn on Tabletop Simulator under Settings, Integrations."

local story = nil
local tab = "characters"
local page = 1
local query = ""
-- Addresses of the app's icons, once it has told them.
local icons = nil
-- The ones its buttons show already. An updated app may bring more.
local shownIcons = {}
-- How large the next pieces come, set in the window and kept with this object.
local sizes = {token = 1, sheet = 1, map = 1, card = 1}
-- Whether dice rolled on the table go to the log, kept with this object too.
local sendsRolls = false
-- The dice still rolling, by the color that rolled them.
local throws = {}
local viewed = nil
local viewedIndex = 1

-------------------------------------------------------------------- the app --

local function read(request, onAnswer, onFailure)
    if request.is_error then return onFailure(NO_ANSWER) end
    local ok, answer = pcall(JSON.decode, request.text)
    if not ok or type(answer) ~= "table" then return onFailure(NO_ANSWER) end
    onAnswer(answer)
end

local function ask(url, onAnswer, onFailure)
    WebRequest.get(url, function(request) read(request, onAnswer, onFailure) end)
end

local function askStory(onAnswer, onFailure)
    ask(BASE_URL .. "/story", function(answer)
        local protocol = tonumber(answer.protocol) or 0
        if protocol > PROTOCOL then return onFailure("This object is too old for your PUM Companion. Get the current one from the Workshop.") end
        if protocol < PROTOCOL then return onFailure("Update PUM Companion to use this object.") end
        icons = answer.icons
        if not answer.story then return onFailure("No story is open in PUM Companion.") end
        story = answer
        onAnswer()
    end, onFailure)
end

local function findById(list, id)
    for _, item in ipairs(list or {}) do
        if item.id == id then return item end
    end
end

---------------------------------------------------------- pieces on the table --

-- A piece remembers what it shows in its GM notes, so copies and saved tables
-- keep working without a script on every piece.
local function noteOf(object)
    local ok, note = pcall(JSON.decode, object.getGMNotes())
    return ok and type(note) == "table" and note.pumc or nil
end

local function writeNote(object, note)
    object.setGMNotes(JSON.encode({pumc = note}))
end

-- Characters stand as figures and the rest lies flat, unless swapped from the
-- menu.
local function stands(note) return (note.kind == "character") ~= (note.swapped == true) end

local function canSwap(note) return note.kind == "character" or note.cover or note.swapped end

local function whenLoaded(object, run)
    Wait.condition(function()
        if object ~= nil then run(object) end
    end, function()
        return object == nil or (not object.spawning and not object.loading_custom)
    end, 60)
end

local function tell(color, text)
    if color and Player[color] then broadcastToColor(text, color, {1, 0.8, 0.4}) else print(text) end
end

-- Lays the table's grid over the one drawn on the map. Maps lie with their
-- top away from the White seat.
local function matchGrid(object)
    local note = noteOf(object)
    local grid = note and note.grid
    if not grid or stands(note) then return end
    local turn = object.getRotation().y % 90
    if turn > 0.5 and turn < 89.5 then return false end
    local size = object.getBoundsNormalized().size
    local unit = size.x / note.width
    local corner = object.positionToWorld(Vector(0, 0, 0))
    local quarter = math.floor(object.getRotation().y / 90 + 0.5) % 4
    local px, py = (grid.x - note.width / 2) * unit, (note.height / 2 - grid.y) * unit
    -- The picture's right and up, seen from above, for each quarter turn.
    local x, z = -px, -py
    if quarter == 1 then x, z = -py, px
    elseif quarter == 2 then x, z = px, py
    elseif quarter == 3 then x, z = py, -px end
    local cell = grid.cell * unit
    Grid.type = 1
    Grid.sizeX = cell
    Grid.sizeY = cell
    Grid.offsetX = (corner.x + x) % cell
    Grid.offsetY = (corner.z + z) % cell
    return true
end

local function whenResting(object, run)
    local function go() if object ~= nil then run() end end
    Wait.condition(go, function() return object == nil or object.resting end, 5, go)
end

local refresh
local swap
local placeSheets
local viewSheets

local function bind(object)
    local note = noteOf(object)
    -- A deck on the table is played with: its cards don't go back and forth.
    if not note or note.kind == "deck" then return end
    object.clearContextMenu()
    if note.kind == "character" then
        object.addContextMenuItem("View sheet", function(color) viewSheets(note.id, color) end)
        object.addContextMenuItem("Place sheet", function(color) placeSheets(note.id, color, object.getPosition()) end)
    elseif note.grid and not stands(note) then
        object.addContextMenuItem("Match grid", function(color)
            if not matchGrid(object) then tell(color, "Turn the map straight to match its grid.") end
        end)
    end
    if canSwap(note) then
        object.addContextMenuItem(stands(note) and "Lay flat" or "Stand up", function() swap(object) end)
    end
    object.addContextMenuItem("Refresh from PUM", function(color) refresh(object, color) end)
end

local function setPicture(object, note, url)
    writeNote(object, note)
    if stands(note) then
        object.setCustomObject({image = url})
    else
        object.setCustomObject({image = url, type = 0, thickness = 0.1, stackable = false})
    end
end

-- With the note it had, a piece stays as it was swapped.
local function dress(object, kind, item, picture, grid, note)
    local name = item.name
    if kind == "sheet" and #item.sheets > 1 then
        for i, sheet in ipairs(item.sheets) do
            if sheet.id == picture.id then name = name .. ", sheet " .. i .. " of " .. #item.sheets end
        end
    end
    object.setName(name)
    object.setDescription(item.description or "")
    note = note or {}
    setPicture(object, {
        kind = kind, id = item.id, picture = picture.id, cover = picture.cover,
        width = picture.width, height = picture.height, grid = grid,
        swapped = note.swapped, length = note.length, scale = note.scale,
    }, picture.url)
end

local function askGrid(picture, color, run)
    ask(picture.grid, function(answer) run(answer.grid) end, function(failure) tell(color, failure) end)
end

-- How high the table itself is at a point, under whatever lies on it.
local function tableHeight(x, z)
    local hits = Physics.cast({origin = {x, 60, z}, direction = {0, -1, 0}, type = 1, max_distance = 120})
    for _, hit in ipairs(hits) do
        if hit.hit_object == Tables.getTableObject() then return hit.point.y end
    end
end

local function overlaps(spot, taken)
    for _, area in ipairs(taken) do
        if math.abs(spot.x - area.x) < (spot.width + area.width) / 2
            and math.abs(spot.z - area.z) < (spot.depth + area.depth) / 2 then return true end
    end
    return false
end

-- A script can't read the camera, but knows the point of the table under the
-- pointer, which is over the window when a piece is asked for there.
local function spotInView(color, intoView)
    local pointer = color and Player[color].getPointerPosition()
    if not pointer then return self.getPosition() end
    local turn = math.rad(Player[color].getPointerRotation() - 180)
    return {
        x = pointer.x - math.cos(turn) * intoView - math.sin(turn) * DOWN_INTO_VIEW,
        y = pointer.y,
        z = pointer.z + math.sin(turn) * intoView - math.cos(turn) * DOWN_INTO_VIEW,
    }
end

-- The nearest place to a point where a piece lies flat, off the table's rim,
-- and covers nothing. On a full table, the nearest where it lies flat.
local function freeSpot(here, width, depth, taken)
    local beside = {x = here.x, y = here.y, z = here.z, width = width, depth = depth}
    local surface = Tables.getTableObject()
    if not surface then return beside end
    local room = surface.getBounds()
    local height = tableHeight(room.center.x, room.center.z)
    if not height then return beside end
    local function isFlat(spot)
        for _, side in ipairs({{-1, -1}, {-1, 1}, {1, -1}, {1, 1}}) do
            local corner = tableHeight(spot.x + side[1] * width / 2, spot.z + side[2] * depth / 2)
            if not corner or math.abs(corner - height) > 0.1 then return false end
        end
        return true
    end
    local spots = {}
    for x = room.center.x - (room.size.x - width) / 2, room.center.x + (room.size.x - width) / 2, 1 do
        for z = room.center.z - (room.size.z - depth) / 2, room.center.z + (room.size.z - depth) / 2, 1 do
            table.insert(spots, {
                x = x, y = height, z = z, width = width, depth = depth, distance = (x - here.x) ^ 2 + (z - here.z) ^ 2,
            })
        end
    end
    table.sort(spots, function(a, b) return a.distance < b.distance end)
    local flat = nil
    for _, spot in ipairs(spots) do
        local free = not overlaps(spot, taken)
        if (free or not flat) and isFlat(spot) then
            if free then return spot end
            flat = spot
        end
    end
    return flat or beside
end

-- For a piece about to leave its place, neither it nor the maps under it count.
local function takenAreas(withMaps, leaving)
    local taken = {}
    local from = leaving and leaving.getPosition()
    for _, object in ipairs(getObjects()) do
        -- Pieces stand on maps and on what is locked down. A script's own zone
        -- is invisible and may span the whole table.
        local note = noteOf(object)
        local isMap = note and note.kind == "map" and not stands(note)
        local isGround = (isMap and not withMaps) or (not isMap and object.getLock())
        local bounds = object.getBounds()
        local isUnder = from and isMap and math.abs(from.x - bounds.center.x) < bounds.size.x / 2
            and math.abs(from.z - bounds.center.z) < bounds.size.z / 2
        if not isGround and not isUnder and object ~= leaving and object.type ~= "Scripting" then
            table.insert(taken, {x = bounds.center.x, z = bounds.center.z, width = bounds.size.x, depth = bounds.size.z})
        end
    end
    return taken
end

local function figureScale() return math.min(1, Grid.sizeX / CELL) * sizes.token end

local function placeCharacter(character, color)
    if not character.portrait then return tell(color, character.name .. " has no picture.") end
    local scale = figureScale()
    local spot = freeSpot(spotInView(color, NAME_INTO_VIEW), CELL * scale, CELL * scale, takenAreas())
    local position = {spot.x, spot.y + 2, spot.z}
    local object = spawnObject({
        type = "Figurine_Custom", position = position, rotation = {0, 180, 0},
        scale = {scale, scale, scale}, sound = false,
    })
    dress(object, "character", character, character.portrait)
    whenLoaded(object, bind)
end

-- An object can't change what it is, so another takes its place. A character
-- keeps the size of its cell. A location's two sizes have nothing in common,
-- and each comes back as it was.
swap = function(object)
    local note = noteOf(object)
    local isMap = note.kind == "map"
    local lies = stands(note)
    local position, turn, locked = object.getPosition(), object.getRotation().y, object.getLock()
    local bounds = object.getBounds()
    local bottom = bounds.center.y - bounds.size.y / 2
    local name, description, url = object.getName(), object.getDescription(), object.getCustomObject().image
    local scale, length
    if lies then
        scale = object.getScale().x
        length = isMap and (note.length or COVER_LENGTH * sizes.map) or CELL * scale
        note.scale = scale
    else
        local size = object.getBoundsNormalized().size
        length = math.max(size.x, size.z)
        scale = isMap and (note.scale or figureScale()) or length / CELL
        note.length = length
    end
    if lies and isMap then
        local width, height = note.width or 3, note.height or 4
        local unit = length / math.max(width, height)
        local spot = freeSpot(position, width * unit + 0.5, height * unit + 0.5, takenAreas(true, object))
        position = {x = spot.x, z = spot.z}
    end
    note.swapped = not note.swapped
    object.destruct()
    local other = spawnObject({
        type = lies and "Custom_Tile" or "Figurine_Custom", position = {position.x, bottom + 1, position.z},
        rotation = {0, turn, 0}, scale = lies and {1, 1, 1} or {scale, scale, scale}, sound = false,
    })
    other.setName(name)
    other.setDescription(description)
    setPicture(other, note, url)
    whenLoaded(other, function()
        if lies then
            local size = other.getBoundsNormalized().size
            local side = length / math.max(size.x, size.z)
            other.setScale({side, 1, side})
            if isMap then other.use_grid = false end
        end
        bind(other)
        whenResting(other, function()
            matchGrid(other)
            if locked then other.setLock(true) end
        end)
    end)
end

local function piecesOnTable(kind, entityId)
    local found = {}
    for _, object in ipairs(getObjects()) do
        local note = noteOf(object)
        if note and note.kind == kind and note.id == entityId then table.insert(found, object) end
    end
    return found
end

-- Turns the player's view to these objects, the way they lie.
local function lookAtAll(objects, color)
    local left, right, near, far = math.huge, -math.huge, math.huge, -math.huge
    for _, object in ipairs(objects) do
        local bounds = object.getBounds()
        left = math.min(left, bounds.center.x - bounds.size.x / 2)
        right = math.max(right, bounds.center.x + bounds.size.x / 2)
        near = math.min(near, bounds.center.z - bounds.size.z / 2)
        far = math.max(far, bounds.center.z + bounds.size.z / 2)
    end
    Player[color].lookAt({
        position = {(left + right) / 2, objects[1].getPosition().y, (near + far) / 2},
        pitch = 75, yaw = (objects[1].getRotation().y + 180) % 360,
        distance = math.max(12, (right - left) * 0.9, (far - near) * 1.3),
    })
end

local function placeMap(location, map, color, intoView)
    for _, object in ipairs(piecesOnTable("map", location.id)) do
        if noteOf(object).picture == map.id then
            object.highlightOn(HIGHLIGHT, 3)
            return lookAtAll({object}, color)
        end
    end
    local near = spotInView(color, intoView)
    askGrid(map, color, function(grid)
        local length = map.cover and COVER_LENGTH or MAP_LENGTH
        if grid then length = math.max(map.width, map.height) / grid.cell * CELL end
        length = math.min(MAP_MAX_LENGTH, length * sizes.map)
        local position = {0, self.getPosition().y + 1, 0}
        if map.cover then
            local width, height = map.width or 3, map.height or 4
            local unit = length / math.max(width, height)
            local spot = freeSpot(near, width * unit + 0.5, height * unit + 0.5, takenAreas(true))
            position = {spot.x, spot.y + 1, spot.z}
        end
        local object = spawnObject({
            type = "Custom_Tile", position = position, rotation = {0, 180, 0}, sound = false,
        })
        dress(object, "map", location, map, grid)
        whenLoaded(object, function()
            local size = object.getBoundsNormalized().size
            local scale = length / math.max(size.x, size.z)
            object.setScale({scale, 1, scale})
            -- The map sets the grid, it doesn't snap to it.
            object.use_grid = false
            bind(object)
            -- A map wide enough to bury this object goes under it instead.
            local here = self.getPosition()
            if math.abs(here.x - position[1]) < size.x * scale / 2 + 1 and math.abs(here.z - position[3]) < size.z * scale / 2 + 1 then
                self.setPosition({here.x, here.y + 2, here.z})
            end
            whenResting(object, function()
                if matchGrid(object) then Grid.snapping = 3 end
            end)
        end)
    end)
end

-- The whole deck, face down. What is drawn from it here stays here. A card
-- shapes itself to its front.
local function placeDeck(deck, color)
    local there = piecesOnTable("deck", deck.id)
    if #there > 0 then
        for _, object in ipairs(there) do object.highlightOn(HIGHLIGHT, 3) end
        return lookAtAll(there, color)
    end
    local near = spotInView(color, NAME_INTO_VIEW)
    ask(deck.url, function(answer)
        local cards = answer.cards or {}
        if #cards == 0 then return tell(color, deck.name .. " has no pictures in PUM Companion.") end
        local scale, widest = sizes.card, 0
        local flat = {rotX = 0, rotY = 180, rotZ = 180, scaleX = scale, scaleY = 1, scaleZ = scale}
        local ids, pictures, inside = {}, {}, {}
        for i, card in ipairs(cards) do
            widest = math.max(widest, (card.width or 5) / (card.height or 7))
            -- A card's number tells which picture it has: each has its own.
            local picture = {
                FaceURL = card.face, BackURL = card.back, NumWidth = 1, NumHeight = 1, BackIsHidden = true, UniqueBack = false,
            }
            ids[i] = i * 100
            pictures[tostring(i)] = picture
            inside[i] = {
                Name = "CardCustom", CardID = i * 100, CustomDeck = {[tostring(i)] = picture}, Transform = flat,
                Hands = true, HideWhenFaceDown = true,
            }
        end
        -- One card is no deck.
        local data = #cards == 1 and inside[1] or {
            Name = "Deck", DeckIDs = ids, CustomDeck = pictures, ContainedObjects = inside, Transform = flat,
            HideWhenFaceDown = true,
        }
        data.Nickname = deck.name
        data.GMNotes = JSON.encode({pumc = {kind = "deck", id = deck.id}})
        local spot = freeSpot(near, CARD_HEIGHT * widest * scale + 0.5, CARD_HEIGHT * scale + 0.5, takenAreas())
        local object = spawnObjectData({data = data, position = {spot.x, spot.y + 1 + #cards * 0.01, spot.z}, sound = false})
        whenLoaded(object, function() object.highlightOn(HIGHLIGHT, 3) end)
    end, function(failure) tell(color, failure) end)
end

local function sheetScale(width, height)
    return sizes.sheet * math.min(SHEET_SHORT / math.min(width, height), SHEET_LONG / math.max(width, height))
end

local function characterWithSheets(characterId, color)
    local character = findById(story.characters, characterId)
    if not character then return tell(color, "This character isn't in the open story anymore.") end
    if #character.sheets == 0 then return tell(color, character.name .. " has no sheet image in PUM Companion.") end
    return character
end

-- Sheets lie on the table as pages, to read with ALT like any other piece.
-- Once they are all there, asking again goes to them instead.
placeSheets = function(characterId, color, near)
    askStory(function()
        local character = characterWithSheets(characterId, color)
        if not character then return end
        local onTable, missing = {}, false
        for _, object in ipairs(piecesOnTable("sheet", characterId)) do onTable[noteOf(object).picture] = object end
        local taken = takenAreas()
        for _, sheet in ipairs(character.sheets) do
            local there = onTable[sheet.id]
            if there then
                there.highlightOn(HIGHLIGHT, 3)
            else
                missing = true
                local width, height = sheet.width or 3, sheet.height or 4
                local unit = sheetScale(width, height)
                local spot = freeSpot(near, width * unit + 0.5, height * unit + 0.5, taken)
                table.insert(taken, spot)
                local object = spawnObject({
                    type = "Custom_Tile", position = {spot.x, spot.y + 1, spot.z}, rotation = {0, 180, 0}, sound = false,
                })
                dress(object, "sheet", character, sheet)
                whenLoaded(object, function()
                    local size = object.getBoundsNormalized().size
                    local scale = sheetScale(size.x, size.z)
                    object.setScale({scale, 1, scale})
                    object.use_grid = false
                    bind(object)
                    object.highlightOn(HIGHLIGHT, 3)
                end)
            end
        end
        if not missing then
            local there = {}
            for _, object in pairs(onTable) do table.insert(there, object) end
            lookAtAll(there, color)
        end
    end, function(failure) tell(color, failure) end)
end

refresh = function(object, color)
    local note = noteOf(object)
    askStory(function()
        if object == nil then return end
        local isMap = note.kind == "map"
        local item = findById(isMap and story.locations or story.characters, note.id)
        local picture = item and item.portrait
        if item and note.kind ~= "character" then
            local pictures = isMap and item.maps or item.sheets
            picture = findById(pictures, note.picture) or (item.cover and item.cover.id == note.picture and item.cover) or (#pictures == 1 and pictures[1]) or nil
        end
        if not picture then return tell(color, object.getName() .. " isn't in the open story anymore.") end
        local function apply(grid)
            if object == nil then return end
            dress(object, note.kind, item, picture, grid, note)
            whenLoaded(object.reload(), bind)
        end
        if isMap then askGrid(picture, color, apply) else apply() end
    end, function(failure) tell(color, failure) end)
end

------------------------------------------------------------------------ dice --

-- The app is on the host's computer, so only the host can do something about it.
local function tellHost(text)
    for _, player in ipairs(Player.getPlayers()) do
        if player.host then return tell(player.color, text) end
    end
end

-- The app works out which dice these are from the values on their faces.
local function sendThrow(throw)
    local dice = {}
    for _, die in pairs(throw.dice) do
        if die ~= nil then
            local faces = {}
            for _, face in ipairs(die.getRotationValues() or {}) do table.insert(faces, face.value) end
            table.insert(dice, {value = die.getRotationValue(), faces = faces})
        end
    end
    if #dice == 0 then return end
    local headers = {["Content-Type"] = "application/json"}
    WebRequest.custom(BASE_URL .. "/rolls", "POST", true, JSON.encode({dice = dice}), headers, function(request)
        read(request, function(answer)
            if answer.logged then return end
            tellHost(answer.story and "Only dice with numbers can go to the log."
                or "This roll isn't in the log: no story is open in PUM Companion.")
        end, function(failure) tellHost("This roll isn't in the log. " .. failure) end)
    end)
end

-- Dice rolled together, or while others still roll, are one throw.
local function addToThrow(die, color)
    local throw = throws[color]
    if throw then
        throw.dice[die.getGUID()] = die
        throw.since = Time.time
        return
    end
    throw = {dice = {[die.getGUID()] = die}, since = Time.time}
    throws[color] = throw
    local function finish()
        throws[color] = nil
        if sendsRolls then sendThrow(throw) end
    end
    Wait.condition(finish, function()
        if Time.time - throw.since < ROLL_LEAST then return false end
        for _, rolling in pairs(throw.dice) do
            if rolling ~= nil and (rolling.held_by_color or not rolling.resting) then return false end
        end
        return true
    end, ROLL_MOST, finish)
end

------------------------------------------------------------------ the windows --

local function id(name) return "pumc-" .. self.getGUID() .. "-" .. name end
local function handler(name) return self.getGUID() .. "/" .. name end

local function node(tag, attributes, children, value)
    return {tag = tag, attributes = attributes, children = children or {}, value = value}
end

local INK, PAPER, SOFT, EDGE, FADED = "#F2EEE6", "#24211EF5", "#3A3530", "#B79A63", "#857D73"
local BUTTON_COLORS = SOFT .. "|#544C44|#2B2723|#2B2723"

local function button(name, text, onClick, attributes)
    local all = {id = id(name), onClick = handler(onClick), textColor = INK, colors = BUTTON_COLORS, fontSize = 15}
    for key, value in pairs(attributes or {}) do all[key] = value end
    return node("Button", all, nil, text)
end

-- A button showing its text until the app's icon is there.
local function iconButton(name, text, onClick, tooltip, box)
    box = box or {preferredWidth = 48, preferredHeight = 34}
    box.id = id(name .. "Box")
    return node("Panel", box, {
        button(name, text, onClick, {
            width = box.width or 48, height = box.height or 34, fontSize = 13, tooltip = tooltip,
        }),
        node("Image", {
            id = id(name .. "Icon"), active = "false", color = INK, raycastTarget = "false", width = 20, height = 20,
        }),
    })
end

local function sizeXml(kind, label, side)
    return node("Panel", {rectAlignment = side, width = 150, height = 28}, {
        node("Text", {
            color = INK, fontSize = 13, alignment = "MiddleLeft", rectAlignment = "MiddleLeft", width = 46, height = 28,
        }, nil, label),
        button(kind .. "Smaller", "-", "onSize", {
            rectAlignment = "MiddleLeft", offsetXY = "48 0", width = 28, height = 28, tooltip = "Smaller " .. kind .. "s from now on",
        }),
        node("Text", {
            id = id(kind .. "Value"), color = INK, fontSize = 13, alignment = "MiddleCenter",
            rectAlignment = "MiddleLeft", offsetXY = "76 0", width = 44, height = 28,
        }, nil, ""),
        button(kind .. "Larger", "+", "onSize", {
            rectAlignment = "MiddleLeft", offsetXY = "120 0", width = 28, height = 28, tooltip = "Larger " .. kind .. "s from now on",
        }),
    })
end

-- Below the player's name, and above the game's key hints, which grow from the
-- lower right corner.
local CORNER = {rectAlignment = "UpperRight", offsetXY = "-24 -94"}

local function windowXml()
    local rows = {}
    for i = 1, ROWS do
        rows[i] = node("HorizontalLayout", {
            id = id("line" .. i), active = "false", preferredHeight = 34, flexibleHeight = 0, spacing = 4,
            childForceExpandWidth = "false", childForceExpandHeight = "false",
        }, {
            button("row" .. i, "", "onRow", {
                flexibleWidth = 1, preferredHeight = 34, textAlignment = "MiddleLeft", padding = "12 12 0 0",
                resizeTextForBestFit = "true", resizeTextMaxSize = 15, resizeTextMinSize = 9,
            }),
            iconButton("rowView" .. i, "View", "onRowView", "View sheet"),
            iconButton("rowSheet" .. i, "Sheet", "onRowSheet", "Place sheet"),
            iconButton("rowCover" .. i, "Cover", "onRowCover", "Place cover"),
        })
    end
    return node("Panel", {
        id = id("window"), active = "false", visibility = "Host", color = PAPER, outline = EDGE, outlineSize = "1 1",
        width = 340, height = 486, rectAlignment = CORNER.rectAlignment, offsetXY = CORNER.offsetXY,
        allowDragging = "true", returnToOriginalPositionWhenReleased = "false",
    }, {
        node("Text", {
            id = id("title"), color = INK, fontSize = 17, fontStyle = "Bold", alignment = "MiddleLeft",
            rectAlignment = "UpperLeft", offsetXY = "16 -10", width = 130, height = 32, resizeTextForBestFit = "true",
            resizeTextMaxSize = 17, resizeTextMinSize = 10,
        }, nil, "PUM Companion"),
        iconButton("rolls", "Rolls", "onRolls", "", {
            rectAlignment = "UpperRight", offsetXY = "-148 -12", width = 44, height = 28,
        }),
        iconButton("refresh", "Refresh", "onRefresh", "Refresh", {
            rectAlignment = "UpperRight", offsetXY = "-84 -12", width = 58, height = 28,
        }),
        button("minimize", "-", "onMinimize", {
            rectAlignment = "UpperRight", offsetXY = "-50 -12", width = 28, height = 28, tooltip = "Minimize",
        }),
        button("close", "X", "onClose", {
            rectAlignment = "UpperRight", offsetXY = "-16 -12", width = 28, height = 28, tooltip = "Close",
        }),
        -- The decks' icon beside them takes some of their width.
        button("characters", "Characters", "onTab", {
            rectAlignment = "UpperLeft", offsetXY = "16 -50", width = 150, height = 32,
        }),
        button("locations", "Locations", "onTab", {
            rectAlignment = "UpperRight", offsetXY = "-16 -50", width = 150, height = 32,
        }),
        iconButton("decks", "", "onTab", "Decks", {
            rectAlignment = "UpperRight", offsetXY = "-16 -50", width = 32, height = 32, active = "false",
        }),
        node("InputField", {
            id = id("search"), onValueChanged = handler("onSearch"), placeholder = "Search", fontSize = 15,
            textColor = INK, colors = BUTTON_COLORS, rectAlignment = "UpperLeft", offsetXY = "16 -90", width = 240, height = 32,
        }),
        button("back", "<", "onPage", {rectAlignment = "UpperRight", offsetXY = "-50 -90", width = 30, height = 32}),
        button("next", ">", "onPage", {rectAlignment = "UpperRight", offsetXY = "-16 -90", width = 30, height = 32}),
        node("VerticalLayout", {
            rectAlignment = "UpperCenter", offsetXY = "0 -132", width = 308, height = 300, spacing = 4,
            childForceExpandHeight = "false", childAlignment = "UpperCenter",
        }, rows),
        node("Text", {
            id = id("status"), color = INK, fontSize = 14, alignment = "MiddleCenter",
            rectAlignment = "UpperCenter", offsetXY = "0 -152", width = 290, height = 120, active = "false",
        }, nil, ""),
        node("Panel", {id = id("sizes"), rectAlignment = "LowerCenter", offsetXY = "0 14", width = 308, height = 28}, {
            sizeXml("token", "Token", "MiddleLeft"),
            sizeXml("sheet", "Sheet", "MiddleRight"),
        }),
        node("Panel", {id = id("mapSizes"), rectAlignment = "LowerCenter", offsetXY = "0 14", width = 308, height = 28}, {
            sizeXml("map", "Map", "MiddleLeft"),
        }),
        node("Panel", {id = id("cardSizes"), rectAlignment = "LowerCenter", offsetXY = "0 14", width = 308, height = 28}, {
            sizeXml("card", "Card", "MiddleLeft"),
        }),
    })
end

-- The window while minimized, where its top right corner was.
local function minimizedXml()
    return button("minimized", "PUMC", "openWindow", {
        active = "false", visibility = "Host", rectAlignment = CORNER.rectAlignment, offsetXY = CORNER.offsetXY,
        width = 72, height = 32, outline = EDGE, outlineSize = "1 1", tooltip = "Open PUM Companion",
    })
end

-- A sheet to look at without placing it: as high as the screen allows, and one
-- too wide for that scrolls sideways.
local function viewXml()
    return node("Panel", {
        id = id("view"), active = "false", visibility = "Host", color = PAPER, outline = EDGE, outlineSize = "1 1",
        width = 400, height = 400, rectAlignment = "MiddleLeft", offsetXY = "24 0",
    }, {
        node("Text", {
            id = id("viewTitle"), color = INK, fontSize = 17, fontStyle = "Bold", alignment = "MiddleLeft",
            rectAlignment = "UpperLeft", offsetXY = "16 -8", width = 260, height = 32, resizeTextForBestFit = "true",
            resizeTextMaxSize = 17, resizeTextMinSize = 10,
        }, nil, ""),
        button("viewClose", "X", "onViewClose", {rectAlignment = "UpperRight", offsetXY = "-10 -10", width = 28, height = 28}),
        button("viewNext", ">", "onViewTurn", {rectAlignment = "UpperRight", offsetXY = "-46 -10", width = 28, height = 28}),
        button("viewBack", "<", "onViewTurn", {rectAlignment = "UpperRight", offsetXY = "-78 -10", width = 28, height = 28}),
        node("Image", {
            id = id("viewImage"), preserveAspect = "true", rectAlignment = "LowerCenter", offsetXY = "0 8", width = 384, height = 340,
        }),
        node("HorizontalScrollView", {
            id = id("viewScroll"), rectAlignment = "LowerCenter", offsetXY = "0 8", width = 384, height = 340,
            color = "#00000000", scrollSensitivity = 60,
            horizontalScrollbarVisibility = "AutoHide", verticalScrollbarVisibility = "AutoHide", movementType = "Clamped",
            scrollbarBackgroundColor = PAPER, scrollbarColors = EDGE .. "|" .. INK .. "|" .. INK .. "|" .. INK,
        }, {
            node("Image", {id = id("viewWide"), preserveAspect = "true", width = 384, height = 340, rectAlignment = "UpperLeft"}),
        }),
    })
end

-- The screen belongs to every object on the table: ours is added beside what
-- is already there, once, and only its own parts change afterwards.
local function withWindows(run)
    if UI.getAttribute(id("window"), "id") then return run() end
    shownIcons = {}
    local xml = UI.getXmlTable() or {}
    table.insert(xml, viewXml())
    table.insert(xml, windowXml())
    table.insert(xml, minimizedXml())
    UI.setXmlTable(xml)
    Wait.condition(function() Wait.frames(run, 2) end, function()
        return not UI.loading and UI.getAttribute(id("window"), "id") ~= nil
    end, 5)
end

-- Saved tables keep the windows: they are built again after a load, so a newer
-- script never meets an older layout.
local function removeWindows()
    local kept, found = {}, false
    for _, element in ipairs(UI.getXmlTable() or {}) do
        local elementId = element.attributes and element.attributes.id
        if elementId and elementId:sub(1, #id("")) == id("") then
            found = true
        else
            table.insert(kept, element)
        end
    end
    if not found then return end
    -- An empty table would leave the screen as it is.
    if #kept > 0 then UI.setXmlTable(kept) else UI.setXml("") end
end

local function entries()
    local list = {}
    if not story then return list end
    local wanted = query:lower()
    local function add(entry)
        if entry.label:lower():find(wanted, 1, true) then table.insert(list, entry) end
    end
    if tab == "characters" then
        for _, character in ipairs(story.characters) do add({label = character.name, item = character}) end
        return list
    end
    if tab == "decks" then
        for _, deck in ipairs(story.decks or {}) do add({label = deck.name, item = deck, isDeck = true}) end
        return list
    end
    for _, location in ipairs(story.locations) do
        for i, map in ipairs(location.maps) do
            local label = location.name
            if #location.maps > 1 then label = label .. ", map " .. i end
            add({label = label, item = location, map = map})
        end
    end
    return list
end

local function showIcon(name, url)
    if not url or shownIcons[name] == url then return end
    shownIcons[name] = url
    UI.setAttribute(id(name), "text", "")
    UI.setAttributes(id(name .. "Icon"), {image = url, active = "true"})
end

local function showIcons()
    if not icons then return end
    if icons.refresh and icons.dice and not shownIcons.refresh then
        showIcon("refresh", icons.refresh)
        showIcon("rolls", icons.dice)
        -- Smaller than their text, which leaves the story's name more room.
        for _, name in ipairs({"refresh", "refreshBox", "rolls", "rollsBox"}) do UI.setAttribute(id(name), "width", 28) end
        UI.setAttribute(id("rollsBox"), "offsetXY", "-118 -12")
        UI.setAttribute(id("title"), "width", 172)
    end
    showIcon("decks", icons.decks)
    for i = 1, ROWS do
        for name, url in pairs({["rowView" .. i] = icons.view, ["rowSheet" .. i] = icons.sheet, ["rowCover" .. i] = icons.cover}) do
            showIcon(name, url)
        end
    end
end

local function showRolls()
    UI.setAttributes(id("rolls"), {
        textColor = sendsRolls and EDGE or INK,
        tooltip = sendsRolls and "Dice rolls go to the log" or "Send dice rolls to the log",
    })
    UI.setAttribute(id("rollsIcon"), "color", sendsRolls and EDGE or FADED)
end

-- An app without the Decks & Cards extra sends none, and has no button for them.
local function showDecksTab()
    local has = story ~= nil and story.decks ~= nil
    if tab == "decks" and story and not has then tab = "characters" end
    UI.setAttribute(id("decksBox"), "active", has and "true" or "false")
    UI.setAttribute(id("decksIcon"), "color", tab == "decks" and EDGE or INK)
    for _, name in ipairs({"characters", "locations"}) do UI.setAttribute(id(name), "width", has and 130 or 150) end
    UI.setAttribute(id("locations"), "offsetXY", has and "-56 -50" or "-16 -50")
end

local function show(message)
    showDecksTab()
    local list = message and {} or entries()
    local pages = math.max(1, math.ceil(#list / ROWS))
    page = math.max(1, math.min(page, pages))
    if not message and #list == 0 then
        if query ~= "" then message = "No matches."
        elseif tab == "characters" then message = "This story has no characters yet."
        elseif tab == "decks" then message = "This story has no decks in play. Add them under Tables & Cards in PUM Companion."
        else message = "This story has no locations yet." end
    end
    showIcons()
    showRolls()
    for i = 1, ROWS do
        local entry = list[(page - 1) * ROWS + i]
        if entry then UI.setAttribute(id("row" .. i), "text", entry.label) end
        UI.setAttribute(id("line" .. i), "active", entry and "true" or "false")
        local hasSheet = entry and entry.item.sheets and #entry.item.sheets > 0
        UI.setAttribute(id("rowSheet" .. i .. "Box"), "active", hasSheet and "true" or "false")
        UI.setAttribute(id("rowView" .. i .. "Box"), "active", hasSheet and "true" or "false")
        local hasCover = entry and entry.map and entry.item.cover
        UI.setAttribute(id("rowCover" .. i .. "Box"), "active", hasCover and "true" or "false")
    end
    UI.setValue(id("status"), message or "")
    UI.setAttribute(id("status"), "active", message and "true" or "false")
    UI.setAttribute(id("sizes"), "active", tab == "characters" and "true" or "false")
    UI.setAttribute(id("mapSizes"), "active", tab == "locations" and "true" or "false")
    UI.setAttribute(id("cardSizes"), "active", tab == "decks" and "true" or "false")
    for kind, size in pairs(sizes) do UI.setValue(id(kind .. "Value"), "x" .. size) end
    UI.setValue(id("title"), story and story.story or "PUM Companion")
    UI.setAttribute(id("characters"), "textColor", tab == "characters" and EDGE or INK)
    UI.setAttribute(id("locations"), "textColor", tab == "locations" and EDGE or INK)
    UI.setAttribute(id("back"), "interactable", page > 1 and "true" or "false")
    UI.setAttribute(id("next"), "interactable", page < pages and "true" or "false")
end

local function load()
    askStory(function() show() end, function(failure)
        story = nil
        show(failure)
    end)
end

local function showView()
    local sheet = viewed.sheets[viewedIndex]
    local title = viewed.name
    if #viewed.sheets > 1 then title = title .. ", sheet " .. viewedIndex .. " of " .. #viewed.sheets end
    local height = VIEW_HEIGHT
    local width = height * (sheet.width or 3) / (sheet.height or 4)
    local room = math.min(width, VIEW_WIDTH)
    UI.setAttributes(id("view"), {width = room + 16, height = height + 56, active = "true"})
    local wide = width > VIEW_WIDTH
    UI.setAttribute(id("viewImage"), "active", wide and "false" or "true")
    UI.setAttribute(id("viewScroll"), "active", wide and "true" or "false")
    if wide then
        UI.setAttributes(id("viewScroll"), {width = room, height = height, horizontalNormalizedPosition = 0})
        UI.setAttributes(id("viewWide"), {width = width, height = height - SCROLLBAR, image = sheet.url})
    else
        UI.setAttributes(id("viewImage"), {width = width, height = height, image = sheet.url})
    end
    UI.setValue(id("viewTitle"), title)
    local more = #viewed.sheets > 1 and "true" or "false"
    UI.setAttribute(id("viewBack"), "active", more)
    UI.setAttribute(id("viewNext"), "active", more)
end

viewSheets = function(characterId, color)
    askStory(function()
        local character = characterWithSheets(characterId, color)
        if not character then return end
        viewed = character
        viewedIndex = 1
        withWindows(showView)
    end, function(failure) tell(color, failure) end)
end

------------------------------------------------------------------- the events --

function openWindow()
    withWindows(function()
        UI.setAttribute(id("minimized"), "active", "false")
        UI.setAttribute(id("window"), "active", "true")
        show(story == nil and "Asking PUM Companion..." or nil)
        load()
    end)
end

function onClose() UI.setAttribute(id("window"), "active", "false") end
function onMinimize()
    onClose()
    UI.setAttribute(id("minimized"), "active", "true")
end
function onRefresh() load() end

function onRolls(player)
    sendsRolls = not sendsRolls
    showRolls()
    tell(player.color, sendsRolls and "Dice rolled on this table now go to the log of the story open in PUM Companion."
        or "Dice rolls no longer go to PUM Companion.")
end

function onTab(_, _, pressed)
    tab = pressed == id("decks") and "decks" or pressed == id("locations") and "locations" or "characters"
    page = 1
    if story then show() else load() end
end

function onSearch(_, text)
    query = text or ""
    page = 1
    if story then show() end
end

function onPage(_, _, pressed)
    page = page + (pressed == id("next") and 1 or -1)
    show()
end

function onRow(player, _, pressed)
    local row = tonumber(pressed:match("row(%d+)$"))
    local entry = row and entries()[(page - 1) * ROWS + row]
    if not entry then return end
    if entry.isDeck then placeDeck(entry.item, player.color)
    elseif entry.map then placeMap(entry.item, entry.map, player.color, NAME_INTO_VIEW)
    else placeCharacter(entry.item, player.color) end
end

function onViewClose() UI.setAttribute(id("view"), "active", "false") end

function onViewTurn(_, _, pressed)
    if not viewed then return end
    viewedIndex = (viewedIndex + (pressed == id("viewNext") and 0 or -2)) % #viewed.sheets + 1
    showView()
end

function onSize(_, _, pressed)
    local kind = pressed:match("(%l+)Larger$") or pressed:match("(%l+)Smaller$")
    if not sizes[kind] then return end
    local step = pressed:find("Larger", 1, true) and SIZE_STEP or -SIZE_STEP
    sizes[kind] = math.max(SIZE_LEAST, math.min(SIZE_MOST, sizes[kind] + step))
    UI.setValue(id(kind .. "Value"), "x" .. sizes[kind])
end

function onRowView(player, _, pressed)
    local row = tonumber(pressed:match("rowView(%d+)$"))
    local entry = row and entries()[(page - 1) * ROWS + row]
    if entry then viewSheets(entry.item.id, player.color) end
end

function onRowSheet(player, _, pressed)
    local row = tonumber(pressed:match("rowSheet(%d+)$"))
    local entry = row and entries()[(page - 1) * ROWS + row]
    if entry then placeSheets(entry.item.id, player.color, spotInView(player.color, SHEET_INTO_VIEW)) end
end

function onRowCover(player, _, pressed)
    local row = tonumber(pressed:match("rowCover(%d+)$"))
    local entry = row and entries()[(page - 1) * ROWS + row]
    if entry and entry.item.cover then placeMap(entry.item, entry.item.cover, player.color, SHEET_INTO_VIEW) end
end

-- The table's own menu can't drop a single entry again, so the table keeps one
-- for good, and it opens whichever of these objects came last.
local TABLE_MENU = [[
addContextMenuItem("PUM Companion", function(color)
    local object = getObjectFromGUID(pumcObject)
    if object then object.call("openWindow") else broadcastToColor("The PUM Companion object isn't on the table.", color) end
end)]]

function addTableMenu()
    Global.setVar("pumcObject", self.getGUID())
    if Global.getVar("pumcTableMenu") then return end
    Global.setVar("pumcTableMenu", true)
    Global.executeScript(TABLE_MENU)
end

function onSave() return JSON.encode({sizes = sizes, rolls = sendsRolls}) end

function onLoad(saved)
    local ok, state = pcall(JSON.decode, saved or "")
    if ok and type(state) == "table" then
        for kind in pairs(sizes) do sizes[kind] = tonumber((state.sizes or {})[kind]) or 1 end
        sendsRolls = state.rolls == true
    end
    removeWindows()
    self.createButton({
        click_function = "openWindow", function_owner = self, label = "PUM\nCompanion",
        position = {0, 0.55, 0}, width = 470, height = 470, font_size = 88,
        color = {0.14, 0.13, 0.12}, font_color = {0.95, 0.93, 0.9},
    })
    addTableMenu()
    for _, object in ipairs(getObjects()) do bind(object) end
end

function onObjectSpawn(object)
    whenLoaded(object, bind)
end

function onObjectDrop(_, object)
    local note = noteOf(object)
    if note and note.grid then whenResting(object, function() matchGrid(object) end) end
end

function onObjectRandomize(object, color)
    if sendsRolls and object.type == "Dice" then addToThrow(object, color or "") end
end

function onDestroy()
    removeWindows()
end
