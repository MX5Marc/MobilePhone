DerwenMobilePhone = {}
local DerwenMobilePhone_mt = Class(DerwenMobilePhone)

DerwenMobilePhone.XML_FILENAME = "derwenMobilePhone.xml"
DerwenMobilePhone.MAX_MESSAGES = 100
DerwenMobilePhone.ALERT_COOLDOWN_MS = 1250
DerwenMobilePhone.VERSION = "0.2.0.3"
DerwenMobilePhone.API_VERSION = 6
DerwenMobilePhone.ADVISORS={
 ["derwen.mayaSantos"]={name="Maya Santos",role="Livestock Welfare & Business Advisor",portrait="mayaSantos"},
 ["derwen.jamesWhitmore"]={name="James Whitmore",role="Agricultural Finance Broker",portrait="jamesWhitmore"},
 ["derwen.carysMorgan"]={name="Carys Morgan",role="Land & Tenancy Advisor",portrait="carysMorgan"},
 ["derwen.garethEvans"]={name="Gareth Evans",role="Farm Insurance Advisor",portrait="garethEvans"},
 ["derwen.grahamMillner"]={name="Graham Whitmore",role="Machinery & Dealership Advisor",portrait="grahamMillner"}}

DerwenMobilePhone.TEXT_SIZES = {
    {label = "NORMAL", size = 8.8, lineHeight = 17, actionLines = 4, plainLines = 5},
    {label = "LARGE", size = 10.6, lineHeight = 20, actionLines = 3, plainLines = 4},
    {label = "EXTRA LARGE", size = 12.3, lineHeight = 23, actionLines = 3, plainLines = 4}
}

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

local function cleanText(value, fallback)
    local text = tostring(value or fallback or "")
    text = text:gsub("[\r\n]+", " ")
    return text
end

function DerwenMobilePhone.new()
    local self = setmetatable({}, DerwenMobilePhone_mt)
    self.modDirectory = g_currentModDirectory
    self.contacts = {}
    self.contactServices = {}
    self.contactIndex = 1
    self.messages = {}
    self.nextId = 1
    self.currentIndex = 1
    self.messageScrollOffsets = {}
    self.isOpen = false
    self.screenMode = "home"
    self.textSizeIndex = 1
    self.actionsRegistered = false
    self.actionEvents = {}
    self.actionContexts = {}
    self.activeActionContext = nil
    self.actionContextSettled = false
    self.actionContextSettleMs = 0
    self.loaded = false
    self.publicAPI = nil
    self.actionHandlers = {}
    self.pendingActionMessageId = nil
    self.pendingActionSide = nil

    -- Multiplayer mailbox state. The server is authoritative for persistence;
    -- each client holds only its own mailbox mirror for UI presentation.
    self.serverMailboxes = {}
    self.legacyMessages = nil
    self.legacyNextId = 1
    self.networkSyncRequested = false
    self.networkSyncReady = false
    self.localUserKey = nil

    self.frameOverlay = nil
    self.screenOverlay = nil
    self.screenGlowOverlay = nil
    self.mouseListener = nil
    self.mouseEnabled = false
    self.cameraRotX = nil
    self.cameraRotY = nil
    self.cameraRotZ = nil
    self.screenWakeMs = 0
    self.hoverButton = nil
    self.notificationSample = nil
    self.lastAlertTime = -DerwenMobilePhone.ALERT_COOLDOWN_MS

    -- Optional Advanced Damage System compatibility bridge. ADS remains fully
    -- authoritative; the phone observes only completed workshop log entries.
    -- This deliberately uses vehicle.spec_AdvancedDamageSystem rather than ADS
    -- Lua globals, because external mod globals are not a dependable integration
    -- surface across mod environments.
    self.adsBridgeInstalled = false
    self.adsRecentNotifications = {}
    self.adsVehicleBaselined = {}
    self.adsScanTimer = 0
    self.adsOriginalHudAddSideNotification = nil
    self.adsHudWrapper = nil
    self.adsOriginalPlaySample = nil
    self.adsPlaySampleWrapper = nil
    self.adsSuppressNextSampleUntil = -1

    -- Optional Seasonal Wool Production compatibility bridge. This is deliberately
    -- narrow and temporary: only Argsy's one-period-ahead shearing-team reminder
    -- is routed to the phone. Arrival, shearing and completion remain owned by SWP.
    self.seasonalWoolBridgeInstalled = false
    self.seasonalWoolOriginalAddIngameNotification = nil
    self.seasonalWoolNotificationWrapper = nil
    self.seasonalWoolLastReminderTime = -5000

    -- Optional Farmland Market compatibility bridge. Farmland Market already
    -- performs the authoritative watchlist/farm filtering; the phone only
    -- replaces the two final client HUD messages that represent useful
    -- asynchronous watchlist updates: newly-for-sale parcels and cooldown expiry.
    self.farmlandMarketBridgeInstalled = false
    self.farmlandMarketOriginalShowInGameMessage = nil
    self.farmlandMarketHudWrapper = nil
    self.farmlandMarketBridgeCheckTimer = 0

    -- Optional Red Tape compatibility bridge. Red Tape remains authoritative for
    -- policy, scheme and grant state; the phone wraps only the final EventLog
    -- notification decision for a deliberately small set of asynchronous events.
    self.redTapeBridgeInstalled = false
    self.redTapeEventLogObject = nil
    self.redTapeOriginalAddEvent = nil
    self.redTapeAddEventWrapper = nil
    self.redTapeBridgeCheckTimer = 0
    self.redTapeRecentNotifications = {}

    return self
end

function DerwenMobilePhone:loadMap()
    if g_currentMission == nil then
        return
    end

    g_currentMission.derwenPhone = self
    self:installPublicAPI()

    if g_currentMission:getIsServer() then
        self:loadServerMailboxes()
    end

    if g_currentMission:getIsClient() then
        self:loadDisplaySettings()
        self:createOverlay()
        self:loadNotificationSound()
        addConsoleCommand("dmpTest", "Add a test Derwen Mobile Phone message", "consoleCommandTest", self)
        addConsoleCommand("dmpActionTest", "Add a test actionable Derwen Mobile Phone message", "consoleCommandActionTest", self)
        addConsoleCommand("dmpClear", "Clear Derwen Mobile Phone messages", "consoleCommandClear", self)
        addConsoleCommand("dmpOpen", "Open the Derwen Mobile Phone", "consoleCommandOpen", self)
        addConsoleCommand("dmpClose", "Close the Derwen Mobile Phone", "consoleCommandClose", self)
        addConsoleCommand("dmpStatus", "Show Derwen Mobile Phone debug status", "consoleCommandStatus", self)
    end

    -- Built-in action test handlers are intentionally isolated under DMP_TEST.
    -- They make it possible to prove the two soft keys without another mod.
    self:registerActionHandler("DMP_TEST", "accept", function(context) return true, "ACCEPTED" end)
    self:registerActionHandler("DMP_TEST", "decline", function(context) return true, "DECLINED" end)

    self.loaded = true
    Logging.info("[DerwenMobilePhone] v%s loaded", DerwenMobilePhone.VERSION)
end

function DerwenMobilePhone:deleteMap()
    self:deleteContactPortraits()
    self:cancelPendingCall()
    if self.ringbackSample ~= nil and g_soundManager ~= nil then
        g_soundManager:deleteSample(self.ringbackSample)
        self.ringbackSample = nil
    end
    self.loaded = false
    self.contacts = {}
    if g_currentMission ~= nil and g_currentMission:getIsServer() then
        self:saveServerMailboxes()
    end

    if g_currentMission ~= nil then
        if g_currentMission.derwenPhone == self then
            g_currentMission.derwenPhone = nil
        end
        if g_currentMission.derwenPhoneAPI == self.publicAPI then
            g_currentMission.derwenPhoneAPI = nil
        end
    end
    self.publicAPI = nil

    if g_inputBinding ~= nil then
        g_inputBinding:removeActionEventsByTarget(self)
    end

    removeConsoleCommand("dmpTest")
    removeConsoleCommand("dmpActionTest")
    removeConsoleCommand("dmpClear")
    removeConsoleCommand("dmpOpen")
    removeConsoleCommand("dmpClose")
    removeConsoleCommand("dmpStatus")

    self:disableMouseControl()
    self:removeADSBridge()
    self:removeSeasonalWoolBridge()
    self:removeFarmlandMarketBridge()
    self:removeRedTapeBridge()

    if self.frameOverlay ~= nil then
        self.frameOverlay:delete()
        self.frameOverlay = nil
    end
    if self.screenOverlay ~= nil then
        self.screenOverlay:delete()
        self.screenOverlay = nil
    end
    if self.screenGlowOverlay ~= nil then
        self.screenGlowOverlay:delete()
        self.screenGlowOverlay = nil
    end

    if self.notificationSample ~= nil and g_soundManager ~= nil then
        g_soundManager:deleteSample(self.notificationSample)
        self.notificationSample = nil
    end
end

function DerwenMobilePhone:update(dt)
    self:updatePendingCall(dt)
    if g_currentMission ~= nil and g_currentMission:getIsClient() and g_localPlayer ~= nil then
        self:ensureClientMailboxSync()
        self:refreshActionContext(false)

        -- GIANTS can finish rebuilding the active PLAYER/VEHICLE input context a
        -- little after the player object becomes available. Rebind once after the
        -- gameplay context has had time to settle so our event IDs cannot point at
        -- the earlier context instance.
        if not self.actionContextSettled then
            self.actionContextSettleMs = (self.actionContextSettleMs or 0) + (dt or 0)
            if self.actionContextSettleMs >= 1500 then
                self.actionContextSettled = true
                self:refreshActionContext(true)
            end
        end
    end

    if not self.adsBridgeInstalled then
        self:tryInstallADSBridge()
    elseif g_currentMission ~= nil and g_currentMission:getIsClient() then
        self.adsScanTimer = (self.adsScanTimer or 0) + (dt or 0)
        if self.adsScanTimer >= 250 then
            self.adsScanTimer = 0
            self:scanADSCompletions(true)
        end
    end

    if not self.seasonalWoolBridgeInstalled then
        self:tryInstallSeasonalWoolBridge()
    end

    -- Keep the final HUD presentation hook healthy. Other mods are free to
    -- wrap showInGameMessage after mission load; if that happens, chain our
    -- watchlist filter back onto the current method rather than silently losing
    -- Farmland Market routing. This does not depend on Farmland Market globals.
    self.farmlandMarketBridgeCheckTimer = (self.farmlandMarketBridgeCheckTimer or 0) + (dt or 0)
    if not self.farmlandMarketBridgeInstalled or self.farmlandMarketBridgeCheckTimer >= 1000 then
        self.farmlandMarketBridgeCheckTimer = 0
        self:tryInstallFarmlandMarketBridge()
    end

    -- Red Tape creates its EventLog during mission setup. Wait until the live
    -- object exists, then wrap that exact instance. Re-check only in case Red Tape
    -- replaces the EventLog object; no class/global dependency is required.
    self.redTapeBridgeCheckTimer = (self.redTapeBridgeCheckTimer or 0) + (dt or 0)
    if not self.redTapeBridgeInstalled or self.redTapeBridgeCheckTimer >= 1000 then
        self.redTapeBridgeCheckTimer = 0
        local currentEventLog = g_currentMission ~= nil and g_currentMission.RedTape ~= nil and g_currentMission.RedTape.EventLog or nil
        if not self.redTapeBridgeInstalled or currentEventLog ~= self.redTapeEventLogObject then
            self:tryInstallRedTapeBridge()
        end
    end

    if self.isOpen then
        self.screenWakeMs = math.min(400, (self.screenWakeMs or 0) + (dt or 0))

        -- FS25 can hide the cursor or update the active camera after other input handlers.
        -- Keep the phone in a lightweight UI state while it is visible.
        if g_inputBinding ~= nil and g_inputBinding.setShowMouseCursor ~= nil then
            g_inputBinding:setShowMouseCursor(true)
        end

        if self.cameraRotX ~= nil and g_cameraManager ~= nil and g_cameraManager.getActiveCamera ~= nil and setRotation ~= nil then
            local camera = g_cameraManager:getActiveCamera()
            if camera ~= nil and camera ~= 0 then
                setRotation(camera, self.cameraRotX, self.cameraRotY, self.cameraRotZ)
            end
        end
    end
end

function DerwenMobilePhone:draw()
    if not self.isOpen or g_currentMission == nil or not g_currentMission:getIsClient() then
        return
    end

    self:renderPhone()
end

function DerwenMobilePhone:createOverlay()
    if self.frameOverlay ~= nil or Overlay == nil or Overlay.new == nil then
        return
    end

    self.frameOverlay = Overlay.new(self.modDirectory .. "gui/phone_frame.dds", 0, 0, 0.1, 0.1)

    if g_overlayManager ~= nil and g_plainColorSliceId ~= nil then
        self.screenGlowOverlay = g_overlayManager:createOverlay(g_plainColorSliceId, 0, 0, 0.1, 0.1)
        self.screenOverlay = g_overlayManager:createOverlay(g_plainColorSliceId, 0, 0, 0.1, 0.1)
    end
end

function DerwenMobilePhone:loadNotificationSound()
    if self.notificationSample ~= nil or g_soundManager == nil or AudioGroup == nil then
        return
    end

    local soundXmlPath = self.modDirectory .. "sounds.xml"
    if not fileExists(soundXmlPath) then
        Logging.warning("[DerwenMobilePhone] Notification sound definition missing: %s", soundXmlPath)
        return
    end

    local xmlFile = loadXMLFile("DerwenMobilePhoneSounds", soundXmlPath)
    if xmlFile == nil or xmlFile == 0 then
        Logging.warning("[DerwenMobilePhone] Could not load notification sound definition")
        return
    end

    self.notificationSample = g_soundManager:loadSample2DFromXML(
        xmlFile,
        "sounds",
        "messageAlert",
        self.modDirectory,
        1,
        AudioGroup.GUI
    )
    self.ringbackSample = g_soundManager:loadSample2DFromXML(xmlFile, "sounds", "ringback", self.modDirectory, 1, AudioGroup.GUI)
    delete(xmlFile)

    if self.notificationSample ~= nil then
        Logging.info("[DerwenMobilePhone] Notification alert sound loaded")
    else
        Logging.warning("[DerwenMobilePhone] Notification alert sound failed to load")
    end
end

function DerwenMobilePhone:playNotificationSound()
    if self.notificationSample == nil or g_soundManager == nil then
        return false
    end

    local now = g_time or 0
    if now - (self.lastAlertTime or 0) < DerwenMobilePhone.ALERT_COOLDOWN_MS then
        return false
    end

    g_soundManager:playSample(self.notificationSample)
    self.lastAlertTime = now
    return true
end

function DerwenMobilePhone:registerActionsForContext(contextName, contextKey)
    if contextName == nil or contextName == "" or g_inputBinding == nil then
        return 0
    end

    local events = {}
    local addedCount = 0

    g_inputBinding:beginActionEventsModification(contextName)

    local function register(action, callback, name)
        if action == nil then
            Logging.warning("[DerwenMobilePhone] InputAction missing for %s in context=%s", tostring(name), tostring(contextName))
            return nil
        end

        local added, eventId = g_inputBinding:registerActionEvent(action, self, callback, false, true, false, true, nil, false)
        if added and eventId ~= nil then
            g_inputBinding:setActionEventTextVisibility(eventId, false)
            if GS_PRIO_NORMAL ~= nil then
                g_inputBinding:setActionEventTextPriority(eventId, GS_PRIO_NORMAL)
            end
            addedCount = addedCount + 1
            return eventId
        end

        Logging.warning("[DerwenMobilePhone] Failed to register action %s in context=%s", tostring(name), tostring(contextName))
        return nil
    end

    events.toggle = register(InputAction.DMP_TOGGLE_PHONE, self.onTogglePhone, "DMP_TOGGLE_PHONE")
    events.previous = register(InputAction.DMP_PREVIOUS, self.onPrevious, "DMP_PREVIOUS")
    events.next = register(InputAction.DMP_NEXT, self.onNext, "DMP_NEXT")
    events.scrollUp = register(InputAction.DMP_SCROLL_UP, self.onScrollUp, "DMP_SCROLL_UP")
    events.scrollDown = register(InputAction.DMP_SCROLL_DOWN, self.onScrollDown, "DMP_SCROLL_DOWN")
    events.contacts = register(InputAction.DMP_CONTACTS, self.onContacts, "DMP_CONTACTS")
    events.call = register(InputAction.DMP_CALL, self.onCallContact, "DMP_CALL")
    events.delete = register(InputAction.DMP_DELETE, self.onDelete, "DMP_DELETE")

    g_inputBinding:endActionEventsModification()

    self.actionEvents[contextKey] = events
    self.actionContexts[contextKey] = contextName

    Logging.info("[DerwenMobilePhone] Registered %d phone action event(s) in context=%s", addedCount, tostring(contextName))
    return addedCount
end

function DerwenMobilePhone:getGameplayActionContext()
    if g_inputBinding == nil or g_inputBinding.getContextName == nil then
        return nil
    end

    local current = g_inputBinding:getContextName()
    local playerContext = PlayerInputComponent ~= nil and PlayerInputComponent.INPUT_CONTEXT_NAME or "PLAYER"
    local vehicleContext = Vehicle ~= nil and Vehicle.INPUT_CONTEXT_NAME or "VEHICLE"

    if current == playerContext or current == vehicleContext then
        return current
    end

    return nil
end

function DerwenMobilePhone:refreshActionContext(force)
    if g_inputBinding == nil or InputAction == nil or g_localPlayer == nil then
        return
    end

    local contextName = self:getGameplayActionContext()
    if contextName == nil then
        return
    end

    if not force and self.actionsRegistered and self.activeActionContext == contextName then
        return
    end

    g_inputBinding:removeActionEventsByTarget(self)
    self.actionEvents = {}
    self.actionContexts = {}
    self.actionsRegistered = false

    local count = self:registerActionsForContext(contextName, "active")
    self.actionsRegistered = count > 0
    self.activeActionContext = self.actionsRegistered and contextName or nil
    self:updateActionState()

    Logging.info("[DerwenMobilePhone] Active input context bound events=%d context=%s force=%s", count, tostring(contextName), tostring(force == true))
end

function DerwenMobilePhone:registerActions()
    self:refreshActionContext(true)
end

function DerwenMobilePhone:updateActionState()
    if g_inputBinding == nil then return end
    local secondaryActive = self.isOpen
    for _, events in pairs(self.actionEvents) do
        if type(events) == "table" then
            for name, eventId in pairs(events) do
                if eventId ~= nil then
                    g_inputBinding:setActionEventActive(eventId, name == "toggle" or secondaryActive)
                end
            end
        end
    end
end

function DerwenMobilePhone:onTogglePhone(actionName, inputValue)
    if inputValue == 0 then return end
    Logging.info("[DerwenMobilePhone] Toggle input received action=%s value=%s", tostring(actionName), tostring(inputValue))
    self:setOpen(not self.isOpen)
end

function DerwenMobilePhone:onClose(actionName, inputValue)
    if inputValue == 0 or not self.isOpen then return end
    if self.pendingCall ~= nil then self:cancelPendingCall(); return end
    if self.screenMode == "messages" or self.screenMode == "settings" or self.screenMode == "contacts" then
        self:showHome()
    else
        self:setOpen(false)
    end
end

function DerwenMobilePhone:openMessages()
    if not self.isOpen then return end

    self.screenMode = "messages"

    -- Enter the inbox at the oldest unread message. If everything has already
    -- been read, retain the current chronological selection instead.
    for i, entry in ipairs(self.messages) do
        if entry.read ~= true then
            self.currentIndex = i
            break
        end
    end

    self.currentIndex = clamp(self.currentIndex, 1, math.max(1, #self.messages))
    self:resetCurrentMessageScroll()
    self:markCurrentRead()
end

function DerwenMobilePhone:showHome()
    if self.isOpen then
        self.screenMode = "home"
    end
end

function DerwenMobilePhone:onPrevious(actionName, inputValue)
    if inputValue == 0 or not self.isOpen then return end
    if self.screenMode == "contacts" then self:moveContact(-1); return end
    if self.screenMode == "settings" then
        self:changeTextSize(-1)
        return
    end
    if self.screenMode ~= "messages" then
        self:openMessages()
        return
    end
    if #self.messages == 0 then return end
    self.currentIndex = self.currentIndex - 1
    if self.currentIndex < 1 then self.currentIndex = #self.messages end
    self:resetCurrentMessageScroll()
    self:markCurrentRead()
end

function DerwenMobilePhone:onNext(actionName, inputValue)
    if inputValue == 0 or not self.isOpen then return end
    if self.screenMode == "contacts" then self:moveContact(1); return end
    if self.screenMode == "settings" then
        self:changeTextSize(1)
        return
    end
    if self.screenMode ~= "messages" then
        self:openMessages()
        return
    end
    if #self.messages == 0 then return end
    self.currentIndex = self.currentIndex + 1
    if self.currentIndex > #self.messages then self.currentIndex = 1 end
    self:resetCurrentMessageScroll()
    self:markCurrentRead()
end

function DerwenMobilePhone:getCurrentMessageScrollKey()
    local entry = self.messages[self.currentIndex]
    return entry ~= nil and tostring(entry.id or self.currentIndex) or nil
end

function DerwenMobilePhone:resetCurrentMessageScroll()
    local key = self:getCurrentMessageScrollKey()
    if key ~= nil then
        self.messageScrollOffsets[key] = 0
    end
end

function DerwenMobilePhone:scrollCurrentMessage(direction)
    if not self.isOpen or self.screenMode ~= "messages" then return end
    local key = self:getCurrentMessageScrollKey()
    if key == nil then return end

    local current = self.messageScrollOffsets[key] or 0
    local maximum = self.currentMessageMaxScroll or 0
    self.messageScrollOffsets[key] = clamp(current + direction, 0, maximum)
end

function DerwenMobilePhone:onScrollUp(actionName, inputValue)
    if inputValue == 0 then return end
    self:scrollCurrentMessage(-1)
end

function DerwenMobilePhone:onScrollDown(actionName, inputValue)
    if inputValue == 0 then return end
    self:scrollCurrentMessage(1)
end

function DerwenMobilePhone:onDelete(actionName, inputValue)
    if inputValue == 0 or not self.isOpen then return end
    if self.screenMode == "home" then
        self.screenMode = "settings"
    elseif self.screenMode == "messages" then
        self:deleteCurrentMessage()
    end
end

function DerwenMobilePhone:getDisplaySettingsPath()
    if getUserProfileAppPath == nil then return nil end
    return getUserProfileAppPath() .. "derwenMobilePhoneSettings.xml"
end

function DerwenMobilePhone:loadDisplaySettings()
    local path = self:getDisplaySettingsPath()
    if path == nil or not fileExists(path) then return end
    local xml = XMLFile.load("derwenMobilePhoneSettings", path)
    if xml == nil then return end
    self.textSizeIndex = clamp(xml:getInt("derwenMobilePhoneSettings#textSize", 1), 1, #DerwenMobilePhone.TEXT_SIZES)
    xml:delete()
end

function DerwenMobilePhone:saveDisplaySettings()
    local path = self:getDisplaySettingsPath()
    if path == nil then return end
    local xml = XMLFile.create("derwenMobilePhoneSettings", path, "derwenMobilePhoneSettings")
    if xml == nil then return end
    xml:setInt("derwenMobilePhoneSettings#textSize", self.textSizeIndex)
    xml:save()
    xml:delete()
end

function DerwenMobilePhone:changeTextSize(direction)
    local nextIndex = clamp(self.textSizeIndex + direction, 1, #DerwenMobilePhone.TEXT_SIZES)
    if nextIndex == self.textSizeIndex then return end
    self.textSizeIndex = nextIndex
    self:resetCurrentMessageScroll()
    self:saveDisplaySettings()
end

function DerwenMobilePhone:setOpen(open)
    if open ~= true then self:cancelPendingCall() end
    local nextState = open == true
    if self.isOpen == nextState then
        return
    end

    self.isOpen = nextState
    Logging.info("[DerwenMobilePhone] Phone %s", self.isOpen and "opened" or "closed")
    self.currentIndex = clamp(self.currentIndex, 1, math.max(1, #self.messages))

    if self.isOpen then
        self.screenWakeMs = 0
        self.screenMode = "home"
        self:enableMouseControl()
    else
        self.screenMode = "home"
        self:disableMouseControl()
    end

    self:updateActionState()
end

function DerwenMobilePhone:enableMouseControl()
    if self.mouseEnabled or g_currentMission == nil or not g_currentMission:getIsClient() then
        return
    end

    self.mouseEnabled = true

    if g_inputBinding ~= nil and g_inputBinding.setShowMouseCursor ~= nil then
        g_inputBinding:setShowMouseCursor(true)
    end

    if g_cameraManager ~= nil and g_cameraManager.getActiveCamera ~= nil and getRotation ~= nil then
        local camera = g_cameraManager:getActiveCamera()
        if camera ~= nil and camera ~= 0 then
            self.cameraRotX, self.cameraRotY, self.cameraRotZ = getRotation(camera)
        end
    end

    self.mouseListener = {_phone = self}
    function self.mouseListener:mouseEvent(posX, posY, isDown, isUp, button, eventUsed)
        if self._phone ~= nil and self._phone.isOpen then
            local used = self._phone:onMouseEvent(posX, posY, isDown, isUp, button)
            if used then
                return true
            end
        end
        return eventUsed
    end
    addModEventListener(self.mouseListener)
end

function DerwenMobilePhone:disableMouseControl()
    if self.mouseListener ~= nil then
        removeModEventListener(self.mouseListener)
        self.mouseListener = nil
    end

    self.mouseEnabled = false
    self.hoverButton = nil
    self.cameraRotX = nil
    self.cameraRotY = nil
    self.cameraRotZ = nil

    if g_inputBinding ~= nil and g_inputBinding.setShowMouseCursor ~= nil then
        g_inputBinding:setShowMouseCursor(false)
    end
end

function DerwenMobilePhone:getPhoneLayout()
    local phoneW, phoneH = getNormalizedScreenValues(420, 840)
    local phoneX = 0.5 - phoneW * 0.5
    local phoneY = 0.5 - phoneH * 0.5
    return phoneX, phoneY, phoneW, phoneH
end

function DerwenMobilePhone:getPixelRect(x1, y1, x2, y2)
    local phoneX, phoneY, phoneW, phoneH = self:getPhoneLayout()
    return {
        x = phoneX + (x1 / 512) * phoneW,
        y = phoneY + phoneH - (y2 / 1024) * phoneH,
        w = ((x2 - x1) / 512) * phoneW,
        h = ((y2 - y1) / 1024) * phoneH
    }
end

function DerwenMobilePhone:isPointInRect(px, py, rect)
    return rect ~= nil and px >= rect.x and px <= rect.x + rect.w and py >= rect.y and py <= rect.y + rect.h
end

function DerwenMobilePhone:getMouseButtonAt(px, py)
    local buttons

    if self.screenMode == "messages" then
        buttons = {
            -- Inbox: D-pad left/right browses and up/down scrolls. C deletes;
            -- red returns to the home screen.
            {name = "previous", rect = self:getPixelRect(192, 575, 248, 653)},
            {name = "scrollUp", rect = self:getPixelRect(230, 548, 282, 602)},
            {name = "scrollDown", rect = self:getPixelRect(230, 626, 282, 680)},
            {name = "delete", rect = self:getPixelRect(198, 666, 314, 724)},
            {name = "next", rect = self:getPixelRect(264, 575, 320, 653)},
            {name = "close", rect = self:getPixelRect(316, 610, 402, 700)}
        }
        local entry = self.messages[self.currentIndex]
        if entry ~= nil and entry.actionResolved ~= true then
            if entry.actionLeftId ~= nil and entry.actionLeftId ~= "" then
                table.insert(buttons, {name = "actionLeft", rect = self:getPixelRect(104, 554, 188, 616)})
            end
            if entry.actionRightId ~= nil and entry.actionRightId ~= "" then
                table.insert(buttons, {name = "actionRight", rect = self:getPixelRect(324, 554, 408, 616)})
            end
        end
    elseif self.screenMode == "contacts" then
        buttons = {
            {name = "previous", rect = self:getPixelRect(192, 575, 248, 653)},
            {name = "next", rect = self:getPixelRect(264, 575, 320, 653)},
            {name = "callContact", rect = self:getPixelRect(110, 610, 196, 700)},
            {name = "callContact", rect = self:getPixelRect(214, 574, 300, 660)},
            {name = "close", rect = self:getPixelRect(316, 610, 402, 700)}
        }
    elseif self.screenMode == "settings" then
        buttons = {
            {name = "previous", rect = self:getPixelRect(192, 575, 248, 653)},
            {name = "next", rect = self:getPixelRect(264, 575, 320, 653)},
            {name = "close", rect = self:getPixelRect(316, 610, 402, 700)}
        }
    else
        buttons = {
            -- Home screen: green call or centre D-pad opens Messages; red puts
            -- the handset away. Keep both physical routes for natural mouse use.
            {name = "messages", rect = self:getPixelRect(110, 610, 196, 700)},
            {name = "messages", rect = self:getPixelRect(214, 574, 300, 660)},
            {name = "contacts", rect = self:getPixelRect(324, 554, 408, 616)},
            {name = "settings", rect = self:getPixelRect(198, 666, 314, 724)},
            {name = "close", rect = self:getPixelRect(316, 610, 402, 700)}
        }
    end

    for _, button in ipairs(buttons) do
        if self:isPointInRect(px, py, button.rect) then
            return button.name
        end
    end
    return nil
end

function DerwenMobilePhone:onMouseEvent(px, py, isDown, isUp, button)
    if not self.isOpen then
        return false
    end

    self.hoverButton = self:getMouseButtonAt(px, py)

    if isDown and button == 1 then
        if self.hoverButton == "contacts" then
            self:onContacts("MOUSE", 1)
        elseif self.hoverButton == "callContact" then
            self:onCallContact("MOUSE", 1)
        elseif self.hoverButton == "messages" then
            self:openMessages()
        elseif self.hoverButton == "settings" then
            self.screenMode = "settings"
        elseif self.hoverButton == "previous" then
            self:onPrevious("MOUSE", 1)
        elseif self.hoverButton == "next" then
            self:onNext("MOUSE", 1)
        elseif self.hoverButton == "scrollUp" then
            self:onScrollUp("MOUSE", 1)
        elseif self.hoverButton == "scrollDown" then
            self:onScrollDown("MOUSE", 1)
        elseif self.hoverButton == "delete" then
            self:onDelete("MOUSE", 1)
        elseif self.hoverButton == "actionLeft" then
            self:triggerCurrentAction("left")
        elseif self.hoverButton == "actionRight" then
            self:triggerCurrentAction("right")
        elseif self.hoverButton == "close" then
            self:onClose("MOUSE", 1)
        end
        return true
    end

    -- Swallow mouse-button input while the phone is open so it cannot operate
    -- the world behind the handset. Movement is left alone for the visible cursor.
    if isDown or isUp then
        return true
    end

    return false
end

function DerwenMobilePhone:getLocalFarmId()
    if g_localPlayer ~= nil and g_localPlayer.farmId ~= nil then
        return g_localPlayer.farmId
    end
    return 0
end

-- ---------------------------------------------------------------------------
-- Public API v3
-- ---------------------------------------------------------------------------
-- API v1/v2 sendNotification calls remain unchanged. API v3 additionally allows
-- server-authoritative notifications to expose up to two soft-key decisions.
-- Sending mods remain authoritative for the decision itself; the phone validates
-- the recipient/message then dispatches the selected action to a registered
-- server-side handler. Functions are never serialized into the mailbox/network.
function DerwenMobilePhone:installPublicAPI()
    if g_currentMission == nil then
        return
    end

    local phone = self
    local api = {
        version = DerwenMobilePhone.API_VERSION,
        modVersion = DerwenMobilePhone.VERSION
    }

    -- Dot-call is the documented form, but tolerate Lua's common colon-call
    -- form as well so a third-party integration cannot accidentally shift all
    -- arguments by passing the API table as self.
    api.sendNotification = function(a, b, c, d, e)
        if a == api then
            return phone:sendNotification(b, c, d, e)
        end
        return phone:sendNotification(a, b, c, d)
    end

    api.registerActionHandler = function(a, b, c, d)
        if a == api then
            return phone:registerActionHandler(b, c, d)
        end
        return phone:registerActionHandler(a, b, c)
    end

    api.registerContact = function(a, b, c)
        if a == api then return phone:registerContact(b, c) end
        return phone:registerContact(a, b)
    end
    api.unregisterContact = function(a, b)
        return phone:unregisterContact(a == api and b or a)
    end
    api.sharedContacts = true
    api.targetedDeduplication = true
    api.getAdvisor = function(a,b)
        local id=a==api and b or a
        local advisor=DerwenMobilePhone.ADVISORS[id]
        if advisor then return {id=id,name=advisor.name,role=advisor.role,portrait=phone.modDirectory.."gui/advisors/"..advisor.portrait..".dds"} end
    end
    self.publicAPI = api
    g_currentMission.derwenPhoneAPI = api
    Logging.info("[DerwenMobilePhone] Public API v%d available", DerwenMobilePhone.API_VERSION)
end

-- Local read-only service launchers; contacts are registered anew each session.
-- Service IDs remain owned by the registering mod; one person can offer several services.
function DerwenMobilePhone:registerContact(id, entry)
    if type(id)~="string" or id=="" or type(entry)~="table" or type(entry.onCall)~="function" then return false end
    self.contactServices=self.contactServices or {}
    local personId=entry.personId or ((id=="derwen.mayaSantos.pastures" or id=="derwen.carysMorgan.pastures") and "derwen.mayaSantos") or id
    local name,role=cleanText(entry.name,id),cleanText(entry.role,"Advisor")
    local advisor=DerwenMobilePhone.ADVISORS[personId]
    if advisor then name=advisor.name;role=advisor.role end
    local portrait=advisor and (self.modDirectory.."gui/advisors/"..advisor.portrait..".dds") or entry.portrait
    self.contactServices[id]={id=id,personId=personId,name=name,role=role,portrait=portrait,
        serviceName=entry.serviceName or ((id=="derwen.mayaSantos.pastures" or id=="derwen.carysMorgan.pastures") and "Pasture welfare") or role,onCall=entry.onCall}
    self:rebuildContact(personId)
    return true
end
function DerwenMobilePhone:unregisterContact(id)
    local entry=self.contactServices and self.contactServices[id]
    if not entry then return false end
    self.contactServices[id]=nil;self:rebuildContact(entry.personId)
    return true
end
function DerwenMobilePhone:rebuildContact(personId)
    local services={}
    for _,entry in pairs(self.contactServices or {}) do if entry.personId==personId then services[#services+1]=entry end end
    table.sort(services,function(a,b) return a.id<b.id end)
    if #services==0 then self.contacts[personId]=nil;return end
    local mission=g_currentMission
    self.contacts[personId]={id=personId,name=services[1].name,role=services[1].role,portrait=services[1].portrait,onCall=function(returnToPhone)
        if #services==1 then return services[1].onCall(returnToPhone) end
        if OptionDialog==nil or OptionDialog.INSTANCE==nil then return false end
        local labels={};for i,service in ipairs(services) do labels[i]=service.serviceName end
        OptionDialog.show(function(index)
            if g_currentMission~=mission then return end
            local service=services[index or 0]
            local ok,opened=false,false
            if service and self.contactServices[service.id]==service then ok,opened=pcall(service.onCall,returnToPhone) end
            if not ok or opened~=true then returnToPhone() end
        end,"What would you like to discuss?",services[1].name,labels)
        return true
    end}
end

function DerwenMobilePhone:deleteContactPortraits()
    for _,overlay in pairs(self.contactPortraitOverlays or {}) do overlay:delete() end
    self.contactPortraitOverlays={}
end
function DerwenMobilePhone:drawContactPortrait(entry,x,y,width,height)
    local path=entry and entry.portrait
    if not path or not Overlay or not Overlay.new or not fileExists(path) then return false end
    self.contactPortraitOverlays=self.contactPortraitOverlays or {}
    local overlay=self.contactPortraitOverlays[path]
    if not overlay then overlay=Overlay.new(path,x,y,width,height);self.contactPortraitOverlays[path]=overlay end
    overlay:setPosition(x,y);overlay:setDimension(width,height);overlay:setColor(1,1,1,1);overlay:render()
    return true
end
function DerwenMobilePhone:getContacts()
    local rows = {}
    for _, entry in pairs(self.contacts) do rows[#rows + 1] = entry end
    table.sort(rows, function(a,b) if a.name == b.name then return a.id < b.id end; return a.name < b.name end)
    self.contactIndex = clamp(self.contactIndex or 1, 1, math.max(1, #rows))
    return rows
end

function DerwenMobilePhone:moveContact(direction)
    if self.pendingCall ~= nil then return end
    local rows = self:getContacts()
    if #rows > 0 then self.contactIndex = ((self.contactIndex - 1 + direction) % #rows) + 1 end
    self.contactStatus = nil
end

function DerwenMobilePhone:onContacts(actionName, inputValue)
    if self.pendingCall ~= nil then return end
    if inputValue == 0 or not self.isOpen then return end
    self.screenMode = "contacts"
    self.contactStatus = nil
    self:getContacts()
end

function DerwenMobilePhone:onCallContact(actionName, inputValue)
    if self.pendingCall ~= nil then return end
    if inputValue == 0 or not self.isOpen or self.screenMode ~= "contacts" then return end
    local entry = self:getContacts()[self.contactIndex]
    if entry == nil then return end
    self.pendingCall = {entry = entry, mission = g_currentMission, remaining = 8000}
    self.contactStatus = "CALLING..."
    if self.ringbackSample ~= nil and g_soundManager ~= nil then
        g_soundManager:playSample(self.ringbackSample)
    end
end

function DerwenMobilePhone:cancelPendingCall()
    self.pendingCall = nil
    self.contactStatus = nil
    if self.ringbackSample ~= nil and g_soundManager ~= nil then
        g_soundManager:stopSample(self.ringbackSample)
    end
end

function DerwenMobilePhone:updatePendingCall(dt)
    local call = self.pendingCall
    if call == nil then return end
    if not self.loaded or not self.isOpen or self.screenMode ~= "contacts" or g_currentMission ~= call.mission
        or self.contacts[call.entry.id] ~= call.entry then
        self:cancelPendingCall()
        return
    end
    call.remaining = call.remaining - math.max(0, dt or 0)
    if call.remaining > 0 then return end
    local entry, mission = call.entry, call.mission
    self:cancelPendingCall()
    local function returnToPhone()
        if g_currentMission ~= mission or not self.loaded then return end
        self:setOpen(true)
        self.screenMode = "contacts"
    end
    self:setOpen(false)
    local ok, opened = pcall(entry.onCall, returnToPhone)
    if not ok or opened ~= true then
        returnToPhone()
        self.contactStatus = "UNAVAILABLE"
    end
end

function DerwenMobilePhone:normaliseActionOptions(options)
    local actions = type(options) == "table" and options.actions or nil
    if type(actions) ~= "table" then return nil end

    local function cleanAction(action)
        if type(action) ~= "table" then return nil end
        local id = cleanText(action.id, "")
        local label = cleanText(action.label, "")
        if id == "" or label == "" then return nil end
        return {
            id = id,
            label = label,
            resultLabel = cleanText(action.resultLabel, label)
        }
    end

    local left = cleanAction(actions.left)
    local right = cleanAction(actions.right)
    if left == nil and right == nil then return nil end

    local scope = tostring(actions.scope or "player")
    if scope ~= "farm" then scope = "player" end

    return {
        token = cleanText(actions.token, ""),
        scope = scope,
        left = left,
        right = right
    }
end

function DerwenMobilePhone:registerActionHandler(sourceId, actionId, callback)
    sourceId = cleanText(sourceId, "")
    actionId = cleanText(actionId, "")
    if sourceId == "" or actionId == "" or type(callback) ~= "function" then
        return false
    end
    self.actionHandlers[sourceId] = self.actionHandlers[sourceId] or {}
    self.actionHandlers[sourceId][actionId] = callback
    Logging.info("[DerwenMobilePhone][API] Registered action handler source=%s action=%s", sourceId, actionId)
    return true
end

function DerwenMobilePhone:sendNotification(sender, title, message, options)
    options = options or {}
    local sourceId = options.sourceId or sender or "OTHER"
    local actions = self:normaliseActionOptions(options)

    -- Actionable decisions are server-authoritative only. A client may still send
    -- ordinary notifications, but it cannot manufacture a server action token.
    if actions ~= nil and (g_currentMission == nil or not g_currentMission:getIsServer()) then
        Logging.warning("[DerwenMobilePhone][API] Ignoring actionable options from client-side notification source=%s", tostring(sourceId))
        actions = nil
    end

    local internalOptions = {
        sender = sender,
        farmId = options.farmId,
        userKey = options.userKey,
        dedupKey = options.dedupKey,
        category = options.category,
        silent = options.silent,
        localOnly = options.localOnly == true,
        actions = actions
    }

    return self:routeNotification(sourceId, title, message, internalOptions)
end

-- Legacy/internal API retained for backwards compatibility with integrations
-- created before the public API. It now uses the same MP-safe routing layer.
-- New third-party integrations should use g_currentMission.derwenPhoneAPI.
function DerwenMobilePhone:pushNotification(sourceId, title, message, options)
    return self:routeNotification(sourceId, title, message, options or {})
end

DerwenMobilePhone.notify = DerwenMobilePhone.pushNotification

-- ---------------------------------------------------------------------------
-- Advanced Damage System compatibility
-- ---------------------------------------------------------------------------
-- ADS owns all maintenance/inspection state. The phone reads only the public
-- vehicle specialization state that ADS attaches to vehicles and never edits it.
-- Only completed MAINTENANCE, INSPECTION and REPAIR log entries are routed.
-- OVERHAUL, breakdowns and live warnings remain entirely within ADS.
--
-- We intentionally do not depend on AdvancedDamageSystem / ADS event globals.
-- Cross-mod globals are not a reliable interface in FS mod environments. The
-- vehicle specialization and its maintenanceLog are the stable data surfaces
-- already present on the live vehicle.

DerwenMobilePhone.ADS_TYPE_INSPECTION = "ads_spec_state_inspection"
DerwenMobilePhone.ADS_TYPE_MAINTENANCE = "ads_spec_state_maintenance"
DerwenMobilePhone.ADS_TYPE_REPAIR = "ads_spec_state_repair"
DerwenMobilePhone.ADS_WORKSHOP_DEALER = "ads_spec_workshop_dealer"
DerwenMobilePhone.ADS_WORKSHOP_MOBILE = "ads_spec_workshop_mobile"
DerwenMobilePhone.ADS_WORKSHOP_OWN = "ads_spec_workshop_own"

function DerwenMobilePhone:isADSCompletionType(serviceType)
    return serviceType == DerwenMobilePhone.ADS_TYPE_MAINTENANCE
        or serviceType == DerwenMobilePhone.ADS_TYPE_INSPECTION
        or serviceType == DerwenMobilePhone.ADS_TYPE_REPAIR
end

function DerwenMobilePhone:getADSVisibleIssueCount(entry)
    local count = 0
    local conditionData = entry ~= nil and entry.conditionData or nil
    local breakdowns = conditionData ~= nil and conditionData.activeBreakdowns or nil
    if type(breakdowns) == "table" then
        for _, breakdown in pairs(breakdowns) do
            if type(breakdown) == "table" and breakdown.isVisible == true then
                count = count + 1
            end
        end
    end
    return count
end

function DerwenMobilePhone:getADSWorkshopSender(entry)
    local location = entry ~= nil and entry.location or nil
    if location == DerwenMobilePhone.ADS_WORKSHOP_DEALER then
        return "Dealer Workshop"
    elseif location == DerwenMobilePhone.ADS_WORKSHOP_MOBILE then
        return "Mobile Mechanic"
    elseif location == DerwenMobilePhone.ADS_WORKSHOP_OWN then
        return "Farm Workshop"
    end
    return "Workshop"
end

function DerwenMobilePhone:getADSOwnerFarmId(vehicle)
    if vehicle == nil then return 0 end
    if vehicle.getOwnerFarmId ~= nil then
        return tonumber(vehicle:getOwnerFarmId()) or 0
    end
    return tonumber(vehicle.ownerFarmId) or 0
end

function DerwenMobilePhone:isADSLocalVehicle(vehicle)
    if g_currentMission == nil or not g_currentMission:getIsClient() then
        return false
    end
    local localFarmId = g_currentMission.getFarmId ~= nil and g_currentMission:getFarmId() or self:getLocalFarmId()
    local ownerFarmId = self:getADSOwnerFarmId(vehicle)
    return ownerFarmId ~= 0 and ownerFarmId == localFarmId
end

function DerwenMobilePhone:getADSVehicleKey(vehicle)
    if vehicle == nil then return "nil" end
    return tostring(vehicle.uniqueId or vehicle.id or vehicle)
end

function DerwenMobilePhone:getADSNotificationKey(vehicle, entry)
    return string.format("%s:%s:%s", self:getADSVehicleKey(vehicle), tostring(entry ~= nil and entry.id or 0), tostring(entry ~= nil and entry.type or ""))
end

function DerwenMobilePhone:isValidADSCompletionEntry(entry)
    if type(entry) ~= "table" then return false end
    if not self:isADSCompletionType(entry.type) then return false end
    if entry.isCompleted == false then return false end
    if entry.isVisible == false then return false end
    return true
end

function DerwenMobilePhone:getADSLatestCompletionEntry(vehicle)
    local spec = vehicle ~= nil and vehicle.spec_AdvancedDamageSystem or nil
    local log = spec ~= nil and spec.maintenanceLog or nil
    if type(log) ~= "table" then return nil end

    for i = #log, 1, -1 do
        local entry = log[i]
        if self:isValidADSCompletionEntry(entry) then
            return entry
        end
    end
    return nil
end

function DerwenMobilePhone:handleADSCompletion(vehicle, entry)
    if not self:isADSLocalVehicle(vehicle) or not self:isValidADSCompletionEntry(entry) then
        return false
    end

    local key = self:getADSNotificationKey(vehicle, entry)
    if self.adsRecentNotifications[key] == true then
        return false
    end
    self.adsRecentNotifications[key] = true

    local vehicleName = "Vehicle"
    if vehicle ~= nil and vehicle.getFullName ~= nil then
        vehicleName = cleanText(vehicle:getFullName(), "Vehicle")
    end

    local issueCount = self:getADSVisibleIssueCount(entry)
    local title
    local message
    local category

    if entry.type == DerwenMobilePhone.ADS_TYPE_INSPECTION then
        title = "Inspection Result"
        category = "adsInspection"
        if issueCount == 0 then
            message = string.format("%s: Inspection complete. No issues detected.", vehicleName)
        else
            message = string.format("%s: Inspection complete. %d issue%s detected.", vehicleName, issueCount, issueCount == 1 and "" or "s")
        end
    elseif entry.type == DerwenMobilePhone.ADS_TYPE_REPAIR then
        title = "Repair Complete"
        category = "adsRepair"
        if issueCount == 0 then
            message = string.format("%s: Repair complete. Vehicle is ready.", vehicleName)
        else
            message = string.format("%s: Repair complete. %d known issue%s remain%s.", vehicleName, issueCount, issueCount == 1 and "" or "s", issueCount == 1 and "s" or "")
        end
    else
        title = "Maintenance Complete"
        category = "adsMaintenance"
        if issueCount == 0 then
            message = string.format("%s: Maintenance complete. Vehicle is ready.", vehicleName)
        else
            message = string.format("%s: Maintenance complete. %d known issue%s remain%s.", vehicleName, issueCount, issueCount == 1 and "" or "s", issueCount == 1 and "s" or "")
        end
    end

    self:pushNotification("ADS", title, message, {
        sender = self:getADSWorkshopSender(entry),
        farmId = self:getADSOwnerFarmId(vehicle),
        category = category,
        localOnly = true
    })

    Logging.info("[DerwenMobilePhone][ADS] Routed %s for '%s' issues=%d entry=%s", tostring(entry.type), tostring(vehicleName), issueCount, tostring(entry.id))
    return true
end

function DerwenMobilePhone:baselineADSVehicle(vehicle)
    if vehicle == nil or vehicle.spec_AdvancedDamageSystem == nil then return end
    local vehicleKey = self:getADSVehicleKey(vehicle)
    if self.adsVehicleBaselined[vehicleKey] then return end

    local log = vehicle.spec_AdvancedDamageSystem.maintenanceLog
    if type(log) == "table" then
        for _, entry in ipairs(log) do
            if self:isValidADSCompletionEntry(entry) then
                self.adsRecentNotifications[self:getADSNotificationKey(vehicle, entry)] = true
            end
        end
    end
    self.adsVehicleBaselined[vehicleKey] = true
end

function DerwenMobilePhone:scanADSCompletions(routeNew)
    local mission = g_currentMission
    local vehicles = mission ~= nil and mission.vehicleSystem ~= nil and mission.vehicleSystem.vehicles or nil
    if type(vehicles) ~= "table" then return 0 end

    local routed = 0
    for _, vehicle in pairs(vehicles) do
        if vehicle ~= nil and vehicle.spec_AdvancedDamageSystem ~= nil and self:isADSLocalVehicle(vehicle) then
            local vehicleKey = self:getADSVehicleKey(vehicle)
            if not self.adsVehicleBaselined[vehicleKey] then
                self:baselineADSVehicle(vehicle)
            elseif routeNew then
                local log = vehicle.spec_AdvancedDamageSystem.maintenanceLog
                if type(log) == "table" then
                    for _, entry in ipairs(log) do
                        if self:isValidADSCompletionEntry(entry) and self.adsRecentNotifications[self:getADSNotificationKey(vehicle, entry)] ~= true then
                            if self:handleADSCompletion(vehicle, entry) then
                                routed = routed + 1
                            end
                        end
                    end
                end
            end
        end
    end
    return routed
end

function DerwenMobilePhone:getADSExpectedCompletionNeedle(vehicle, entry)
    if vehicle == nil or entry == nil or g_i18n == nil then return nil end
    local vehicleName = vehicle.getFullName ~= nil and cleanText(vehicle:getFullName(), "") or ""
    if vehicleName == "" then return nil end
    local serviceLabel = g_i18n:getText(entry.type)
    local completedLabel = g_i18n:getText("ads_spec_maintenance_complete_notification")
    if serviceLabel == nil or serviceLabel == "" or completedLabel == nil or completedLabel == "" then
        return nil
    end
    return vehicleName .. ": " .. tostring(serviceLabel) .. " " .. tostring(completedLabel)
end

function DerwenMobilePhone:findADSCompletionForHudText(text)
    if type(text) ~= "string" then return nil, nil end
    local mission = g_currentMission
    local vehicles = mission ~= nil and mission.vehicleSystem ~= nil and mission.vehicleSystem.vehicles or nil
    if type(vehicles) ~= "table" then return nil, nil end

    for _, vehicle in pairs(vehicles) do
        if vehicle ~= nil and vehicle.spec_AdvancedDamageSystem ~= nil and self:isADSLocalVehicle(vehicle) then
            local entry = self:getADSLatestCompletionEntry(vehicle)
            if entry ~= nil then
                local key = self:getADSNotificationKey(vehicle, entry)
                local needle = self:getADSExpectedCompletionNeedle(vehicle, entry)
                if needle ~= nil and string.find(text, needle, 1, true) == 1 then
                    return vehicle, entry
                end
                -- Translation fallback: still require the notification to start
                -- with the exact ADS vehicle name and a brand-new qualifying log
                -- entry. This keeps the wrapper narrow even if a translation key
                -- changes in a future ADS build.
                if self.adsRecentNotifications[key] ~= true and vehicle.getFullName ~= nil then
                    local prefix = cleanText(vehicle:getFullName(), "") .. ": "
                    if prefix ~= ": " and string.find(text, prefix, 1, true) == 1 then
                        return vehicle, entry
                    end
                end
            end
        end
    end
    return nil, nil
end

function DerwenMobilePhone:tryInstallADSBridge()
    if self.adsBridgeInstalled then return true end
    if g_currentMission == nil or not g_currentMission:getIsClient() then return false end
    if g_modIsLoaded ~= nil and g_modIsLoaded["FS25_AdvancedDamageSystem"] ~= true then
        return false
    end

    local hud = g_currentMission.hud
    if hud == nil or hud.addSideNotification == nil then return false end

    local phone = self
    self.adsOriginalHudAddSideNotification = hud.addSideNotification
    self.adsHudWrapper = function(hudSelf, color, text, ...)
        local vehicle, entry = phone:findADSCompletionForHudText(text)
        if vehicle ~= nil and entry ~= nil then
            local routed = phone:handleADSCompletion(vehicle, entry)
            if routed or phone.adsRecentNotifications[phone:getADSNotificationKey(vehicle, entry)] == true then
                -- ADS plays its maintenance-complete sample immediately after
                -- this side notification. Suppress that next sample only, so the
                -- phone ringtone is the sole audible completion cue.
                phone.adsSuppressNextSampleUntil = (g_time or 0) + 100
                Logging.info("[DerwenMobilePhone][ADS] Suppressed ADS completion HUD notification for '%s'", tostring(vehicle.getFullName ~= nil and vehicle:getFullName() or "Vehicle"))
                return
            end
        end
        return phone.adsOriginalHudAddSideNotification(hudSelf, color, text, ...)
    end
    hud.addSideNotification = self.adsHudWrapper

    if g_soundManager ~= nil and g_soundManager.playSample ~= nil then
        self.adsOriginalPlaySample = g_soundManager.playSample
        self.adsPlaySampleWrapper = function(soundManager, sample, ...)
            local now = g_time or 0
            if now <= (phone.adsSuppressNextSampleUntil or -1) then
                phone.adsSuppressNextSampleUntil = -1
                Logging.info("[DerwenMobilePhone][ADS] Suppressed ADS completion sound")
                return
            end
            return phone.adsOriginalPlaySample(soundManager, sample, ...)
        end
        g_soundManager.playSample = self.adsPlaySampleWrapper
    end

    -- Mark pre-existing history as seen so loading a save never floods the inbox.
    self:scanADSCompletions(false)
    self.adsBridgeInstalled = true
    Logging.info("[DerwenMobilePhone][ADS] Compatibility bridge installed via vehicle specialization/log (maintenance + inspection + repair completion only)")
    return true
end

function DerwenMobilePhone:removeADSBridge()
    if not self.adsBridgeInstalled then return end

    local hud = g_currentMission ~= nil and g_currentMission.hud or nil
    if hud ~= nil and self.adsHudWrapper ~= nil and hud.addSideNotification == self.adsHudWrapper then
        hud.addSideNotification = self.adsOriginalHudAddSideNotification
    end

    if g_soundManager ~= nil and self.adsPlaySampleWrapper ~= nil and g_soundManager.playSample == self.adsPlaySampleWrapper then
        g_soundManager.playSample = self.adsOriginalPlaySample
    end

    self.adsBridgeInstalled = false
    self.adsRecentNotifications = {}
    self.adsVehicleBaselined = {}
    self.adsScanTimer = 0
    self.adsOriginalHudAddSideNotification = nil
    self.adsHudWrapper = nil
    self.adsOriginalPlaySample = nil
    self.adsPlaySampleWrapper = nil
    self.adsSuppressNextSampleUntil = -1
end

-- ---------------------------------------------------------------------------
-- Seasonal Wool Production compatibility
-- ---------------------------------------------------------------------------
-- Seasonal Wool Production v1.0.0.2 emits its advance reminder through its
-- own MP-safe notification event, but the event payload contains only the
-- rendered notification text and type. To avoid depending on Argsy's Lua
-- globals, this bridge observes the final client-side mission notification and
-- intercepts only the exact one-period-ahead reminder used by the current mod.
-- No other Seasonal Wool notification is touched.

DerwenMobilePhone.SEASONAL_WOOL_MOD_NAME = "FS25_SeasonalWoolProduction"
DerwenMobilePhone.SEASONAL_WOOL_REMINDER = "Shearing team arrives next month! Prepare your sheep pens."
DerwenMobilePhone.SEASONAL_WOOL_DEDUPE_MS = 2500

function DerwenMobilePhone:isSeasonalWoolReminder(text)
    return type(text) == "string" and text == DerwenMobilePhone.SEASONAL_WOOL_REMINDER
end

function DerwenMobilePhone:routeSeasonalWoolReminder()
    if g_currentMission == nil or not g_currentMission:getIsClient() then
        return false
    end

    local now = g_time or 0
    if now - (self.seasonalWoolLastReminderTime or -5000) < DerwenMobilePhone.SEASONAL_WOOL_DEDUPE_MS then
        return true
    end
    self.seasonalWoolLastReminderTime = now

    local ok = self:pushNotification(
        DerwenMobilePhone.SEASONAL_WOOL_MOD_NAME,
        "Shearing Reminder",
        DerwenMobilePhone.SEASONAL_WOOL_REMINDER,
        {
            sender = "Shearing Team",
            category = "seasonalWoolReminder",
            localOnly = true
        }
    )

    if ok then
        Logging.info("[DerwenMobilePhone][SeasonalWool] Routed advance shearing reminder")
    else
        Logging.warning("[DerwenMobilePhone][SeasonalWool] Could not route advance shearing reminder")
    end
    return ok
end

function DerwenMobilePhone:tryInstallSeasonalWoolBridge()
    if self.seasonalWoolBridgeInstalled then return true end
    if g_currentMission == nil or not g_currentMission:getIsClient() then return false end
    if g_modIsLoaded == nil or g_modIsLoaded[DerwenMobilePhone.SEASONAL_WOOL_MOD_NAME] ~= true then
        return false
    end
    if g_currentMission.addIngameNotification == nil then return false end

    local phone = self
    local mission = g_currentMission
    self.seasonalWoolOriginalAddIngameNotification = mission.addIngameNotification
    self.seasonalWoolNotificationWrapper = function(missionSelf, notificationType, text, ...)
        if phone:isSeasonalWoolReminder(text) then
            -- Replace only SWP's advance reminder with a phone message. If
            -- delivery cannot be accepted for any reason, fall back to Argsy's
            -- original notification so the player never silently loses it.
            if phone:routeSeasonalWoolReminder() then
                return
            end
        end
        return phone.seasonalWoolOriginalAddIngameNotification(missionSelf, notificationType, text, ...)
    end
    mission.addIngameNotification = self.seasonalWoolNotificationWrapper

    self.seasonalWoolBridgeInstalled = true
    Logging.info("[DerwenMobilePhone][SeasonalWool] Compatibility bridge installed (advance shearing reminder only)")
    return true
end

function DerwenMobilePhone:removeSeasonalWoolBridge()
    if not self.seasonalWoolBridgeInstalled then return end

    local mission = g_currentMission
    if mission ~= nil
        and self.seasonalWoolNotificationWrapper ~= nil
        and mission.addIngameNotification == self.seasonalWoolNotificationWrapper then
        mission.addIngameNotification = self.seasonalWoolOriginalAddIngameNotification
    end

    self.seasonalWoolBridgeInstalled = false
    self.seasonalWoolOriginalAddIngameNotification = nil
    self.seasonalWoolNotificationWrapper = nil
    self.seasonalWoolLastReminderTime = -5000
end

-- ---------------------------------------------------------------------------
-- Farmland Market compatibility
-- ---------------------------------------------------------------------------
-- Ritter's Farmland Market already owns and synchronises watchlist state. Its
-- two watchlist notifications are generated only after the local farm/watchlist
-- filters have run, so this bridge deliberately observes the final HUD message
-- instead of reading or changing Farmland Market state.
--
-- Routed to the phone:
--   * watched farmland becomes available for sale
--   * negotiation cooldown ends on a watched farmland
--
-- Negotiation results, ordinary market UI and all non-watchlist messages remain
-- entirely owned by Farmland Market.

DerwenMobilePhone.FARMLAND_MARKET_MOD_NAME = "FS25_FarmlandMarket"
DerwenMobilePhone.FARMLAND_MARKET_TITLE_KEYS = {
    "rm_fm_watchlist_now_for_sale_title",
    "rm_fm_watchlist_cooldown_ended_title"
}
DerwenMobilePhone.FARMLAND_MARKET_FALLBACK_TITLES = {
    ["Farmland watchlist update"] = true,
    ["Aggiornamento lista osservati terreni agricoli"] = true
}

function DerwenMobilePhone:isFarmlandMarketWatchlistMessage(title, message)
    if type(title) ~= "string" or type(message) ~= "string" or message == "" then
        return false
    end

    if DerwenMobilePhone.FARMLAND_MARKET_FALLBACK_TITLES[title] == true then
        return true
    end

    -- Prefer the active game's localized Farmland Market title where the key is
    -- visible through GIANTS' global i18n registry. The English/Italian fallbacks
    -- above cover the languages shipped by the attached Farmland Market build if
    -- another mod environment does not expose those keys cross-mod.
    if g_i18n ~= nil and g_i18n.getText ~= nil then
        for _, key in ipairs(DerwenMobilePhone.FARMLAND_MARKET_TITLE_KEYS) do
            local ok, localized = pcall(g_i18n.getText, g_i18n, key)
            if ok and type(localized) == "string" and localized ~= "" and localized ~= key and title == localized then
                return true
            end
        end
    end

    return false
end

function DerwenMobilePhone:routeFarmlandMarketWatchlist(title, message)
    if g_currentMission == nil or not g_currentMission:getIsClient() then
        return false
    end

    local ok = self:pushNotification(
        DerwenMobilePhone.FARMLAND_MARKET_MOD_NAME,
        "Watchlist Update",
        message,
        {
            sender = "Farmland Market",
            category = "farmlandWatchlist",
            localOnly = true
        }
    )

    if ok then
        Logging.info("[DerwenMobilePhone][FarmlandMarket] Routed watchlist notification: %s", tostring(message))
    else
        Logging.warning("[DerwenMobilePhone][FarmlandMarket] Could not route watchlist notification")
    end
    return ok
end

function DerwenMobilePhone:tryInstallFarmlandMarketBridge()
    if g_currentMission == nil or not g_currentMission:getIsClient() then return false end

    -- Do not gate this hook on g_modIsLoaded. Cross-mod visibility of that table
    -- is not a stable integration surface in every FS25 load context. The hook is
    -- harmless without Farmland Market because it only reacts to that mod's very
    -- specific watchlist title.
    local hud = g_currentMission.hud
    if hud == nil or hud.showInGameMessage == nil then return false end

    -- If our wrapper is still the active final presentation method, nothing to do.
    if self.farmlandMarketHudWrapper ~= nil and hud.showInGameMessage == self.farmlandMarketHudWrapper then
        self.farmlandMarketBridgeInstalled = true
        return true
    end

    -- Capture (rather than dynamically look up) the current downstream method.
    -- This makes the chain safe even if another mod wrapped our previous hook and
    -- we need to re-attach later.
    local downstream = hud.showInGameMessage
    local phone = self
    local wrapper
    wrapper = function(hudSelf, title, message, ...)
        if phone:isFarmlandMarketWatchlistMessage(title, message) then
            -- Farmland Market has already performed its local farm/watchlist
            -- filtering by the time this final HUD call is reached. Persist only
            -- for this player. Fall through if phone delivery ever fails.
            if phone:routeFarmlandMarketWatchlist(title, message) then
                Logging.info("[DerwenMobilePhone][FarmlandMarket] Suppressed original watchlist popup")
                return
            end
        end
        return downstream(hudSelf, title, message, ...)
    end

    local wasInstalled = self.farmlandMarketBridgeInstalled
    self.farmlandMarketOriginalShowInGameMessage = downstream
    self.farmlandMarketHudWrapper = wrapper
    hud.showInGameMessage = wrapper
    self.farmlandMarketBridgeInstalled = true

    if wasInstalled then
        Logging.info("[DerwenMobilePhone][FarmlandMarket] Compatibility bridge re-attached to final HUD presentation path")
    else
        Logging.info("[DerwenMobilePhone][FarmlandMarket] Compatibility bridge installed (watchlist for-sale + cooldown updates only)")
    end
    return true
end

function DerwenMobilePhone:removeFarmlandMarketBridge()
    if not self.farmlandMarketBridgeInstalled then return end

    local hud = g_currentMission ~= nil and g_currentMission.hud or nil
    if hud ~= nil
        and self.farmlandMarketHudWrapper ~= nil
        and hud.showInGameMessage == self.farmlandMarketHudWrapper then
        hud.showInGameMessage = self.farmlandMarketOriginalShowInGameMessage
    end

    self.farmlandMarketBridgeInstalled = false
    self.farmlandMarketOriginalShowInGameMessage = nil
    self.farmlandMarketHudWrapper = nil
    self.farmlandMarketBridgeCheckTimer = 0
end

-- ---------------------------------------------------------------------------
-- Red Tape compatibility
-- ---------------------------------------------------------------------------
-- Red Tape already centralises notified policy/scheme/grant events through the
-- live g_currentMission.RedTape.EventLog object. Rather than matching translated
-- HUD strings, the phone wraps that one instance and preserves Red Tape's event
-- log while replacing only the selected final notification with a phone message.
--
-- Routed to the phone:
--   * grant approved / rejected / payment awarded
--   * policy warning / fine
--   * scheme payout
--
-- Scheme availability/expiry notices, policy lifecycle, policy points,
-- active-scheme-ended messages and tax remain entirely with Red Tape.

DerwenMobilePhone.RED_TAPE_EVENT = {
    SCHEME_PAYOUT = 6,
    POLICY_WARNING = 8,
    POLICY_FINE = 9,
    GRANT_APPROVED = 10,
    GRANT_REJECTED = 11,
    GRANT_COMPLETED = 12
}

function DerwenMobilePhone:isRedTapeLocalRecipient(farmId, sendNotification)
    if sendNotification ~= true or g_currentMission == nil or not g_currentMission:getIsClient() then
        return false
    end

    local eventFarmId = tonumber(farmId) or -1
    local currentFarmId = g_currentMission.getFarmId ~= nil and tonumber(g_currentMission:getFarmId()) or 0
    return eventFarmId == -1 or eventFarmId == currentFarmId
end

function DerwenMobilePhone:getRedTapePresentation(farmId, eventType)
    local t = tonumber(eventType)
    local E = DerwenMobilePhone.RED_TAPE_EVENT

    if t == E.SCHEME_PAYOUT then
        return "Scheme Administration", "Scheme Payment", "schemePayout"
    elseif t == E.POLICY_WARNING then
        return "Compliance Office", "Policy Warning", "policyWarning"
    elseif t == E.POLICY_FINE then
        return "Compliance Office", "Policy Fine", "policyFine"
    elseif t == E.GRANT_APPROVED then
        return "Grant Administration", "Grant Approved", "grantApproved"
    elseif t == E.GRANT_REJECTED then
        return "Grant Administration", "Grant Rejected", "grantRejected"
    elseif t == E.GRANT_COMPLETED then
        return "Grant Administration", "Grant Payment Awarded", "grantPayment"
    end

    return nil
end

function DerwenMobilePhone:routeRedTapeEvent(farmId, eventType, detail)
    if g_currentMission == nil or not g_currentMission:getIsClient() then
        return false
    end

    local sender, title, category = self:getRedTapePresentation(farmId, eventType)
    if sender == nil then return false end

    local body = cleanText(detail, "")
    if body == "" then return false end

    -- Protect host/SP against the same networked Red Tape event being observed
    -- twice in the same process. The key includes Red Tape's final detail text so
    -- distinct grants/payouts/fines are not collapsed.
    local now = g_time or 0
    local key = string.format("%s:%s:%s", tostring(eventType), tostring(farmId or -1), body)
    local previous = self.redTapeRecentNotifications[key]
    if previous ~= nil and now - previous < 1500 then
        return true
    end

    local ok = self:pushNotification(
        "FS25_RedTape",
        title,
        body,
        {
            sender = sender,
            category = category,
            localOnly = true
        }
    )

    if ok then
        self.redTapeRecentNotifications[key] = now
        Logging.info("[DerwenMobilePhone][RedTape] Routed eventType=%s title='%s'", tostring(eventType), tostring(title))
    else
        Logging.warning("[DerwenMobilePhone][RedTape] Could not route eventType=%s", tostring(eventType))
    end
    return ok
end

function DerwenMobilePhone:tryInstallRedTapeBridge()
    if g_currentMission == nil or not g_currentMission:getIsClient() then return false end

    local redTape = g_currentMission.RedTape
    local eventLog = redTape ~= nil and redTape.EventLog or nil
    if eventLog == nil or type(eventLog.addEvent) ~= "function" then return false end

    if self.redTapeBridgeInstalled and self.redTapeEventLogObject == eventLog then
        return true
    end

    self:removeRedTapeBridge()

    local downstream = eventLog.addEvent
    local phone = self
    local wrapper = function(eventLogSelf, farmId, eventType, detail, sendNotification, ...)
        local sender = phone:getRedTapePresentation(farmId, eventType)
        if sender ~= nil and phone:isRedTapeLocalRecipient(farmId, sendNotification) then
            -- Route first. If delivery succeeds, still call Red Tape's original
            -- function with notifications disabled so its EventLog and RT_DATA_UPDATED
            -- publication remain completely intact. If delivery fails, fall through
            -- with the original flag so Red Tape's normal HUD notification survives.
            if phone:routeRedTapeEvent(farmId, eventType, detail) then
                Logging.info("[DerwenMobilePhone][RedTape] Suppressed original Red Tape notification")
                return downstream(eventLogSelf, farmId, eventType, detail, false, ...)
            end
        end
        return downstream(eventLogSelf, farmId, eventType, detail, sendNotification, ...)
    end

    self.redTapeEventLogObject = eventLog
    self.redTapeOriginalAddEvent = downstream
    self.redTapeAddEventWrapper = wrapper
    eventLog.addEvent = wrapper
    self.redTapeBridgeInstalled = true

    Logging.info("[DerwenMobilePhone][RedTape] Compatibility bridge installed (grants + policy warning/fine + scheme payout only)")
    return true
end

function DerwenMobilePhone:removeRedTapeBridge()
    local eventLog = self.redTapeEventLogObject
    if eventLog ~= nil
        and self.redTapeAddEventWrapper ~= nil
        and eventLog.addEvent == self.redTapeAddEventWrapper then
        eventLog.addEvent = self.redTapeOriginalAddEvent
    end

    self.redTapeBridgeInstalled = false
    self.redTapeEventLogObject = nil
    self.redTapeOriginalAddEvent = nil
    self.redTapeAddEventWrapper = nil
    self.redTapeBridgeCheckTimer = 0
    self.redTapeRecentNotifications = {}
end

function DerwenMobilePhone:getNotifications()
    return self.messages
end

function DerwenMobilePhone:getUnreadCount()
    local count = 0
    for _, entry in ipairs(self.messages) do
        if not entry.read then count = count + 1 end
    end
    return count
end

function DerwenMobilePhone:markCurrentRead()
    local entry = self.messages[self.currentIndex]
    if entry ~= nil and entry.read ~= true then
        entry.read = true
        self:syncInboxState(DerwenPhoneInboxStateEvent ~= nil and DerwenPhoneInboxStateEvent.OP_READ or 1, entry.id or 0)
    end
end

function DerwenMobilePhone:deleteCurrentMessage()
    if #self.messages == 0 then return false end
    local entry = self.messages[self.currentIndex]
    local messageId = entry ~= nil and entry.id or 0
    if entry ~= nil then
        self.messageScrollOffsets[tostring(entry.id or self.currentIndex)] = nil
    end
    table.remove(self.messages, self.currentIndex)
    if self.currentIndex > #self.messages then
        self.currentIndex = math.max(1, #self.messages)
    end
    if messageId ~= 0 then
        self:syncInboxState(DerwenPhoneInboxStateEvent ~= nil and DerwenPhoneInboxStateEvent.OP_DELETE or 2, messageId)
    end
    if self.screenMode == "messages" then
        self:resetCurrentMessageScroll()
        self:markCurrentRead()
    end
    return true
end

function DerwenMobilePhone:clearMessages()
    self.messages = {}
    self.messageScrollOffsets = {}
    self.currentMessageMaxScroll = 0
    self.currentIndex = 1
    self:syncInboxState(DerwenPhoneInboxStateEvent ~= nil and DerwenPhoneInboxStateEvent.OP_CLEAR or 3, 0)
end

function DerwenMobilePhone:getSavePath()
    if g_currentMission ~= nil and g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.savegameDirectory ~= nil then
        return g_currentMission.missionInfo.savegameDirectory .. "/" .. DerwenMobilePhone.XML_FILENAME
    end
    return nil
end

function DerwenMobilePhone:getPlayerUserKey(player)
    if player == nil then return nil end
    local value = nil
    if player.getUniqueUserId ~= nil then
        value = player:getUniqueUserId()
    end
    value = value or player.uniqueUserId or player.userId
    if value == nil then return nil end
    return tostring(value)
end

function DerwenMobilePhone:getLocalUserKey()
    return self:getPlayerUserKey(g_localPlayer)
end

function DerwenMobilePhone:getPlayerForConnection(connection)
    if g_currentMission == nil or connection == nil then return nil end
    if g_currentMission.getPlayerByConnection ~= nil then
        local player = g_currentMission:getPlayerByConnection(connection)
        if player ~= nil then return player end
    end
    local players = g_currentMission.playerSystem ~= nil and g_currentMission.playerSystem.players or nil
    if type(players) == "table" then
        for _, player in pairs(players) do
            if player ~= nil and player.connection == connection then
                return player
            end
        end
    end
    return nil
end

function DerwenMobilePhone:getServerMailbox(userKey, create)
    if userKey == nil then return nil end
    local mailbox = self.serverMailboxes[userKey]
    if mailbox == nil and create then
        mailbox = {nextId = 1, messages = {}}
        self.serverMailboxes[userKey] = mailbox
    end
    return mailbox
end

function DerwenMobilePhone:copyEntry(entry)
    return {
        id = tonumber(entry.id) or 0,
        sourceId = cleanText(entry.sourceId, "OTHER"),
        sender = cleanText(entry.sender, "Farm"),
        title = cleanText(entry.title, "Notification"),
        message = cleanText(entry.message, ""),
        category = cleanText(entry.category, "general"),
        farmId = tonumber(entry.farmId) or 0,
        createdDay = tonumber(entry.createdDay) or 0,
        read = entry.read == true,
        actionToken = cleanText(entry.actionToken, ""),
        actionScope = entry.actionScope == "farm" and "farm" or "player",
        actionLeftId = cleanText(entry.actionLeftId, ""),
        actionLeftLabel = cleanText(entry.actionLeftLabel, ""),
        actionLeftResult = cleanText(entry.actionLeftResult, ""),
        actionRightId = cleanText(entry.actionRightId, ""),
        actionRightLabel = cleanText(entry.actionRightLabel, ""),
        actionRightResult = cleanText(entry.actionRightResult, ""),
        actionResolved = entry.actionResolved == true,
        actionResult = cleanText(entry.actionResult, "")
    }
end

function DerwenMobilePhone:createServerEntry(userKey, sourceId, title, message, options, actualFarmId)
    local mailbox = self:getServerMailbox(userKey, true)
    if mailbox == nil then return nil end
    options = options or {}
    local integrationKey=cleanText(options.dedupKey,"")
    if integrationKey~="" then
        for _,existing in ipairs(mailbox.messages or {}) do
            if existing.sourceId==sourceId and existing.farmId==actualFarmId and existing.integrationKey==integrationKey then return existing,true end
        end
    end
    local entry = {
        integrationKey=integrationKey,
        id = mailbox.nextId or 1,
        sourceId = cleanText(sourceId, "OTHER"),
        sender = cleanText(options.sender, sourceId or "Farm"),
        title = cleanText(title, "Notification"),
        message = cleanText(message, ""),
        category = cleanText(options.category, "general"),
        farmId = tonumber(actualFarmId) or tonumber(options.farmId) or 0,
        createdDay = g_currentMission ~= nil and g_currentMission.environment ~= nil and g_currentMission.environment.currentDay or 0,
        read = false,
        actionToken = "",
        actionScope = "player",
        actionLeftId = "",
        actionLeftLabel = "",
        actionLeftResult = "",
        actionRightId = "",
        actionRightLabel = "",
        actionRightResult = "",
        actionResolved = false,
        actionResult = ""
    }

    local actions = type(options.actions) == "table" and options.actions or nil
    if actions ~= nil then
        entry.actionToken = cleanText(actions.token, "")
        entry.actionScope = actions.scope == "farm" and "farm" or "player"
        if type(actions.left) == "table" then
            entry.actionLeftId = cleanText(actions.left.id, "")
            entry.actionLeftLabel = cleanText(actions.left.label, "")
            entry.actionLeftResult = cleanText(actions.left.resultLabel, entry.actionLeftLabel)
        end
        if type(actions.right) == "table" then
            entry.actionRightId = cleanText(actions.right.id, "")
            entry.actionRightLabel = cleanText(actions.right.label, "")
            entry.actionRightResult = cleanText(actions.right.resultLabel, entry.actionRightLabel)
        end
    end

    mailbox.nextId = entry.id + 1
    table.insert(mailbox.messages, entry)
    while #mailbox.messages > DerwenMobilePhone.MAX_MESSAGES do
        table.remove(mailbox.messages, 1)
    end
    return entry
end

function DerwenMobilePhone:isEntryVisibleForFarm(entry,farmId)
    return entry.sourceId~="FS25_DM_RealisticFarmFinance" or (tonumber(entry.farmId) or 0)<=0 or tonumber(entry.farmId)==tonumber(farmId)
end
function DerwenMobilePhone:mailboxForFarm(messages,farmId)
    local visible={}
    for _,entry in ipairs(messages or {}) do if self:isEntryVisibleForFarm(entry,farmId) then visible[#visible+1]=entry end end
    return visible
end
function DerwenMobilePhone:receiveNetworkNotification(entry, alert)
    if g_currentMission == nil or not g_currentMission:getIsClient() or type(entry) ~= "table" then
        return false
    end

    if not self:isEntryVisibleForFarm(entry,self:getLocalFarmId()) then return false end
    local copy = self:copyEntry(entry)
    for i, existing in ipairs(self.messages) do
        if existing.id == copy.id then
            self.messages[i] = copy
            if self.pendingActionMessageId == copy.id and copy.actionResolved == true then
                self.pendingActionMessageId = nil
                self.pendingActionSide = nil
            end
            return true
        end
    end

    table.insert(self.messages, copy)
    table.sort(self.messages, function(a, b) return (a.id or 0) < (b.id or 0) end)
    while #self.messages > DerwenMobilePhone.MAX_MESSAGES do
        table.remove(self.messages, 1)
    end

    if not self.isOpen or self.screenMode ~= "messages" then
        self.currentIndex = math.max(1, #self.messages)
    end

    if alert then
        self:playNotificationSound()
        local warning = "Phone Notification Received"
        if g_currentMission.hud ~= nil and g_currentMission.hud.showBlinkingWarning ~= nil then
            g_currentMission.hud:showBlinkingWarning(warning, 3500)
        elseif g_currentMission.addIngameNotification ~= nil and FSBaseMission ~= nil then
            g_currentMission:addIngameNotification(FSBaseMission.INGAME_NOTIFICATION_CRITICAL, warning)
        end
    end
    return true
end

function DerwenMobilePhone:applyMailboxSnapshot(messages)
    if g_currentMission == nil or not g_currentMission:getIsClient() then return end
    self.messages = {}
    self.messageScrollOffsets = {}
    self.currentMessageMaxScroll = 0
    for _, entry in ipairs(self:mailboxForFarm(messages,self:getLocalFarmId())) do
        table.insert(self.messages, self:copyEntry(entry))
    end
    table.sort(self.messages, function(a, b) return (a.id or 0) < (b.id or 0) end)
    self.currentIndex = clamp(self.currentIndex, 1, math.max(1, #self.messages))
    self.networkSyncReady = true
    self.networkSyncRequested = true
    Logging.info("[DerwenMobilePhone][MP] Mailbox sync received messages=%d", #self.messages)
end

function DerwenMobilePhone:migrateLegacyMailboxIfNeeded(userKey)
    if self.legacyMessages == nil or userKey == nil then return end
    local mailbox = self:getServerMailbox(userKey, true)
    if mailbox ~= nil and #mailbox.messages == 0 then
        for _, entry in ipairs(self.legacyMessages) do
            table.insert(mailbox.messages, self:copyEntry(entry))
        end
        mailbox.nextId = math.max(self.legacyNextId or 1, mailbox.nextId or 1)
        Logging.info("[DerwenMobilePhone][MP] Migrated %d legacy message(s) to local player mailbox", #mailbox.messages)
    end
    self.legacyMessages = nil
    self.legacyNextId = 1
end

function DerwenMobilePhone:ensureClientMailboxSync()
    if g_currentMission == nil or not g_currentMission:getIsClient() or g_localPlayer == nil then return end
    local userKey = self:getLocalUserKey()
    if userKey == nil then return end

    if self.localUserKey ~= userKey or self.localInboxFarmId~=self:getLocalFarmId() then
        self.localUserKey = userKey
        self.localInboxFarmId=self:getLocalFarmId()
        self.networkSyncRequested = false
        self.networkSyncReady = false
        self.messages = {}
        self.currentIndex = 1
    end

    if self.networkSyncRequested then return end
    self.networkSyncRequested = true

    if g_server ~= nil then
        self:migrateLegacyMailboxIfNeeded(userKey)
        local mailbox = self:getServerMailbox(userKey, true)
        self:applyMailboxSnapshot(mailbox ~= nil and mailbox.messages or {})
        Logging.info("[DerwenMobilePhone][MP] Local host mailbox ready user=%s", tostring(userKey))
    elseif g_client ~= nil and g_client.getServerConnection ~= nil and DerwenPhoneInboxSyncRequestEvent ~= nil then
        local connection = g_client:getServerConnection()
        if connection ~= nil then
            connection:sendEvent(DerwenPhoneInboxSyncRequestEvent.new())
            Logging.info("[DerwenMobilePhone][MP] Requested mailbox sync from server")
        else
            self.networkSyncRequested = false
        end
    end
end

function DerwenMobilePhone:sendEntryToPlayer(player, entry, alert)
    if player == nil or entry == nil then return false end
    if not self:isEntryVisibleForFarm(entry,player.farmId) then return false end
    local targetKey = self:getPlayerUserKey(player)
    local localKey = self:getLocalUserKey()

    if g_currentMission ~= nil and g_currentMission:getIsClient() and targetKey ~= nil and targetKey == localKey then
        return self:receiveNetworkNotification(entry, alert)
    end

    if player.connection ~= nil and player.connection.sendEvent ~= nil and DerwenPhoneNotificationEvent ~= nil then
        player.connection:sendEvent(DerwenPhoneNotificationEvent.new(entry, alert))
        return true
    end
    return false
end

function DerwenMobilePhone:deliverServerNotification(sourceId, title, message, options)
    if g_currentMission == nil or not g_currentMission:getIsServer() then return false end
    options = options or {}

    local requestedFarmId = tonumber(options.farmId)
    local localOnly = options.localOnly == true
    local localKey = self:getLocalUserKey()
    local players = g_currentMission.playerSystem ~= nil and g_currentMission.playerSystem.players or nil
    if type(players) ~= "table" then return false end

    local delivered = 0
    local seenUsers = {}
    local firstId = nil

    for _, player in pairs(players) do
        local userKey = self:getPlayerUserKey(player)
        local playerFarmId = tonumber(player ~= nil and player.farmId) or 0
        local target = userKey ~= nil and not seenUsers[userKey]

        if target and options.userKey~=nil then target=userKey==options.userKey and playerFarmId==requestedFarmId end
        if target and localOnly then
            target = localKey ~= nil and userKey == localKey
        elseif target and requestedFarmId ~= nil and requestedFarmId > 0 then
            target = playerFarmId == requestedFarmId
        elseif target then
            -- With no explicit farm target, the stable API means "this player".
            -- On a dedicated server there is no local player, so callers must pass farmId.
            target = localKey ~= nil and userKey == localKey
        end

        if target then
            seenUsers[userKey] = true
            local entry,duplicate = self:createServerEntry(userKey, sourceId, title, message, options, playerFarmId)
            if entry ~= nil then
                firstId = firstId or entry.id
                self:sendEntryToPlayer(player, entry, not duplicate and options.silent ~= true)
                delivered = delivered + 1
            end
        end
    end

    if delivered == 0 and localKey == nil and (requestedFarmId == nil or requestedFarmId <= 0) then
        Logging.warning("[DerwenMobilePhone][MP] Server notification rejected: dedicated-server calls must supply options.farmId")
    elseif delivered > 0 then
        Logging.info("[DerwenMobilePhone][MP] Server notification delivered recipients=%d farmId=%s", delivered, tostring(requestedFarmId))
    end

    return delivered > 0, firstId
end

function DerwenMobilePhone:handleClientNotificationRequest(connection, sourceId, sender, title, message, category, silent)
    if g_currentMission == nil or not g_currentMission:getIsServer() then return false end
    local player = self:getPlayerForConnection(connection)
    local userKey = self:getPlayerUserKey(player)
    if player == nil or userKey == nil then return false end

    local farmId = tonumber(player.farmId) or 0
    local entry = self:createServerEntry(userKey, sourceId, title, message, {
        sender = sender,
        category = category,
        farmId = farmId,
        silent = silent
    }, farmId)
    if entry == nil then return false end

    connection:sendEvent(DerwenPhoneNotificationEvent.new(entry, silent ~= true))
    return true
end

function DerwenMobilePhone:handleInboxSyncRequest(connection)
    if g_currentMission == nil or not g_currentMission:getIsServer() then return end
    local player = self:getPlayerForConnection(connection)
    local userKey = self:getPlayerUserKey(player)
    if userKey == nil then return end
    local mailbox = self:getServerMailbox(userKey, true)
    connection:sendEvent(DerwenPhoneInboxSyncEvent.new(self:mailboxForFarm(mailbox and mailbox.messages or {},player.farmId)))
    Logging.info("[DerwenMobilePhone][MP] Sent mailbox sync user=%s messages=%d", tostring(userKey), mailbox ~= nil and #mailbox.messages or 0)
end

function DerwenMobilePhone:applyServerInboxState(userKey, operation, messageId)
    local mailbox = self:getServerMailbox(userKey, false)
    if mailbox == nil then return end

    if operation == (DerwenPhoneInboxStateEvent ~= nil and DerwenPhoneInboxStateEvent.OP_CLEAR or 3) then
        mailbox.messages = {}
        return
    end

    for i = #mailbox.messages, 1, -1 do
        local entry = mailbox.messages[i]
        if (entry.id or 0) == (messageId or 0) then
            if operation == (DerwenPhoneInboxStateEvent ~= nil and DerwenPhoneInboxStateEvent.OP_READ or 1) then
                entry.read = true
            elseif operation == (DerwenPhoneInboxStateEvent ~= nil and DerwenPhoneInboxStateEvent.OP_DELETE or 2) then
                table.remove(mailbox.messages, i)
            end
            return
        end
    end
end

function DerwenMobilePhone:handleInboxStateRequest(connection, operation, messageId)
    if g_currentMission == nil or not g_currentMission:getIsServer() then return end
    local player = self:getPlayerForConnection(connection)
    local userKey = self:getPlayerUserKey(player)
    if userKey ~= nil then
        self:applyServerInboxState(userKey, operation, messageId)
    end
end

function DerwenMobilePhone:syncInboxState(operation, messageId)
    if g_currentMission == nil or not g_currentMission:getIsClient() then return end
    local userKey = self:getLocalUserKey()
    if userKey == nil then return end

    if g_server ~= nil then
        self:applyServerInboxState(userKey, operation, messageId)
    elseif g_client ~= nil and g_client.getServerConnection ~= nil and DerwenPhoneInboxStateEvent ~= nil then
        local connection = g_client:getServerConnection()
        if connection ~= nil then
            connection:sendEvent(DerwenPhoneInboxStateEvent.new(operation, messageId))
        end
    end
end

function DerwenMobilePhone:getEntryAction(entry, side)
    if entry == nil or entry.actionResolved == true then return nil end
    if side == "left" and entry.actionLeftId ~= nil and entry.actionLeftId ~= "" then
        return entry.actionLeftId, entry.actionLeftLabel, entry.actionLeftResult
    elseif side == "right" and entry.actionRightId ~= nil and entry.actionRightId ~= "" then
        return entry.actionRightId, entry.actionRightLabel, entry.actionRightResult
    end
    return nil
end

function DerwenMobilePhone:getPlayerByUserKey(userKey)
    local players = g_currentMission ~= nil and g_currentMission.playerSystem ~= nil and g_currentMission.playerSystem.players or nil
    if type(players) ~= "table" then return nil end
    for _, player in pairs(players) do
        if self:getPlayerUserKey(player) == userKey then return player end
    end
    return nil
end

function DerwenMobilePhone:resolveActionMessages(actorUserKey, triggerEntry, resultLabel)
    if triggerEntry == nil then return end
    local scope = triggerEntry.actionScope == "farm" and "farm" or "player"
    local token = triggerEntry.actionToken or ""
    local sourceId = triggerEntry.sourceId or "OTHER"
    local farmId = tonumber(triggerEntry.farmId) or 0

    for userKey, mailbox in pairs(self.serverMailboxes or {}) do
        local includeMailbox = userKey == actorUserKey
        if scope == "farm" and token ~= "" then includeMailbox = true end
        if includeMailbox then
            for _, entry in ipairs(mailbox.messages or {}) do
                local matches = entry.id == triggerEntry.id and userKey == actorUserKey
                if scope == "farm" and token ~= "" then
                    matches = entry.sourceId == sourceId and entry.actionToken == token and (tonumber(entry.farmId) or 0) == farmId
                end
                if matches and entry.actionResolved ~= true then
                    entry.actionResolved = true
                    entry.actionResult = cleanText(resultLabel, "DONE")
                    local player = self:getPlayerByUserKey(userKey)
                    if player ~= nil then self:sendEntryToPlayer(player, entry, false) end
                end
            end
        end
    end
end

function DerwenMobilePhone:executeActionForPlayer(player, messageId, side)
    if g_currentMission == nil or not g_currentMission:getIsServer() or player == nil then return false, "Action unavailable" end
    local userKey = self:getPlayerUserKey(player)
    local mailbox = self:getServerMailbox(userKey, false)
    if mailbox == nil then return false, "Message unavailable" end

    local entry = nil
    for _, candidate in ipairs(mailbox.messages or {}) do
        if (candidate.id or 0) == (messageId or 0) then entry = candidate break end
    end
    if entry == nil then return false, "Message unavailable" end
    if (tonumber(entry.farmId) or 0)>0 and tonumber(player.farmId)~=tonumber(entry.farmId) then return false,"This message belongs to your previous farm" end
    if entry.actionResolved == true then return false, entry.actionResult ~= "" and entry.actionResult or "Already completed" end

    local actionId, label, resultLabel = self:getEntryAction(entry, side)
    if actionId == nil then return false, "No option assigned" end
    local sourceHandlers = self.actionHandlers[entry.sourceId or ""]
    local handler = sourceHandlers ~= nil and sourceHandlers[actionId] or nil
    if type(handler) ~= "function" then
        Logging.warning("[DerwenMobilePhone][API] No action handler source=%s action=%s", tostring(entry.sourceId), tostring(actionId))
        return false, "Option unavailable"
    end

    local context = {
        player = player,
        userKey = userKey,
        farmId = tonumber(player.farmId) or tonumber(entry.farmId) or 0,
        messageId = entry.id or 0,
        sourceId = entry.sourceId or "OTHER",
        actionId = actionId,
        side = side,
        label = label or actionId,
        token = entry.actionToken or "",
        entry = entry
    }
    local ok, accepted, responseText = pcall(handler, context)
    if not ok then
        Logging.error("[DerwenMobilePhone][API] Action handler failed source=%s action=%s error=%s", tostring(entry.sourceId), tostring(actionId), tostring(accepted))
        return false, "Option failed"
    end
    if accepted ~= true then
        return false, cleanText(responseText, "Option unavailable")
    end

    local resolvedText = cleanText(responseText, resultLabel ~= "" and resultLabel or label or "DONE")
    self:resolveActionMessages(userKey, entry, resolvedText)
    Logging.info("[DerwenMobilePhone][API] Action completed source=%s action=%s token=%s", tostring(entry.sourceId), tostring(actionId), tostring(entry.actionToken))
    return true, resolvedText
end

function DerwenMobilePhone:handleActionRequest(connection, messageId, side)
    if g_currentMission == nil or not g_currentMission:getIsServer() then return end
    local player = self:getPlayerForConnection(connection)
    local success, text = self:executeActionForPlayer(player, messageId, side)
    if not success and connection ~= nil and connection.sendEvent ~= nil and DerwenPhoneActionResultEvent ~= nil then
        connection:sendEvent(DerwenPhoneActionResultEvent.new(messageId, false, text))
    end
end

function DerwenMobilePhone:receiveActionResult(messageId, success, text)
    self.pendingActionMessageId = nil
    self.pendingActionSide = nil
    if not success and g_currentMission ~= nil and g_currentMission.hud ~= nil and g_currentMission.hud.showBlinkingWarning ~= nil then
        g_currentMission.hud:showBlinkingWarning(cleanText(text, "Phone option unavailable"), 3000)
    end
end

function DerwenMobilePhone:triggerCurrentAction(side)
    if not self.isOpen or self.screenMode ~= "messages" or self.pendingActionMessageId ~= nil then return false end
    local entry = self.messages[self.currentIndex]
    local actionId = self:getEntryAction(entry, side)
    if actionId == nil then return false end

    self.pendingActionMessageId = entry.id or 0
    self.pendingActionSide = side

    if g_server ~= nil then
        local success, text = self:executeActionForPlayer(g_localPlayer, entry.id or 0, side)
        if not success then self:receiveActionResult(entry.id or 0, false, text) end
        return success
    end

    if g_client ~= nil and g_client.getServerConnection ~= nil and DerwenPhoneActionRequestEvent ~= nil then
        local connection = g_client:getServerConnection()
        if connection ~= nil then
            connection:sendEvent(DerwenPhoneActionRequestEvent.new(entry.id or 0, side))
            return true
        end
    end

    self.pendingActionMessageId = nil
    self.pendingActionSide = nil
    return false
end

function DerwenMobilePhone:routeNotification(sourceId, title, message, options)
    if g_currentMission == nil then return false end
    options = options or {}
    sourceId = cleanText(sourceId, "OTHER")
    local sender = cleanText(options.sender, sourceId)
    title = cleanText(title, "Notification")
    message = cleanText(message, "")
    local category = cleanText(options.category, "general")

    if g_currentMission:getIsServer() then
        local ok = self:deliverServerNotification(sourceId, title, message, {
            sender = sender,
            farmId = options.farmId,
            userKey = options.userKey,
            dedupKey = options.dedupKey,
            category = category,
            silent = options.silent,
            localOnly = options.localOnly == true,
            actions = options.actions
        })
        return ok == true
    end

    if g_currentMission:getIsClient() then
        if g_client ~= nil and g_client.getServerConnection ~= nil and DerwenPhoneClientNotificationRequestEvent ~= nil then
            local connection = g_client:getServerConnection()
            if connection ~= nil then
                connection:sendEvent(DerwenPhoneClientNotificationRequestEvent.new(sourceId, sender, title, message, category, options.silent == true))
                return true
            end
        end
    end
    return false
end

function DerwenMobilePhone:loadServerMailboxes()
    self.serverMailboxes = {}
    self.legacyMessages = nil
    self.legacyNextId = 1

    local path = self:getSavePath()
    if path == nil or not fileExists(path) then return end
    local xml = XMLFile.load("derwenMobilePhone", path)
    if xml == nil then return end

    local formatVersion = xml:getInt("derwenMobilePhone#formatVersion", 1)
    if formatVersion >= 2 then
        xml:iterate("derwenMobilePhone.mailbox", function(_, key)
            local userKey = xml:getString(key .. "#userId", "")
            if userKey ~= nil and userKey ~= "" then
                local mailbox = {nextId = xml:getInt(key .. "#nextId", 1), messages = {}}
                xml:iterate(key .. ".message", function(_, messageKey)
                    table.insert(mailbox.messages, {
                        id = xml:getInt(messageKey .. "#id", 0),
                        sourceId = xml:getString(messageKey .. "#sourceId", "OTHER"),
                        sender = xml:getString(messageKey .. "#sender", "Farm"),
                        title = xml:getString(messageKey .. "#title", "Notification"),
                        message = xml:getString(messageKey .. "#message", ""),
                        category = xml:getString(messageKey .. "#category", "general"),
                        farmId = xml:getInt(messageKey .. "#farmId", 0),
                        createdDay = xml:getInt(messageKey .. "#createdDay", 0),
                        read = xml:getBool(messageKey .. "#read", false),
                        actionToken = xml:getString(messageKey .. "#actionToken", ""),
                        actionScope = xml:getString(messageKey .. "#actionScope", "player"),
                        integrationKey = xml:getString(messageKey .. "#integrationKey", ""),
                        actionLeftId = xml:getString(messageKey .. "#actionLeftId", ""),
                        actionLeftLabel = xml:getString(messageKey .. "#actionLeftLabel", ""),
                        actionLeftResult = xml:getString(messageKey .. "#actionLeftResult", ""),
                        actionRightId = xml:getString(messageKey .. "#actionRightId", ""),
                        actionRightLabel = xml:getString(messageKey .. "#actionRightLabel", ""),
                        actionRightResult = xml:getString(messageKey .. "#actionRightResult", ""),
                        actionResolved = xml:getBool(messageKey .. "#actionResolved", false),
                        actionResult = xml:getString(messageKey .. "#actionResult", "")
                    })
                end)
                table.sort(mailbox.messages, function(a, b) return (a.id or 0) < (b.id or 0) end)
                local highestId = 0
                for _, entry in ipairs(mailbox.messages) do highestId = math.max(highestId, entry.id or 0) end
                mailbox.nextId = math.max(mailbox.nextId or 1, highestId + 1)
                self.serverMailboxes[userKey] = mailbox
            end
        end)
    else
        -- Migrate the v0.1.0.12-and-earlier single mailbox to the local host/SP
        -- user once g_localPlayer exists. Dedicated-server legacy mail was never
        -- a usable remote-player inbox, so it is deliberately not assigned blindly.
        self.legacyMessages = {}
        self.legacyNextId = xml:getInt("derwenMobilePhone#nextId", 1)
        xml:iterate("derwenMobilePhone.message", function(_, key)
            table.insert(self.legacyMessages, {
                id = xml:getInt(key .. "#id", 0),
                sourceId = xml:getString(key .. "#sourceId", "OTHER"),
                sender = xml:getString(key .. "#sender", "Farm"),
                title = xml:getString(key .. "#title", "Notification"),
                message = xml:getString(key .. "#message", ""),
                category = xml:getString(key .. "#category", "general"),
                farmId = xml:getInt(key .. "#farmId", 0),
                createdDay = xml:getInt(key .. "#createdDay", 0),
                read = xml:getBool(key .. "#read", false)
            })
        end)
        table.sort(self.legacyMessages, function(a, b) return (a.id or 0) < (b.id or 0) end)
    end
    xml:delete()
end

function DerwenMobilePhone:saveServerMailboxes()
    if g_currentMission == nil or not g_currentMission:getIsServer() then return end
    local path = self:getSavePath()
    if path == nil then return end

    local xml = XMLFile.create("derwenMobilePhone", path, "derwenMobilePhone")
    if xml == nil then return end
    xml:setInt("derwenMobilePhone#formatVersion", 2)

    local userKeys = {}
    for userKey in pairs(self.serverMailboxes) do table.insert(userKeys, userKey) end
    table.sort(userKeys)

    for mailboxIndex, userKey in ipairs(userKeys) do
        local mailbox = self.serverMailboxes[userKey]
        local key = string.format("derwenMobilePhone.mailbox(%d)", mailboxIndex - 1)
        xml:setString(key .. "#userId", userKey)
        xml:setInt(key .. "#nextId", mailbox.nextId or 1)
        for i, entry in ipairs(mailbox.messages or {}) do
            local messageKey = string.format("%s.message(%d)", key, i - 1)
            xml:setInt(messageKey .. "#id", entry.id or 0)
            xml:setString(messageKey .. "#sourceId", entry.sourceId or "OTHER")
            xml:setString(messageKey .. "#sender", entry.sender or "Farm")
            xml:setString(messageKey .. "#title", entry.title or "Notification")
            xml:setString(messageKey .. "#message", entry.message or "")
            xml:setString(messageKey .. "#category", entry.category or "general")
            xml:setInt(messageKey .. "#farmId", entry.farmId or 0)
            xml:setInt(messageKey .. "#createdDay", entry.createdDay or 0)
            xml:setBool(messageKey .. "#read", entry.read == true)
            xml:setString(messageKey .. "#actionToken", entry.actionToken or "")
            xml:setString(messageKey .. "#actionScope", entry.actionScope or "player")
            xml:setString(messageKey .. "#integrationKey", entry.integrationKey or "")
            xml:setString(messageKey .. "#actionLeftId", entry.actionLeftId or "")
            xml:setString(messageKey .. "#actionLeftLabel", entry.actionLeftLabel or "")
            xml:setString(messageKey .. "#actionLeftResult", entry.actionLeftResult or "")
            xml:setString(messageKey .. "#actionRightId", entry.actionRightId or "")
            xml:setString(messageKey .. "#actionRightLabel", entry.actionRightLabel or "")
            xml:setString(messageKey .. "#actionRightResult", entry.actionRightResult or "")
            xml:setBool(messageKey .. "#actionResolved", entry.actionResolved == true)
            xml:setString(messageKey .. "#actionResult", entry.actionResult or "")
        end
    end

    xml:save()
    xml:delete()
end

-- Backwards-compatible method names used only by this mod's historical hooks.
function DerwenMobilePhone:loadMessages()
    if g_currentMission ~= nil and g_currentMission:getIsServer() then
        self:loadServerMailboxes()
    end
end

function DerwenMobilePhone:saveMessages()
    if g_currentMission ~= nil and g_currentMission:getIsServer() then
        self:saveServerMailboxes()
    end
end

function DerwenMobilePhone:consoleCommandTest(sender, title, message)
    sender = sender ~= nil and sender ~= "" and sender or "RFF"
    title = title ~= nil and title ~= "" and title or "Application Update"
    message = message ~= nil and message ~= "" and message or "Your finance application has progressed to underwriting."
    self:pushNotification("TEST", title, message, {sender = sender})
    return "Derwen Mobile Phone test message added"
end

function DerwenMobilePhone:consoleCommandActionTest()
    if g_currentMission == nil or not g_currentMission:getIsServer() then
        return "Action test must be run on the host/server"
    end
    local farmId = self:getLocalFarmId()
    local ok = self:sendNotification(
        "Primary Farm Bank",
        "Decision Test",
        "This test message has two phone soft-key decisions. Choose accept or decline.",
        {
            sourceId = "DMP_TEST",
            category = "test",
            farmId = farmId,
            actions = {
                token = string.format("test:%d", g_time or 0),
                scope = "player",
                left = {id="accept", label="ACCEPT", resultLabel="ACCEPTED"},
                right = {id="decline", label="DECLINE", resultLabel="DECLINED"}
            }
        }
    )
    return ok and "Derwen Mobile Phone actionable test message added" or "Could not add actionable test message"
end

function DerwenMobilePhone:consoleCommandClear()
    self:clearMessages()
    return "Derwen Mobile Phone messages cleared"
end

function DerwenMobilePhone:consoleCommandOpen()
    self:setOpen(true)
    return "Derwen Mobile Phone opened"
end

function DerwenMobilePhone:consoleCommandClose()
    self:setOpen(false)
    return "Derwen Mobile Phone closed"
end

function DerwenMobilePhone:consoleCommandStatus()
    local context = "unknown"
    if g_inputBinding ~= nil and g_inputBinding.getContextName ~= nil then
        context = tostring(g_inputBinding:getContextName())
    end

    local eventCount = 0
    for _, events in pairs(self.actionEvents) do
        if type(events) == "table" then
            for _, eventId in pairs(events) do
                if eventId ~= nil then eventCount = eventCount + 1 end
            end
        end
    end

    return string.format(
        "Derwen Mobile Phone v%s open=%s screen=%s messages=%d unread=%d actionsRegistered=%s events=%d context=%s boundContext=%s overlay=%s mouse=%s adsBridge=%s seasonalWoolBridge=%s farmlandMarketBridge=%s redTapeBridge=%s mpSync=%s serverMailboxes=%d",
        DerwenMobilePhone.VERSION,
        tostring(self.isOpen),
        tostring(self.screenMode),
        #self.messages,
        self:getUnreadCount(),
        tostring(self.actionsRegistered),
        eventCount,
        context,
        tostring(self.activeActionContext),
        tostring(self.frameOverlay ~= nil),
        tostring(self.mouseEnabled),
        tostring(self.adsBridgeInstalled),
        tostring(self.seasonalWoolBridgeInstalled),
        tostring(self.farmlandMarketBridgeInstalled),
        tostring(self.redTapeBridgeInstalled),
        tostring(self.networkSyncReady),
        (function() local n=0 for _ in pairs(self.serverMailboxes or {}) do n=n+1 end return n end)()
    )
end

local function fitTextToWidth(text, textSize, maxWidth)
    local value = tostring(text or "")
    if value == "" or getTextWidth == nil or maxWidth == nil then
        return value
    end

    if getTextWidth(textSize, value) <= maxWidth then
        return value
    end

    local suffix = "..."
    local suffixWidth = getTextWidth(textSize, suffix)
    local candidate = value
    while #candidate > 1 and getTextWidth(textSize, candidate) + suffixWidth > maxWidth do
        candidate = candidate:sub(1, -2)
    end
    return candidate .. suffix
end

local function wrapTextToWidth(text, textSize, maxWidth, maxLines)
    local words = {}
    for word in tostring(text or ""):gmatch("%S+") do
        table.insert(words, word)
    end

    if #words == 0 then
        return {}
    end

    -- Fallback for environments where the render-width helper is unavailable.
    if getTextWidth == nil or maxWidth == nil then
        local lines = {}
        local current = ""
        local maxChars = 30
        for _, word in ipairs(words) do
            if current == "" then
                current = word
            elseif #current + #word + 1 <= maxChars then
                current = current .. " " .. word
            else
                table.insert(lines, current)
                current = word
                if #lines >= maxLines then break end
            end
        end
        if #lines < maxLines and current ~= "" then
            table.insert(lines, current)
        end
        return lines
    end

    local lines = {}
    local current = ""
    local wordIndex = 1

    while wordIndex <= #words and #lines < maxLines do
        local word = words[wordIndex]
        local candidate = current == "" and word or (current .. " " .. word)

        if getTextWidth(textSize, candidate) <= maxWidth then
            current = candidate
            wordIndex = wordIndex + 1
        else
            if current == "" then
                -- Very long unbroken tokens (IDs, model names etc.) still stay
                -- inside the LCD rather than rendering through the bezel.
                current = fitTextToWidth(word, textSize, maxWidth)
                wordIndex = wordIndex + 1
            end
            table.insert(lines, current)
            current = ""
        end
    end

    if #lines < maxLines and current ~= "" then
        table.insert(lines, current)
    elseif #lines == maxLines and wordIndex <= #words then
        local last = lines[#lines] or ""
        local suffix = "..."
        while #last > 1 and getTextWidth(textSize, last .. suffix) > maxWidth do
            last = last:sub(1, -2)
        end
        lines[#lines] = last .. suffix
    end

    return lines
end

function DerwenMobilePhone:getHomeClockText()
    local environment = g_currentMission ~= nil and g_currentMission.environment or nil
    local dayTime = environment ~= nil and tonumber(environment.dayTime) or 0
    local totalMinutes = math.floor(math.max(0, dayTime) / 60000)
    local hours = math.floor(totalMinutes / 60) % 24
    local minutes = totalMinutes % 60
    return string.format("%02d:%02d", hours, minutes)
end

function DerwenMobilePhone:getHomeDayText()
    local environment = g_currentMission ~= nil and g_currentMission.environment or nil
    local day = environment ~= nil and tonumber(environment.currentDay) or 0
    return string.format("DAY %d", day)
end

function DerwenMobilePhone:renderPhone()
    if self.frameOverlay == nil then self:createOverlay() end
    if self.frameOverlay == nil then return end

    local phoneX, phoneY, phoneW, phoneH = self:getPhoneLayout()

    local function lx(px) return phoneX + (px / 512) * phoneW end
    local function ly(pyTop) return phoneY + phoneH - (pyTop / 1024) * phoneH end
    local function font(px) local _, h = getNormalizedScreenValues(0, px); return h end

    -- The photoreal handset keeps a lightly translucent LCD glass texture.
    -- A fully opaque illuminated layer sits beneath it, so the game world never
    -- bleeds through while the generated glass/reflections remain visible.
    local screenX = lx(140)
    local screenTop = ly(325)
    local screenBottom = ly(535)
    local screenW = (232 / 512) * phoneW
    local screenH = screenTop - screenBottom
    local screenY = screenBottom

    local wake = clamp((self.screenWakeMs or 0) / 260, 0, 1)
    local sr = 0.28 + 0.30 * wake
    local sg = 0.40 + 0.35 * wake
    local sb = 0.24 + 0.22 * wake

    if self.screenGlowOverlay ~= nil then
        local padX = (7 / 512) * phoneW
        local padY = (7 / 1024) * phoneH
        self.screenGlowOverlay:setPosition(screenX - padX, screenY - padY)
        self.screenGlowOverlay:setDimension(screenW + padX * 2, screenH + padY * 2)
        self.screenGlowOverlay:setColor(0.50, 0.86, 0.42, 0.18 + 0.18 * wake)
        self.screenGlowOverlay:render()
    end

    if self.screenOverlay ~= nil then
        self.screenOverlay:setPosition(screenX, screenY)
        self.screenOverlay:setDimension(screenW, screenH)
        self.screenOverlay:setColor(sr, sg, sb, 1)
        self.screenOverlay:render()
    end

    self.frameOverlay:setPosition(phoneX, phoneY)
    self.frameOverlay:setDimension(phoneW, phoneH)
    self.frameOverlay:setColor(1, 1, 1, 1)
    self.frameOverlay:render()

    -- Compact monochrome LCD. Opening the handset always lands on a standby
    -- home screen; unread messages are only marked read after entering Messages.
    setTextColor(0.025, 0.060, 0.025, 1)

    local count = #self.messages
    local unread = self:getUnreadCount()

    if self.screenMode == "incoming" and self.incomingCall then
        local entry=self:getAdvisorForCall(self.incomingCall.row.advisor)
        setTextAlignment(RenderText.ALIGN_CENTER)
        renderText(lx(256),ly(365),font(10),'INCOMING CALL')
        self:drawContactPortrait(entry,lx(151),ly(497),lx(207)-lx(151),ly(386)-ly(497))
        setTextAlignment(RenderText.ALIGN_LEFT)
        renderText(lx(217),ly(418),font(9),fitTextToWidth(entry.name,font(9),lx(362)-lx(217)))
        setTextAlignment(RenderText.ALIGN_CENTER)
        renderText(lx(256),ly(522),font(8),'GREEN: ANSWER / RED: DECLINE')
    elseif self.screenMode == "home" then
        setTextAlignment(RenderText.ALIGN_LEFT)
        renderText(lx(154), ly(350), font(8.2), "||||")
        setTextAlignment(RenderText.ALIGN_RIGHT)
        renderText(lx(358), ly(350), font(8.2), "BAT")

        setTextAlignment(RenderText.ALIGN_CENTER)
        renderText(lx(256), ly(381), font(11.0), "DERWEN")
        renderText(lx(256), ly(420), font(21.0), self:getHomeClockText())
        renderText(lx(256), ly(446), font(8.8), self:getHomeDayText())

        if unread > 0 then
            -- Retro text-art envelope: reliable in the GIANTS font while still
            -- reading clearly as a message icon on the monochrome LCD.
            renderText(lx(256), ly(472), font(9.0), "[ \\ / ]")
            renderText(lx(256), ly(483), font(9.0), "[  V  ]")
            local unreadLabel = unread == 1 and "1 NEW MESSAGE" or string.format("%d NEW MESSAGES", unread)
            renderText(lx(256), ly(503), font(9.2), unreadLabel)
        else
            renderText(lx(256), ly(488), font(8.8), "NO NEW MESSAGES")
        end

        renderText(lx(256), ly(522), font(8.0), "LEFT: CALLS ("..self:getMissedCallsCount().." MISSED)")
    elseif self.screenMode == "contacts" then
        local contacts = self:getContacts()
        local selected = contacts[self.contactIndex]
        setTextAlignment(RenderText.ALIGN_CENTER)
        renderText(lx(256), ly(365), font(10), "CONTACTS")
        local portrait=self:drawContactPortrait(selected,lx(151),ly(497),lx(207)-lx(151),ly(386)-ly(497))
        if portrait then
            setTextAlignment(RenderText.ALIGN_LEFT)
            renderText(lx(217),ly(411),font(9.0),fitTextToWidth(selected.name,font(9.0),lx(362)-lx(217)))
            local roleLines=wrapTextToWidth(selected.role,font(7.5),lx(362)-lx(217),3)
            for i,line in ipairs(roleLines) do renderText(lx(217),ly(438+(i-1)*15),font(7.5),line) end
            setTextAlignment(RenderText.ALIGN_CENTER)
        else
            renderText(lx(256), ly(410), font(10), fitTextToWidth(selected ~= nil and selected.name or "NO CONTACTS", font(10), screenW * 0.90))
            renderText(lx(256), ly(445), font(8.8), fitTextToWidth(selected ~= nil and selected.role or "Advisors appear here", font(8.8), screenW * 0.90))
        end
        renderText(lx(256), ly(485), font(8.8), self.contactStatus or (selected ~= nil and string.format("< %d / %d >", self.contactIndex, #contacts) or ""))
        renderText(lx(256), ly(522), font(8), self.pendingCall ~= nil and "RED: CANCEL CALL" or "ENTER: CALL / RED: BACK")
    elseif self.screenMode == "settings" then
        setTextAlignment(RenderText.ALIGN_CENTER)
        renderText(lx(256), ly(365), font(10.0), "SETTINGS")
        local choice=self.phoneSetting or 1
        local labels={'MESSAGE TEXT SIZE','RINGTONE','RING VOLUME'}
        local values={DerwenMobilePhone.TEXT_SIZES[self.textSizeIndex].label,DerwenMobilePhone.CALL_TONES[self.ringtoneIndex or 1],tostring(self.callVolume or 100)..'%'}
        renderText(lx(256),ly(404),font(9),labels[choice])
        renderText(lx(256),ly(440),font(11),'< '..values[choice]..' >')
        renderText(lx(256),ly(478),font(8),'UP/DOWN: SETTING')
        renderText(lx(256),ly(497),font(8),'LEFT/RIGHT: CHANGE / PREVIEW')
        renderText(lx(256),ly(522),font(8),'RED: HOME')
    else
        setTextAlignment(RenderText.ALIGN_LEFT)
        renderText(lx(154), ly(350), font(9.0), "MESSAGES")

        if count == 0 then
            setTextAlignment(RenderText.ALIGN_CENTER)
            renderText(lx(256), ly(417), font(13), "NO MESSAGES")
            renderText(lx(256), ly(448), font(9.5), "Inbox empty")
            renderText(lx(256), ly(514), font(8.3), "RED: HOME")
        else
            self.currentIndex = clamp(self.currentIndex, 1, count)
            local entry = self.messages[self.currentIndex]

            -- Use nearly the full physical LCD width. Text is measured using
            -- GIANTS' actual rendered width rather than an arbitrary character
            -- count, so proportional glyphs make efficient use of the display.
            local textLeft = lx(150)
            local textRight = lx(362)
            local textWidth = textRight - textLeft

            setTextAlignment(RenderText.ALIGN_RIGHT)
            renderText(textRight, ly(350), font(8.2), string.format("%d/%d", self.currentIndex, count))

            setTextAlignment(RenderText.ALIGN_LEFT)
            local senderSize = font(8.6)
            local sender = string.upper(entry.sender or entry.sourceId or "FARM")
            sender = fitTextToWidth(sender, senderSize, textWidth)
            renderText(textLeft, ly(378), senderSize, sender)

            local titleSize = font(10.0)
            local title = fitTextToWidth(entry.title or "Notification", titleSize, textWidth)
            renderText(textLeft, ly(402), titleSize, title)

            local hasLeftAction = entry.actionResolved ~= true and entry.actionLeftId ~= nil and entry.actionLeftId ~= ""
            local hasRightAction = entry.actionResolved ~= true and entry.actionRightId ~= nil and entry.actionRightId ~= ""
            local hasActions = hasLeftAction or hasRightAction
            local showResult = entry.actionResolved == true and entry.actionResult ~= nil and entry.actionResult ~= ""

            local textSize = DerwenMobilePhone.TEXT_SIZES[self.textSizeIndex]
            local bodySize = font(textSize.size)
            local visibleLineCount = (hasActions or showResult) and textSize.actionLines or textSize.plainLines
            local allLines = wrapTextToWidth(entry.message or "", bodySize, textWidth, 1000)
            local scrollKey = tostring(entry.id or self.currentIndex)
            local maxScroll = math.max(0, #allLines - visibleLineCount)
            local scrollOffset = clamp(self.messageScrollOffsets[scrollKey] or 0, 0, maxScroll)
            self.messageScrollOffsets[scrollKey] = scrollOffset
            self.currentMessageMaxScroll = maxScroll

            local lines = {}
            for lineIndex = scrollOffset + 1, math.min(#allLines, scrollOffset + visibleLineCount) do
                table.insert(lines, allLines[lineIndex])
            end
            local y = 427
            for _, line in ipairs(lines) do
                renderText(textLeft, ly(y), bodySize, line)
                y = y + textSize.lineHeight
            end

            -- Small LCD-edge cues appear only when another wrapped line exists.
            -- ASCII glyphs keep this dependable across the GIANTS font set.
            setTextAlignment(RenderText.ALIGN_RIGHT)
            if scrollOffset > 0 then
                renderText(textRight, ly(425), font(7.0), "^")
            end
            if scrollOffset < maxScroll then
                local indicatorY = (hasActions or showResult) and 482 or 499
                renderText(textRight, ly(indicatorY), font(7.0), "v")
            end

            setTextAlignment(RenderText.ALIGN_CENTER)
            if hasActions or showResult then
                renderText(lx(256), ly(497), font(7.5), string.format("DAY %d", entry.createdDay or 0))
                if self.pendingActionMessageId == (entry.id or 0) then
                    renderText(lx(256), ly(519), font(8.0), "PLEASE WAIT")
                elseif showResult then
                    renderText(lx(256), ly(519), font(8.3), fitTextToWidth(entry.actionResult, font(8.3), textWidth))
                else
                    if hasLeftAction then
                        setTextAlignment(RenderText.ALIGN_LEFT)
                        renderText(textLeft, ly(519), font(8.0), fitTextToWidth(entry.actionLeftLabel or "OPTION", font(8.0), textWidth * 0.46))
                    end
                    if hasRightAction then
                        setTextAlignment(RenderText.ALIGN_RIGHT)
                        renderText(textRight, ly(519), font(8.0), fitTextToWidth(entry.actionRightLabel or "OPTION", font(8.0), textWidth * 0.46))
                    end
                end
            else
                renderText(lx(256), ly(516), font(8.0), string.format("DAY %d", entry.createdDay or 0))
            end
        end
    end

    -- Hover feedback is intentionally minimal: only the cursor changes the player's
    -- focus; the actual handset buttons remain visually believable rather than
    -- receiving large HUD labels.
    setTextColor(1, 1, 1, 1)
    setTextAlignment(RenderText.ALIGN_LEFT)
end

local dmp = DerwenMobilePhone.new()
addModEventListener(dmp)

FSCareerMissionInfo.saveToXMLFile = Utils.appendedFunction(FSCareerMissionInfo.saveToXMLFile, function()
    if dmp ~= nil and dmp.loaded then
        dmp:saveMessages()
    end
end)
