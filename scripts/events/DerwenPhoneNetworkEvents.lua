-- Derwen Mobile Phone multiplayer transport.
-- The phone owns presentation/inbox transport only; sending mods remain authoritative
-- for the simulation events that cause notifications.

local function writePhoneEntry(streamId, entry)
    streamWriteInt32(streamId, entry.id or 0)
    streamWriteString(streamId, entry.sourceId or "OTHER")
    streamWriteString(streamId, entry.sender or "Farm")
    streamWriteString(streamId, entry.title or "Notification")
    streamWriteString(streamId, entry.message or "")
    streamWriteString(streamId, entry.category or "general")
    streamWriteInt32(streamId, entry.farmId or 0)
    streamWriteInt32(streamId, entry.createdDay or 0)
    streamWriteBool(streamId, entry.read == true)
    streamWriteString(streamId, entry.actionToken or "")
    streamWriteString(streamId, entry.actionScope or "player")
    streamWriteString(streamId, entry.actionLeftId or "")
    streamWriteString(streamId, entry.actionLeftLabel or "")
    streamWriteString(streamId, entry.actionLeftResult or "")
    streamWriteString(streamId, entry.actionRightId or "")
    streamWriteString(streamId, entry.actionRightLabel or "")
    streamWriteString(streamId, entry.actionRightResult or "")
    streamWriteBool(streamId, entry.actionResolved == true)
    streamWriteString(streamId, entry.actionResult or "")
end

local function readPhoneEntry(streamId)
    return {
        id = streamReadInt32(streamId),
        sourceId = streamReadString(streamId),
        sender = streamReadString(streamId),
        title = streamReadString(streamId),
        message = streamReadString(streamId),
        category = streamReadString(streamId),
        farmId = streamReadInt32(streamId),
        createdDay = streamReadInt32(streamId),
        read = streamReadBool(streamId),
        actionToken = streamReadString(streamId),
        actionScope = streamReadString(streamId),
        actionLeftId = streamReadString(streamId),
        actionLeftLabel = streamReadString(streamId),
        actionLeftResult = streamReadString(streamId),
        actionRightId = streamReadString(streamId),
        actionRightLabel = streamReadString(streamId),
        actionRightResult = streamReadString(streamId),
        actionResolved = streamReadBool(streamId),
        actionResult = streamReadString(streamId)
    }
end

-- Server -> one client: one canonical mailbox entry.
DerwenPhoneNotificationEvent = {}
local DerwenPhoneNotificationEvent_mt = Class(DerwenPhoneNotificationEvent, Event)
InitEventClass(DerwenPhoneNotificationEvent, "DerwenPhoneNotificationEvent")

function DerwenPhoneNotificationEvent.emptyNew()
    return Event.new(DerwenPhoneNotificationEvent_mt)
end

function DerwenPhoneNotificationEvent.new(entry, alert)
    local self = DerwenPhoneNotificationEvent.emptyNew()
    self.entry = entry or {}
    self.alert = alert ~= false
    return self
end

function DerwenPhoneNotificationEvent:writeStream(streamId, connection)
    writePhoneEntry(streamId, self.entry)
    streamWriteBool(streamId, self.alert == true)
end

function DerwenPhoneNotificationEvent:readStream(streamId, connection)
    self.entry = readPhoneEntry(streamId)
    self.alert = streamReadBool(streamId)
    self:run(connection)
end

function DerwenPhoneNotificationEvent:run(connection)
    if connection == nil or not connection:getIsServer() then
        return
    end
    local phone = g_currentMission ~= nil and g_currentMission.derwenPhone or nil
    if phone ~= nil and phone.receiveNetworkNotification ~= nil then
        phone:receiveNetworkNotification(self.entry, self.alert)
    end
end

-- Client -> server: request that a locally generated notification be persisted
-- for the requesting player's mailbox. The server derives recipient identity and
-- farm from the connection; the client cannot nominate another user/farm.
DerwenPhoneClientNotificationRequestEvent = {}
local DerwenPhoneClientNotificationRequestEvent_mt = Class(DerwenPhoneClientNotificationRequestEvent, Event)
InitEventClass(DerwenPhoneClientNotificationRequestEvent, "DerwenPhoneClientNotificationRequestEvent")

function DerwenPhoneClientNotificationRequestEvent.emptyNew()
    return Event.new(DerwenPhoneClientNotificationRequestEvent_mt)
end

function DerwenPhoneClientNotificationRequestEvent.new(sourceId, sender, title, message, category, silent)
    local self = DerwenPhoneClientNotificationRequestEvent.emptyNew()
    self.sourceId = sourceId or "OTHER"
    self.sender = sender or self.sourceId
    self.title = title or "Notification"
    self.message = message or ""
    self.category = category or "general"
    self.silent = silent == true
    return self
end

function DerwenPhoneClientNotificationRequestEvent:writeStream(streamId, connection)
    streamWriteString(streamId, self.sourceId)
    streamWriteString(streamId, self.sender)
    streamWriteString(streamId, self.title)
    streamWriteString(streamId, self.message)
    streamWriteString(streamId, self.category)
    streamWriteBool(streamId, self.silent)
end

function DerwenPhoneClientNotificationRequestEvent:readStream(streamId, connection)
    self.sourceId = streamReadString(streamId)
    self.sender = streamReadString(streamId)
    self.title = streamReadString(streamId)
    self.message = streamReadString(streamId)
    self.category = streamReadString(streamId)
    self.silent = streamReadBool(streamId)
    self:run(connection)
end

function DerwenPhoneClientNotificationRequestEvent:run(connection)
    if connection == nil or connection:getIsServer() or g_server == nil then
        return
    end
    local phone = g_currentMission ~= nil and g_currentMission.derwenPhone or nil
    if phone ~= nil and phone.handleClientNotificationRequest ~= nil then
        phone:handleClientNotificationRequest(connection, self.sourceId, self.sender, self.title, self.message, self.category, self.silent)
    end
end

-- Client -> server: request the caller's persisted mailbox after the local player
-- has finished initialising. This is intentionally explicit rather than relying on
-- mod load order during FSBaseMission.sendInitialClientState.
DerwenPhoneInboxSyncRequestEvent = {}
local DerwenPhoneInboxSyncRequestEvent_mt = Class(DerwenPhoneInboxSyncRequestEvent, Event)
InitEventClass(DerwenPhoneInboxSyncRequestEvent, "DerwenPhoneInboxSyncRequestEvent")

function DerwenPhoneInboxSyncRequestEvent.emptyNew()
    return Event.new(DerwenPhoneInboxSyncRequestEvent_mt)
end

function DerwenPhoneInboxSyncRequestEvent.new()
    return DerwenPhoneInboxSyncRequestEvent.emptyNew()
end

function DerwenPhoneInboxSyncRequestEvent:writeStream(streamId, connection)
end

function DerwenPhoneInboxSyncRequestEvent:readStream(streamId, connection)
    self:run(connection)
end

function DerwenPhoneInboxSyncRequestEvent:run(connection)
    if connection == nil or connection:getIsServer() or g_server == nil then
        return
    end
    local phone = g_currentMission ~= nil and g_currentMission.derwenPhone or nil
    if phone ~= nil and phone.handleInboxSyncRequest ~= nil then
        phone:handleInboxSyncRequest(connection)
    end
end

-- Server -> one client: complete mailbox snapshot (join/rejoin sync).
DerwenPhoneInboxSyncEvent = {}
local DerwenPhoneInboxSyncEvent_mt = Class(DerwenPhoneInboxSyncEvent, Event)
InitEventClass(DerwenPhoneInboxSyncEvent, "DerwenPhoneInboxSyncEvent")

function DerwenPhoneInboxSyncEvent.emptyNew()
    return Event.new(DerwenPhoneInboxSyncEvent_mt)
end

function DerwenPhoneInboxSyncEvent.new(messages)
    local self = DerwenPhoneInboxSyncEvent.emptyNew()
    self.messages = messages or {}
    return self
end

function DerwenPhoneInboxSyncEvent:writeStream(streamId, connection)
    local count = math.min(#self.messages, 100)
    streamWriteInt32(streamId, count)
    for i = 1, count do
        writePhoneEntry(streamId, self.messages[i])
    end
end

function DerwenPhoneInboxSyncEvent:readStream(streamId, connection)
    self.messages = {}
    local count = math.max(0, math.min(100, streamReadInt32(streamId)))
    for i = 1, count do
        table.insert(self.messages, readPhoneEntry(streamId))
    end
    self:run(connection)
end

function DerwenPhoneInboxSyncEvent:run(connection)
    if connection == nil or not connection:getIsServer() then
        return
    end
    local phone = g_currentMission ~= nil and g_currentMission.derwenPhone or nil
    if phone ~= nil and phone.applyMailboxSnapshot ~= nil then
        phone:applyMailboxSnapshot(self.messages)
    end
end

-- Client -> server: persist read/delete/clear state for only the caller's mailbox.
DerwenPhoneInboxStateEvent = {}
local DerwenPhoneInboxStateEvent_mt = Class(DerwenPhoneInboxStateEvent, Event)
InitEventClass(DerwenPhoneInboxStateEvent, "DerwenPhoneInboxStateEvent")

DerwenPhoneInboxStateEvent.OP_READ = 1
DerwenPhoneInboxStateEvent.OP_DELETE = 2
DerwenPhoneInboxStateEvent.OP_CLEAR = 3

function DerwenPhoneInboxStateEvent.emptyNew()
    return Event.new(DerwenPhoneInboxStateEvent_mt)
end

function DerwenPhoneInboxStateEvent.new(operation, messageId)
    local self = DerwenPhoneInboxStateEvent.emptyNew()
    self.operation = operation or 0
    self.messageId = messageId or 0
    return self
end

function DerwenPhoneInboxStateEvent:writeStream(streamId, connection)
    streamWriteInt32(streamId, self.operation)
    streamWriteInt32(streamId, self.messageId)
end

function DerwenPhoneInboxStateEvent:readStream(streamId, connection)
    self.operation = streamReadInt32(streamId)
    self.messageId = streamReadInt32(streamId)
    self:run(connection)
end

function DerwenPhoneInboxStateEvent:run(connection)
    if connection == nil or connection:getIsServer() or g_server == nil then
        return
    end
    local phone = g_currentMission ~= nil and g_currentMission.derwenPhone or nil
    if phone ~= nil and phone.handleInboxStateRequest ~= nil then
        phone:handleInboxStateRequest(connection, self.operation, self.messageId)
    end
end

-- Client -> server: select one of the two soft-key actions attached to a persisted
-- message. The server derives the mailbox from the connection, validates the message,
-- and invokes only a handler registered by the authoritative sending mod.
DerwenPhoneActionRequestEvent = {}
local DerwenPhoneActionRequestEvent_mt = Class(DerwenPhoneActionRequestEvent, Event)
InitEventClass(DerwenPhoneActionRequestEvent, "DerwenPhoneActionRequestEvent")

function DerwenPhoneActionRequestEvent.emptyNew()
    return Event.new(DerwenPhoneActionRequestEvent_mt)
end

function DerwenPhoneActionRequestEvent.new(messageId, side)
    local self = DerwenPhoneActionRequestEvent.emptyNew()
    self.messageId = messageId or 0
    self.side = side == "right" and "right" or "left"
    return self
end

function DerwenPhoneActionRequestEvent:writeStream(streamId, connection)
    streamWriteInt32(streamId, self.messageId)
    streamWriteString(streamId, self.side)
end

function DerwenPhoneActionRequestEvent:readStream(streamId, connection)
    self.messageId = streamReadInt32(streamId)
    self.side = streamReadString(streamId)
    self:run(connection)
end

function DerwenPhoneActionRequestEvent:run(connection)
    if connection == nil or connection:getIsServer() or g_server == nil then return end
    local phone = g_currentMission ~= nil and g_currentMission.derwenPhone or nil
    if phone ~= nil and phone.handleActionRequest ~= nil then
        phone:handleActionRequest(connection, self.messageId, self.side)
    end
end

-- Server -> requesting client: action failure/status. Successful actions are normally
-- reflected by sending the updated canonical mailbox entry through NotificationEvent.
DerwenPhoneActionResultEvent = {}
local DerwenPhoneActionResultEvent_mt = Class(DerwenPhoneActionResultEvent, Event)
InitEventClass(DerwenPhoneActionResultEvent, "DerwenPhoneActionResultEvent")

function DerwenPhoneActionResultEvent.emptyNew()
    return Event.new(DerwenPhoneActionResultEvent_mt)
end

function DerwenPhoneActionResultEvent.new(messageId, success, text)
    local self = DerwenPhoneActionResultEvent.emptyNew()
    self.messageId = messageId or 0
    self.success = success == true
    self.text = text or ""
    return self
end

function DerwenPhoneActionResultEvent:writeStream(streamId, connection)
    streamWriteInt32(streamId, self.messageId)
    streamWriteBool(streamId, self.success)
    streamWriteString(streamId, self.text)
end

function DerwenPhoneActionResultEvent:readStream(streamId, connection)
    self.messageId = streamReadInt32(streamId)
    self.success = streamReadBool(streamId)
    self.text = streamReadString(streamId)
    self:run(connection)
end

function DerwenPhoneActionResultEvent:run(connection)
    if connection == nil or not connection:getIsServer() then return end
    local phone = g_currentMission ~= nil and g_currentMission.derwenPhone or nil
    if phone ~= nil and phone.receiveActionResult ~= nil then
        phone:receiveActionResult(self.messageId, self.success, self.text)
    end
end

