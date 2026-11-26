--[[--
Verse Codex for KOReader: an offline catalog of Star Citizen ships, vehicles, weapons, armor and
components. Opens from the main menu (Tools → More tools → Verse Codex) or from a gesture
(the "Verse Codex" action under General).

@module koplugin.VerseCodex
--]]

local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")

local VerseCodex = WidgetContainer:extend{
    name = "versecodex",
    is_doc_only = false,
}

function VerseCodex:onDispatcherRegisterActions()
    Dispatcher:registerAction("versecodex_open", {
        category = "none", event = "VerseCodexOpen", title = _("Verse Codex"), general = true,
    })
end

function VerseCodex:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function VerseCodex:addToMainMenu(menu_items)
    menu_items.versecodex = {
        text = _("Verse Codex"),
        sorting_hint = "more_tools",
        callback = function() self:onVerseCodexOpen() end,
    }
end

function VerseCodex:onVerseCodexOpen()
    local ok, Host = pcall(dofile, self.path .. "/host.lua")
    if not ok then
        logger.err("Verse Codex: cannot load host.lua:", Host)
        return true
    end
    UIManager:show(Host:new{ root = self.path }, "full")
    return true
end

return VerseCodex
