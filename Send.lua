-- Mail: send many items. The client mails one item per letter, so the items
-- wait in a queue, by their item GUID, and go out one letter each. Functions
-- named here are the client's (FrameXML MailFrame.lua) unless a doc heading
-- of ClassicAPI's docs/api is given.
local _, M = ...

local SLOTS, PER_ROW = 21, 7
local ANSWER = 10 -- seconds a letter waits for the server's answer before the send stops
local queue = {} -- item GUIDs, in the order they were attached
local sending -- the letter going out: to, subject, body, money, cod, total, sent, waiting
-- The client takes one request at a time (Inbox.lua): the inbox waits while
-- letters go, and Send while the inbox works.
function M.Sending() return sending ~= nil end
-- A letter waits for its answer: the client drops any other request meanwhile.
function M.LetterOut() return sending ~= nil and sending.waiting ~= nil end
local events = CreateFrame("Frame")
local slots = {}

-- Every C_Item call takes the item's GUID as its location ("## `itemLocation`
-- argument shapes"), so a waiting item is asked about by GUID, with no location
-- table per call. It is there while it is in the bags or worn
-- ("### C_Item.IsItemGUIDInInventory(itemGUID)"); sold, it is not.
local function Have(guid) return C_Item.IsItemGUIDInInventory(guid) end

local function Find(guid)
    for i, queued in ipairs(queue) do if queued == guid then return i end end
end

-- Lists here grow with t[#t + 1] and shrink with this, never table.remove:
-- in Lua 5.0 table.remove counts with the stored size, which # ignores, and
-- once that size reaches 0 it removes nothing (KNOWN_PATTERNS KP-65).
local function Drop(i)
    for j = i, #queue do queue[j] = queue[j + 1] end
end

-- "### C_Item.LockItem(itemLocation)": a waiting item looks locked in every
-- bag addon. Only a look; a server update for the item clears it.
local function Lock()
    for _, guid in ipairs(queue) do
        if Have(guid) and not C_Item.IsLocked(guid) then C_Item.LockItem(guid) end
    end
end

local function Unlock(guid)
    if Have(guid) then C_Item.UnlockItem(guid) end
end

-- The client's one mail slot is hidden: Mail uses it only to send a letter,
-- and an item left in it (a letter that failed) goes back to its bag.
local ClientSlot = ClickSendMailItemButton
local function EmptyClientSlot()
    if not GetSendMailItem() then return end
    ClearCursor()
    ClientSlot()
    ClearCursor()
end

-- The slots and the letter -----------------------------------------------------

local letter = { StationeryBackgroundLeft, StationeryBackgroundRight, (select(3, SendMailScrollFrame:GetRegions())) }
local rows

-- One row of slots per seven items and one free slot, three rows at most; the
-- letter gives up the room. Laid out again only when the row count changes.
local function Layout()
    local wanted = math.min(3, math.floor(#queue / PER_ROW) + 1)
    if wanted == rows then return end
    rows = wanted
    for i, slot in ipairs(slots) do slot:SetShown(i <= rows * PER_ROW) end
    local height = 257 - rows * 41
    SendMailScrollFrame:SetHeight(height)
    SendMailScrollChildFrame:SetHeight(height)
    for i, texture in ipairs(letter) do
        texture:SetHeight(height)
        texture:SetTexCoord(0, i == 3 and 0.484375 or 1, 0, height / 256)
    end
    SendMailHorizontalBarLeft:ClearAllPoints()
    SendMailHorizontalBarLeft:SetPoint("BOTTOMLEFT", SendMailFrame, "BOTTOMLEFT", 15, 146 + rows * 41)
end

local function Draw()
    for i = #queue, 1, -1 do -- an item no longer in the bags (sold, mailed) drops off
        if not Have(queue[i]) then Drop(i) end
    end
    for i, slot in ipairs(slots) do
        local guid = queue[i]
        if guid then slot.icon:SetTexture(C_Item.GetItemIcon(guid)) end
        slot.icon:SetShown(guid ~= nil)
        local count = guid and C_Item.GetStackCount(guid) or 0
        if count > 1 then slot.count:SetFormattedText("%d", count) else slot.count:SetText("") end
    end
    Layout()
    SendMailFrame_Update()
end

-- While items wait: bag changes (an item gone, or a server update that
-- cleared a lock) and logging out or reloading (the client keeps a lock until
-- then). Not ITEM_LOCK_CHANGED: LockItem and UnlockItem fire it inside the
-- call, so relocking there undid Mail's own unlocks (seen in play 2026-11-17:
-- items could not be taken off or sent).
local WAITING = { "BAG_UPDATE_DELAYED", "PLAYER_LOGOUT" } -- vanillaforge-ignore: character-read-at-logout (it lets go of locks, saves nothing)
local function Listen()
    for _, event in ipairs(WAITING) do
        if #queue > 0 then events:RegisterEvent(event) else events:UnregisterEvent(event) end
    end
end

-- Attaching --------------------------------------------------------------------

-- Soulbound, conjured and quest items cannot be mailed: "### C_Item.IsBound(itemLocation)",
-- "### C_Item.GetItemData(itemLocation)" (isConjured, bindType 4 = quest).
-- The client's own slot is touched only when a letter goes out.
local function Mailable(guid)
    local data = C_Item.GetItemData(guid)
    return not C_Item.IsBound(guid) and not (data and (data.isConjured or data.bindType == 4))
end

local function Detach(guid)
    local i = Find(guid)
    if not i then return end
    Drop(i)
    Unlock(guid)
    Listen()
    Draw()
end

local function Attach(guid)
    if sending then return M.Print("Wait until the letters on their way have gone.") end
    if not (guid and Have(guid)) then return M.Print("That item cannot be attached.") end
    if Find(guid) then return end -- attached already
    if #queue == SLOTS then return M.Print("All " .. SLOTS .. " slots are full.") end
    if not Mailable(guid) then return M.Print(C_Item.GetItemLink(guid) .. " cannot be mailed.") end
    queue[#queue + 1] = guid
    Lock()
    Listen()
    Draw()
end

local spot = {} -- one bag location, filled for each look
local function GUIDAt(bag, slot)
    spot.bagID, spot.slotIndex = bag, slot
    return C_Item.GetItemGUID(spot)
end

-- The item on the cursor, when it came from a bag ("### C_Cursor.GetCursorItem()").
local function AttachCursor()
    local at = C_Cursor.GetCursorItem()
    local guid = at and at:IsBagAndSlot() and C_Item.GetItemGUID(at)
    ClearCursor()
    Attach(guid)
end

-- Anything else that drops an item in the client's slot at the mailbox (its own
-- bag click, FrameXML ContainerFrame.lua:616; another addon) hands it to Mail.
function ClickSendMailItemButton()
    if CursorHasItem() and MailFrame:IsVisible() then return AttachCursor() end
    ClientSlot()
end

-- A right-click on a bag item at the mailbox attaches it, or takes it off.
-- The client's own right-click (FrameXML ContainerFrame.lua:616) would swap it
-- into its one mail slot; the game's bags and the Bags addon both click through here.
local BagClick = ContainerFrameItemButton_OnClick
function ContainerFrameItemButton_OnClick(button, ignoreModifiers)
    if button ~= "RightButton" or not MailFrame:IsVisible() or IsModifierKeyDown() then -- "### IsModifierKeyDown()"
        return BagClick(button, ignoreModifiers)
    end
    local guid = GUIDAt(this:GetParent():GetID(), this:GetID()) -- vanillaforge-ignore: this-global (the stock click reads it)
    if Find(guid) then return Detach(guid) end
    if not SendMailFrame:IsVisible() then MailFrameTab_OnClick(2) end
    Attach(guid)
end

-- An item dropped on the letter is attached too, not put in the client's slot.
SendMailScrollChildFrame:SetScript("OnMouseUp", function()
    SendMailBodyEditBox:SetFocus()
    if CursorHasItem() then AttachCursor() end
end)

-- Right-click takes the item off. Left-click or a drop attaches what is on
-- the cursor, or takes the item off onto the cursor.
local function SlotClick(self, click)
    local guid = queue[self:GetID()]
    if click == "RightButton" then
        if guid then Detach(guid) end
    elseif CursorHasItem() then
        AttachCursor()
    elseif guid then
        Detach(guid)
        local at = C_Item.GetItemLocation(guid) -- "### C_Item.GetItemLocation(itemGUID)"
        if at and at.bagID then PickupContainerItem(at.bagID, at.slotIndex) end
    end
end

for i = 1, SLOTS do
    local slot = CreateFrame("Button", nil, SendMailFrame)
    slot:SetID(i)
    slot:SetWidth(37)
    slot:SetHeight(37)
    slot:SetPoint("BOTTOMLEFT", SendMailFrame, "BOTTOMLEFT", 24 + (i - 1) % PER_ROW * 42,
        150 + math.floor((i - 1) / PER_ROW) * 41)
    local back = slot:CreateTexture(nil, "BACKGROUND")
    back:SetTexture("Interface\\Buttons\\UI-Slot-Background")
    back:SetWidth(39)
    back:SetHeight(39)
    back:SetPoint("TOPLEFT", -1, 1)
    back:SetTexCoord(0, 0.640625, 0, 0.640625)
    slot.icon = slot:CreateTexture(nil, "BORDER")
    slot.icon:SetAllPoints(slot)
    slot.icon:Hide()
    slot.count = slot:CreateFontString(nil, "ARTWORK", "NumberFontNormal")
    slot.count:SetPoint("BOTTOMRIGHT", -5, 2)
    slot:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    slot:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    slot:RegisterForDrag("LeftButton")
    slot:SetScript("OnClick", SlotClick)
    slot:SetScript("OnDragStart", SlotClick)
    slot:SetScript("OnReceiveDrag", SlotClick)
    slot:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local at = queue[i] and C_Item.GetItemLocation(queue[i])
        if at and at.bagID then GameTooltip:SetBagItem(at.bagID, at.slotIndex) else GameTooltip:SetText(ATTACHMENT_TEXT, 1, 1, 1) end
    end)
    slot:SetScript("OnLeave", function() GameTooltip:Hide() end)
    slots[i] = slot
end
Layout()

-- The client's one slot stays, empty and out of reach: its button holds the
-- money boxes (FrameXML MailFrame.xml, SendMailPackageButton).
SendMailPackageButton:Disable()
SendMailPackageButton:SetScript("OnReceiveDrag", nil)
SendMailPackageButton:SetScript("OnDragStart", nil)
local slotBack = SendMailPackageButton:GetRegions()
slotBack:Hide()
SendMailPackageButtonCount:Hide()

-- The page while items wait: the postage of every letter, red when you can't
-- pay it (as the client colours one letter's), and C.O.D. allowed. The client
-- writes the postage once, at load (MailFrame.xml:764): Mail writes it when it
-- changes, and one letter's again once no item waits.
local Update, postage = SendMailFrame_Update, nil
local function CODText()
    if SendMailCODButton:GetChecked() and #queue > 1 then SendMailMoneyText:SetText("C.O.D. each mail:") end
end
function SendMailFrame_Update()
    local price = GetSendMailPrice() * math.max(1, #queue)
    if price ~= postage then postage = price; MoneyFrame_Update("SendMailCostMoneyFrame", price) end
    if #queue == 0 and not sending then return Update() end
    local colour = price > GetMoney() and RED_FONT_COLOR or HIGHLIGHT_FONT_COLOR
    SetMoneyFrameColor("SendMailCostMoneyFrame", colour.r, colour.g, colour.b)
    SendMailCODButton:Enable()
    SendMailCODButtonText:SetTextColor(NORMAL_FONT_COLOR.r, NORMAL_FONT_COLOR.g, NORMAL_FONT_COLOR.b)
    CODText()
    SendMailFrame_CanSend()
end
-- The client's click sets the label and the two boxes only (MailFrame.lua:610).
hooksecurefunc("SendMailRadioButton_OnClick", function()
    if #queue > 0 then CODText(); SendMailFrame_CanSend() end
end)

-- Send needs a name, a subject or an item, and the money for all of it.
hooksecurefunc("SendMailFrame_CanSend", function()
    local money = MoneyInputFrame_GetCopper(SendMailMoney)
    local cod = SendMailCODButton:GetChecked()
    local cost = GetSendMailPrice() * math.max(1, #queue) + (cod and 0 or money)
    local ok = not sending and not M.Running() and SendMailNameEditBox:GetText() ~= ""
        and (SendMailSubjectEditBox:GetText() ~= "" or #queue > 0)
        and not (cod and money > MAX_COD_AMOUNT * COPPER_PER_GOLD) and cost <= GetMoney()
    if ok then SendMailMailButton:Enable() else SendMailMailButton:Disable() end
end)

-- Sending ----------------------------------------------------------------------

local function Stop(why)
    if not sending then return end
    EmptyClientSlot() -- the item of the letter that failed goes back to its bag
    sending = nil
    if why then M.Print(why) end
    Lock()
    Draw()
end

-- A letter waits ANSWER seconds for the server. Timers take containers made
-- once: a Lua function makes a new one each time (garbage;
-- "### C_FunctionContainers.CreateCallback(func)"). A wait for an earlier
-- letter runs out to nothing.
local answerBy = 0
local noAnswer = C_FunctionContainers.CreateCallback(function()
    if sending and sending.waiting and GetTime() >= answerBy - 0.1 then
        -- Still pending, a new request would do nothing until the mailbox closes
        -- ("## `C_Mail.IsCommandPending()`").
        Stop("The server did not answer. " .. (C_Mail.IsCommandPending()
            and "Close the mailbox and open it again." or "Press Send to try again."))
    end
end)

-- The server drops a letter with a longer subject and never answers (ClassicAPI
-- docs/api/Mail.md). Bytes: the text is cut at a whole letter, the tail is kept.
local SUBJECT_BYTES = 64
local function Subject(text, tail)
    local room = SUBJECT_BYTES - #tail
    if #text > room then
        local after = string.byte(text, room + 1)
        text = string.sub(text, 1, room)
        if after >= 128 and after < 192 then text = string.gsub(text, "[\192-\255][\128-\191]*$", "") end
    end
    return text .. tail
end

-- One letter: the first waiting item, the subject, the money on the first.
local function Next()
    local guid = queue[1]
    -- The one table a letter makes: PickupContainerItem takes a bag and a slot.
    local at = guid and C_Item.GetItemLocation(guid) -- "### C_Item.GetItemLocation(itemGUID)"
    if guid and not (at and at.bagID) then -- sold, destroyed or worn while waiting
        Unlock(guid)
        Drop(1)
        return Next()
    end
    local s = sending
    if not guid and (s.sent > 0 or s.total > 0) then -- the last letter went, or every item is gone
        sending = nil
        Listen()
        return Draw()
    end
    if M.Running() then return end -- the client's own request is out: on at its answer
    EmptyClientSlot()
    if at then
        C_Item.UnlockItem(guid)
        ClearCursor()
        PickupContainerItem(at.bagID, at.slotIndex)
        ClientSlot()
        if not GetSendMailItem() then return Stop("This item could not be attached.") end
    end
    local subject
    if s.subject == "" then
        local name, _, count = GetSendMailItem()
        subject = Subject(name, count > 1 and string.format(" (%d)", count) or "")
    else
        subject = Subject(s.subject, s.total > 1 and string.format(" [%d/%d]", s.sent + 1, s.total) or "")
    end
    if s.money > 0 and s.cod then
        SetSendMailCOD(s.money)
    elseif s.money > 0 and s.sent == 0 then
        SetSendMailMoney(s.money)
    end
    s.waiting, answerBy = guid or true, GetTime() + ANSWER
    C_Timer.After(ANSWER, noAnswer)
    SendMail(s.to, subject, s.body)
end

local function Start()
    if M.Running() then return M.Print("Wait until the inbox is done.") end -- a money question answered late
    sending = { to = SendMailNameEditBox:GetText(), subject = SendMailSubjectEditBox:GetText(),
        body = SendMailBodyEditBox:GetText(), money = MoneyInputFrame_GetCopper(SendMailMoney),
        cod = SendMailCODButton:GetChecked(), total = #queue, sent = 0 }
    SendMailMailButton:Disable()
    Next()
end

StaticPopupDialogs.MAIL_SEND_MONEY = {
    text = SEND_MONEY_CONFIRMATION, button1 = ACCEPT, button2 = CANCEL,
    hasMoneyFrame = 1, timeout = 0, hideOnEscape = 1,
    OnShow = function() MoneyFrame_Update(this:GetName() .. "MoneyFrame", MoneyInputFrame_GetCopper(SendMailMoney)) end, -- vanillaforge-ignore: this-global (StaticPopup passes only data)
    OnAccept = Start,
}
SendMailMailButton:SetScript("OnClick", function()
    if not SendMailCODButton:GetChecked() and MoneyInputFrame_GetCopper(SendMailMoney) > 0 then
        StaticPopup_Show("MAIL_SEND_MONEY", SendMailNameEditBox:GetText())
    else
        Start()
    end
end)

-- After each letter the client empties the page (SendMailFrame_Reset, before
-- our MAIL_SEND_SUCCESS); the name box keeps the name being mailed, else the last.
local function Prefill()
    local name = sending and sending.to or M.Last()
    if SendMailNameEditBox:GetText() == "" and name then
        SendMailNameEditBox:SetText(name)
        SendMailNameEditBox:HighlightText()
    end
end
hooksecurefunc("SendMailFrame_Reset", Prefill)
-- The client turns Send on at every MAIL_FAILED (MailFrame.lua:56), an inbox
-- answer's too: the button follows the rules above again.
hooksecurefunc("MailFrame_OnEvent", function() if event == "MAIL_FAILED" then SendMailFrame_CanSend() end end)

-- Events -------------------------------------------------------------------------

local MAIL_ERRORS = { [ERR_MAIL_TO_SELF] = true, [ERR_PLAYER_WRONG_FACTION] = true,
    [ERR_MAIL_TARGET_NOT_FOUND] = true, [ERR_MAIL_REACHED_CAP] = true }

local handlers = {}
function handlers.MAIL_SHOW()
    for event in pairs(handlers) do
        if event ~= "BAG_UPDATE_DELAYED" and event ~= "PLAYER_LOGOUT" then
            events:RegisterEvent(event)
        end
    end
    EmptyClientSlot()
    Prefill()
end
function handlers.MAIL_CLOSED()
    Stop()
    for _, guid in ipairs(queue) do Unlock(guid) end
    table.wipe(queue)
    Draw()
    events:UnregisterAllEvents()
    events:RegisterEvent("MAIL_SHOW")
end
function handlers.MAIL_SEND_SUCCESS()
    local s = sending
    if not (s and s.waiting) then return end
    if s.waiting ~= true then Detach(s.waiting) end
    s.waiting, s.sent = nil, s.sent + 1
    M.Mailed(s.to)
end
-- Every answer ends with MAIL_FAILED, the client free again (WoW.exe 1.12.1, read
-- 2026-12-10), and Inbox.lua's handler hands it on here once it has counted it:
-- while a letter waits, it failed. Else the answer was the last letter's success,
-- or one to the client's own buttons pressed between letters, and the next letter
-- goes at once (Inbox.lua's header: One at a time).
function M.Answered()
    if not sending then return end
    if sending.waiting then return Stop() end
    Next()
end
function handlers.UI_ERROR_MESSAGE(message) if sending and MAIL_ERRORS[message] then Stop() end end
-- A server update for a waiting item clears its lock; an item gone drops off (Draw).
function handlers.BAG_UPDATE_DELAYED()
    Lock()
    Draw()
    Listen()
end
function handlers.PLAYER_LOGOUT()
    for _, guid in ipairs(queue) do Unlock(guid) end
end
-- An item that reaches the client's slot without the cursor (UseContainerItem)
-- goes back to its bag: no API says which copy it is.
function handlers.MAIL_SEND_INFO_UPDATE()
    if not sending then EmptyClientSlot() end
end
events:SetScript("OnEvent", function(_, event, arg1) handlers[event](arg1) end)
events:RegisterEvent("MAIL_SHOW")
