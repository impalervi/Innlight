-- Luacheck config for Innlight WoW addon

std = "lua51"
max_line_length = false  -- WoW addon code often has long lines

-- Suppress common WoW addon patterns
ignore = {
    "211/ADDON",  -- unused variable 'ADDON' (standard `local ADDON, NS = ...` boilerplate)
    "212/self",   -- unused argument 'self' (WoW callback/mixin signatures)
}

-- Exclude vendored libraries.
exclude_files = {
    "Data/Reveal.lua",
    "Libs/",
}

-- WoW API read-only globals
read_globals = {
    -- C_* namespace APIs
    "C_ChatInfo",
    "C_ClassColor",
    "C_FriendList",
    "C_Item",
    "C_Map",
    "C_MapExplorationInfo",
    "strsplit",
    "C_PartyInfo",
    "C_Timer",
    "C_Texture",

    -- Map canvas mixins/templates
    "MapCanvasMixin",
    "MapCanvasPinMixin",
    "Mixin",
    "MapCanvasDataProviderMixin",
    "MapCanvasScrollControllerMixin",

    -- Global frames/objects
    "GameFontHighlightSmall",
    "GameTooltip",
    "UIParent",
    "UISpecialFrames",
    "LFGWhoListFrame",
    "RAID_CLASS_COLORS",

    -- Global functions
    "ButtonFrameTemplate_HidePortrait",
    "ChatFrame_OpenChat",
    "ChatFrameUtil",
    "CreateFrame",
    "CreateFramePool",
    "CreateFromMixins",
    "CreateVector2D",
    "GetBuildInfo",
    "GetCursorPosition",
    "GetTime",
    "InviteUnit",
    "IsResting",
    "issecretvalue",
    "JoinTemporaryChannel",
    "PlaySound",
    "SendChatMessage",
    "UIFrameFadeIn",
    "UIFrameFadeOut",
    "date",
    "strtrim",
    "time",
    "UnitName",
    "wipe",

    -- Enum namespace / constant tables
    "CLASS_ICON_TCOORDS",
    "Constants",
    "Enum",
    "LOCALIZED_CLASS_NAMES_FEMALE",
    "LOCALIZED_CLASS_NAMES_MALE",
    "SOUNDKIT",

    -- WoW constants
    "MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_SMOOTH",
    "MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_NONE",
    "WOW_PROJECT_CAMELOT",
    "WOW_PROJECT_ID",

    -- Libraries
    "LibStub",
}

-- Globals the addon defines (read-write)
globals = {
    "InnlightDB",
    "InnlightPinMixin",
    "InnlightSelfPinMixin",
    "SLASH_INNLIGHT1",
    "SLASH_INNLIGHT2",
    "SlashCmdList",
}
