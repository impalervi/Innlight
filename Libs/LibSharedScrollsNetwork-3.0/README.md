# LibSharedScrollsNetwork-3.0

A Scroll of Liminal Passage takes a mage to a party member while both are resting. This library keeps one shared list of players who are resting at an inn or in a city and happy for a mage to come. Players on every add-on that carries it are on the same list.

A listed player takes any mage who asks, unless your add-on wants a say. The library answers and sends the invite. The rest of the visit, the scroll and the summon, is up to the mage's add-on. The library shows nothing and saves nothing.
```
What this library handles:

Listing your player

Call SetOpen(true) while your player's "list me" switch is on. That's the only call a host needs.
They're listed whenever they rest at an inn or in a city, aren't in the group finder, and have room (alone, or leading a party under 5). Resting in a Cozy Sleeping Bag doesn't count, since the scroll can't reach a player there, unless they're in one of the six capitals anyway.
They come off the list when they leave, switch off, or fill up.

Answering mages

Every ask gets an answer automatically. The library sends the party invite and tells the mage yes.
It says no only for what the game shows: not resting, in a fight, no room, 4 mages already on the way, or someone on the player's ignore list.
It also says no to anyone who isn't a mage, to a mage who let two invites in a row go by, and to a host who turned the player away twice.
Optional: your add-on can say yes or no before each invite, or list the player for friends and guildmates only.
You hear about each visit through Coming, Cancelled and Arrived.

The shared list

GetHosts, IterateHosts and the HostsChanged callback give everyone listed on any add-on that carries the library: name, zone, subzone, where on the map, class, level, server number, and how long they've been listed.
Ask(name) asks to visit. Answered comes back with yes, or the reason for a no. No answer in 30 seconds counts as a no.
A host who turns a mage away twice in a row drops off that mage's list until the mage logs in again, and gets a no if they ask that mage. Busy, in a fight, not resting or full counts half.
A host the mage can't whisper stays off their list until the host lists again.

The channel

The library joins one hidden chat channel. Optional: leave it when your add-on is done, and keep chat slots free.

* Everything else is up to your add-on.
```

## Add your players

Copy the `LibSharedScrollsNetwork-3.0` folder into your add-on's `Libs` folder and add one line to your toc:

```
Libs\LibSharedScrollsNetwork-3.0\lib.xml
```

Pass your player's switch to the library at login, and again whenever they flip it:

```lua
local hosts = LibStub("LibSharedScrollsNetwork-3.0")
hosts:SetOpen(MyAddonDB.listMe)
```

While the switch is on and the player rests, they're on everyone's list. The library says no only for what the game shows: not resting, in a fight, a full group, four mages already on the way, or a player they ignore. It also says no to anyone who isn't a mage, to a mage who turned down or let lapse two invites in a row, and to a host who turned the player away twice. A mage who joins starts over.

To tell your player who's coming:

```lua
function MyAddon:Coming(_, name, mage)
  -- mage.full, mage.zone, mage.level, mage.class
end
hosts.RegisterCallback(MyAddon, "Coming")
```

## Show who's listed

```lua
function MyAddon:HostsChanged()
  for name, h in hosts:IterateHosts() do
    -- h.zone, h.subzone, h.class ("PRIEST"), h.level, h.since (listed since, time()),
    -- h.map, h.x, h.y (where they stand, or nil)
  end
end
hosts.RegisterCallback(MyAddon, "HostsChanged")

hosts:Refresh() -- when your list opens
```

**If your add-on already has its own list, merge the two by name.** Otherwise a player on both shows up twice.

Each host has `server`, their server number from their GUID (`nil` when the host's add-on doesn't send it, as versions before r5 don't). `hosts:MyServer()` gives the player's. Some servers share the channel but can't whisper each other, so a mage there can't ask. When a whisper to a host comes back "no player named", the host stays off the list until they list again. Once two hosts from one server do that, the library leaves that whole server off for the session. It never does that to the player's own server.

Each host also has `map`, the map they're on (a uiMapID), and `x` and `y`, from 0 to 1 across and down that map, to a thousandth. They work with `C_Map` and the world map the way the player's own position does. All three are `nil` when the host's add-on doesn't send them, as versions before r6 don't, or when the game won't say where the host is.

What other players send arrives as plain text: no `|` codes, no line breaks, at most 48 bytes a field. It's safe to show as it is.

## Ask to visit

```lua
function MyAddon:Answered(_, name, yes, detail)
  if yes then
    -- take their invite, read the scroll, take the summon
    -- detail is nil, or their party leader, who sends the invite
  else
    -- detail says why: "closed", "rest", "combat", "busy", "no",
    -- "noanswer", "offline" or "unlisted"
  end
end
hosts.RegisterCallback(MyAddon, "Answered")

local ok, why = hosts:Ask("Jaina") -- whole name, or a first name only one listed player has
-- why: "notlisted", "asking", or "notmage" (only a mage reads the scroll)
```

When you get there, call `hosts:Arrived("Jaina")`. If you stop, call `hosts:Cancel("Jaina")`.

A player who turns yours away twice in a row, with a no, no answer, or a yes and no invite, drops off your list until you log in again, and gets a no if they ask yours. Busy, in a fight, not resting or a full group counts half, so those take four in a row.

## Let the channel go

The library joins the channel on the first `Refresh` or `SetOpen(true)` and, by default, stays for the session. Your add-on can let it go instead. Pass an owner to `Refresh`, and call `Release` with the same owner when your list closes:

```lua
hosts:Refresh(false, MyAddon) -- when your list opens
hosts:Release(MyAddon)        -- when it closes
```

Every add-on that carries the library shares one copy, so one add-on's `Release` doesn't cut off the others. The library leaves 30 seconds after the last owner lets go, as long as the player's switch is off, no loaded add-on lists them with its own code, and no trip is under way: no ask waiting or said yes to, and no mage on the way to the player. A `Refresh` with no owner holds the channel for the session. `IsConnected()` then returns `false, "idle"`, `ConnectionChanged` fires with `"idle"`, and the list empties. The next `Refresh` joins again.

To leave chat channel slots for your player's own channels:

```lua
hosts:SetSpareSlots(2) -- join only while more than 2 slots are free
```

While there aren't enough free slots, `IsConnected()` returns `false, "slots"`. The library joins once a slot frees up. `n` goes up to 9. `0` turns the check off, which is the default.

The library keeps its channel out of the chat window. After it whispers a player, it also hides the game's "No player named" line about them for 10 seconds.

## Have a say before each invite

Add a check, and the library asks it before each invite. Return `true` or `false`, or return nothing and call `answer` later, for example from a popup:

```lua
hosts:SetInviteCheck(MyAddon, function(name, mage, answer)
  -- mage.full, mage.zone, mage.level, mage.class
  MyAddon:ShowInvitePopup(name, answer) -- later: answer(true) or answer(false)
end)
```

Every add-on's check has to say yes. A no reaches the mage as `"no"`. For "not right now", say no with `"busy"`: `return false, "busy"` or `answer(false, "busy")`. Busy counts half against the host on the mage's side, so a host who takes one mage at a time doesn't drop off their list. With no word in 20 seconds the mage hears `"busy"`. A check that errors says no, and the error goes to the game's error handler. `SetInviteCheck(MyAddon, nil)` removes yours.

To list the player for friends and guildmates only:

```lua
hosts:SetAudience("friends") -- or "all", the default
```

Other players see them listed only if they have the player on their friends list or share a guild. The library says no to anyone who asks who isn't on the player's own friends list or in their guild.

## Calls

| Call | Does |
| --- | --- |
| `SetOpen(on)` | Lists the player whenever they rest (`true`), or takes them off (`false`). |
| `IsOpen()` | The switch. |
| `ListingStatus()` | `true`, or `false` and why: `"off"`, `"owncode"`, `"notresting"`, `"finder"`, `"full"`. |
| `Refresh(force, owner)` | Joins if needed and asks who's listed, at most every 30 seconds unless `force`, and only in the first 90 seconds on the network. With an `owner`, the channel can be let go later with `Release(owner)`. |
| `Release(owner)` | Your add-on is done with the channel. The library leaves 30 seconds after the last owner lets go. |
| `SetSpareSlots(n)` | Joins only while more than `n` chat channel slots are free, `n` up to 9. `0` turns it off. |
| `SetInviteCheck(owner, fn)` | `fn(name, mage, answer)` has a say before each invite. `nil` removes it. |
| `SetAudience(who)` | `"friends"` lists the player for friends and guildmates only. `"all"` is the default. |
| `MyServer()` | The player's server number. |
| `GetHosts()` | Everyone listed, by town then name, never the player: `{ name, full, zone, subzone, class, level, faction, since, heard, server, audience, map, x, y }`. `audience` is `"friends"` or `nil`. |
| `IterateHosts()` | `for name, host in hosts:IterateHosts()`. |
| `GetHost(name)` | One listed player, or `nil`. |
| `IsConnected()` | `true` when the network's channel is joined, or `false` and why: `"joining"`, `"slots"`, `"idle"`, `"password"`, `"banned"`, `"left"`, or `nil` while it waits to join. Shut out, it tries again by itself. |
| `Ask(name)` | Asks to come. `true`, or `false` and why: `"notlisted"`, `"asking"`, `"notmage"`. No answer in 30 seconds is a no. |
| `Cancel(name)` | Tells them you aren't coming. |
| `Arrived(name)` | Tells them you got there. |
| `OwnCodeHere()` | The name of a loaded add-on that lists the player with its own code, or `nil`. |

## Callbacks

`hosts.RegisterCallback(owner, "Event", "Method")` calls `owner:Method("Event", ...)`. A function in place of the method name gets `("Event", ...)`, or `(arg, "Event", ...)` with a fourth argument `arg`. `hosts.UnregisterCallback(owner, "Event")` and `hosts.UnregisterAllCallbacks(owner)` undo it.

| Event | Arguments |
| --- | --- |
| `HostsChanged` | none |
| `ListingChanged` | `on`, `why` (as `ListingStatus`) |
| `Answered` | `name`, `yes`, and the leader's name or why |
| `Coming` | `name`, `mage`: `{ full, zone, level, class }` |
| `Cancelled` | `name` |
| `Arrived` | `name` |
| `ConnectionChanged` | `on`, `why` (as `IsConnected`), when the channel is joined or left, or someone shuts the player out |
| `NewerProtocol` | `version`, once, when 3 players are heard sending a newer version of the messages |

## One add-on per player

Only one add-on on a computer should list a player. An add-on that already lists players on this channel with its own code adds this line to its toc, and the library steps aside for it: `ListingStatus()` returns `false, "owncode"`. Showing the list and asking still work.

```
## X-SharedScrollsNetwork-OwnCode: 1
```

## Versions

LibStub loads the newest copy any add-on carries, and it takes over the older copy's list and callbacks. A change that would break add-ons becomes LibSharedScrollsNetwork-4.0.
