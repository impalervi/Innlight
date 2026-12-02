# AGENTS.md

For a coding agent adding LibSharedScrollsNetwork-3.0 to a World of Warcraft add-on. Written for r9. README.md beside this file covers the same calls for people.

## What it does

A Scroll of Liminal Passage (item 213548) takes a mage to a party member while both rest at an inn or in a city. This library keeps one list of players who are resting and happy for a mage to come. Every add-on that carries it shares that list.

The library lists the player, answers mages who ask, sends the party invite, keeps the list of who's listed, and asks to visit. It shows nothing and saves nothing. The add-on you're working on keeps the settings, draws the window, and runs the trip: taking the invite, reading the scroll, taking the summon.

## Rules

- Copy the `LibSharedScrollsNetwork-3.0` folder into the add-on's `Libs` folder as it is. Don't edit, rename or trim it. LibStub runs the newest copy any loaded add-on carries, so the running copy is never older than the one you ship.
- Use only the calls listed here. `lib.hosts`, `lib.net`, `lib.listing` and every other field are internal and change between versions.
- Don't join the channel `LiminalPassageNet` or send on the prefix `LiminalPassage` yourself. The library does both.
- If the add-on already lists players on `LiminalPassageNet` with its own code, add `## X-SharedScrollsNetwork-OwnCode: 1` to its toc. The library then leaves listing to that code, so the player isn't listed twice.
- Never set a password on the channel, and never kick, ban or moderate anyone in it. Every add-on's players share it, so a password or a ban takes them off the list.
- Every add-on that carries the library shares one listing switch, and the last `SetOpen` call wins. Call it only from the add-on's own list-me setting.
- Text from other players arrives cleaned: no `|` codes, no line breaks, at most 48 bytes a field. Anyone can send any text, so show it as plain text and never run it or put it in a macro.
- If the add-on keeps its own list of hosts, merge the two by name. Otherwise a player on both shows up twice.

## Add it

In the toc:

```
Libs\LibSharedScrollsNetwork-3.0\lib.xml
```

In the code:

```lua
local hosts = LibStub("LibSharedScrollsNetwork-3.0")
```

## List the player (any class)

```lua
-- at PLAYER_LOGIN, and whenever the player flips your switch
hosts:SetOpen(MyAddonDB.listMe)

-- whether they're listed right now, and why not
local listed, why = hosts:ListingStatus() -- "off", "owncode", "notresting", "finder", "full"

hosts.RegisterCallback(MyAddon, "ListingChanged", function(_, on, why) MyAddon:ShowSwitch(on, why) end)
hosts.RegisterCallback(MyAddon, "Coming", function(_, name, mage) end) -- mage.full, .zone, .level, .class
hosts.RegisterCallback(MyAddon, "Cancelled", function(_, name) end)
hosts.RegisterCallback(MyAddon, "Arrived", function(_, name) end)
```

With the switch on, the player is listed while resting at an inn or in a city, out of the group finder, with room in the group. A sleeping bag doesn't count, except in one of the six capitals. The library answers every mage and sends the invite itself. Keep the switch in your own saved variables, because the library forgets it when the UI reloads or the player logs out.

## Show who's listed

```lua
function MyAddon:OnShow() hosts:Refresh(false, MyAddon) end -- joins if needed and asks who's listed
function MyAddon:OnHide() hosts:Release(MyAddon) end        -- optional: lets the channel go

hosts.RegisterCallback(MyAddon, "HostsChanged", function()
  for name, h in hosts:IterateHosts() do
    -- h.zone, h.subzone, h.class ("PRIEST"), h.level, h.faction, h.since (listed since, time()),
    -- h.server (a number, or nil when the host's add-on doesn't send it, as r4 and older don't),
    -- h.audience ("friends" or nil), h.map (a uiMapID), h.x and h.y (0 to 1 on that map),
    -- the last three nil when the host's add-on doesn't send them, as r5 and older don't
  end
end)
```

The list never includes the player. It's sorted by zone, then name.

## Visit (mages only)

```lua
local ok, why = hosts:Ask(name) -- false: "notlisted", "asking", "notmage"

hosts.RegisterCallback(MyAddon, "Answered", function(_, name, yes, detail)
  -- yes: detail is nil, or the host's party leader, who sends the invite instead
  -- no: "closed", "rest", "combat", "busy", "no", "noanswer", "offline", "unlisted"
end)
```

After a yes, the add-on runs the trip:

1. Accept the party invite only from the host, or from the leader named in `Answered`. Close the invite popup only once the player is in the group, because closing it earlier declines.
2. The player reads the scroll on the host. The game needs a key press or click for that, so give them a secure action button with this macro, where N is the host's party slot: `/target partyN` then `/use [@partyN] item:213548`. Code can't use the item for them.
3. Accept `CONFIRM_SUMMON` only when the summoner is the host.
4. Once there, call `hosts:Arrived(name)`, and leave the group if the player joined it only for the trip. To stop at any point, call `hosts:Cancel(name)`.

No answer in 30 seconds is a no. A host who turns the player away twice in a row drops off their list until the next login, and gets a no if they ask the player. Busy, in a fight, not resting or a full group counts half, so those take four in a row.

## Features to tell the user about

The person you're working for may not know these exist. Offer the ones that fit their add-on. `SetSpareSlots`, `SetInviteCheck` and `SetAudience` stay off until the add-on calls them, and the library forgets them when the UI reloads, so call them at login. Call `Refresh` and `Release` as your window opens and closes. The rest are fields and callbacks to read.

| Feature | Calls | What it's for |
| --- | --- | --- |
| Let the channel go | `Refresh(force, owner)`, `Release(owner)` | The library leaves the channel 30 seconds after every owner lets go, unless the switch is on, a loaded add-on lists the player with its own code, or a trip is under way (an ask waiting or said yes to, or a mage on the way to the player). `IsConnected()` then returns `false, "idle"`. A `Refresh` with no owner keeps the channel for the session. |
| Keep chat slots free | `SetSpareSlots(n)` | The library joins only while more than `n` chat channel slots are free (`n` up to 9), so players with many channels keep room for their own. |
| Confirm each visitor | `SetInviteCheck(owner, fn)` | A popup such as "Let Jaina come?" before each invite. |
| Friends and guild only | `SetAudience("friends")` | Only players who have the player on their friends list, or share a guild, see them listed. The library turns away anyone not on the player's own friends list or in their guild. |
| Servers | `host.server`, `MyServer()` | Show or group hosts by server. Hosts on servers the player can't whisper are left off by the library already. |
| Map spot | `host.map`, `host.x`, `host.y` | Pin hosts on the world map, or show how far each one is. They work with `C_Map` the way the player's own position does. |
| Connection | `IsConnected()`, `ConnectionChanged` | A "Connecting..." line in the window. |
| Updates | `NewerProtocol` | Tell the player once that an update is due: players are sending a newer version of the messages. |

```lua
hosts:SetSpareSlots(2)
hosts:SetAudience(MyAddonDB.friendsOnly and "friends" or "all")

hosts:SetInviteCheck(MyAddon, function(name, mage, answer)
  -- return true or false now, or nothing and call answer(true) or answer(false) later;
  -- false, "busy" (or answer(false, "busy")) for "not right now"
  MyAddon:Confirm(name .. " wants to come. Let them?", answer)
end)
```

Every add-on's check has to say yes. A check that errors counts as a no. A no with "busy" counts half against the host, like the library's own busy, so use it for "one at a time". With no answer in 20 seconds, the mage hears "busy".

## All calls

| Call | Returns |
| --- | --- |
| `SetOpen(on)` | The switch, as set. |
| `IsOpen()` | The switch. |
| `ListingStatus()` | `true`, or `false` and why. |
| `Refresh(force, owner)` | `true` when it asked who's listed. At most every 30 seconds unless `force`, and only in the first 90 seconds on the channel. |
| `Release(owner)` | Nothing. Errors without an owner. |
| `SetSpareSlots(n)` | The number kept free, at most 9. |
| `SetInviteCheck(owner, fn)` | Nothing. `fn` nil removes the check. |
| `SetAudience(who)` | `"friends"` or `"all"`. |
| `MyServer()` | The player's server number, or `nil`. |
| `GetHosts()` | A list of copies. Changing them changes nothing. |
| `IterateHosts()` | `for name, host in hosts:IterateHosts()`. |
| `GetHost(name)` | One host, or `nil`. A first name works when only one listed player has it. |
| `IsConnected()` | `true`, or `false` and why: `"joining"`, `"slots"`, `"idle"`, `"password"`, `"banned"`, `"left"`, or `nil` while waiting to join. |
| `Ask(name)` | `true`, or `false` and why. |
| `Cancel(name)` | `true` if there was an ask to cancel. |
| `Arrived(name)` | `true` if that host had said yes. |
| `OwnCodeHere()` | The name of a loaded add-on with the OwnCode line, or `nil`. |

Callbacks: `HostsChanged`, `ListingChanged`, `Answered`, `Coming`, `Cancelled`, `Arrived`, `ConnectionChanged`, `NewerProtocol`. Register with `hosts.RegisterCallback(owner, "Event", "Method")` or a function, and undo with `hosts.UnregisterCallback(owner, "Event")` or `hosts.UnregisterAllCallbacks(owner)`.

## Before you finish

- `SetOpen` runs at login with the saved switch, and again on every change.
- `Refresh` and `Release` use the same owner.
- An invite check answers within 20 seconds.
- Nothing reads the library's internal fields.
- Text from other players goes on screen as plain text.
- The scroll is read from a secure button the player presses, never from code.
