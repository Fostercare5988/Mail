-- Mail: the inbox. Open All, right-click to take one mail or delete a letter,
-- tick boxes to take, return or delete mail, and what the rows and the title
-- show. Functions named here are the client's (FrameXML MailFrame.lua) unless a
-- doc heading of ClassicAPI's docs/api is given.
local _, M = ...

-- How the client mails (WoW.exe 1.12.1, read 2026-12-10). It waits for one answer
-- at a time, and while it waits TakeInboxMoney, TakeInboxItem, ReturnInboxItem,
-- DeleteInboxItem, SendMail and CheckInbox do nothing. An answer fires
-- MAIL_INBOX_UPDATE with the change (the client still waits), an error as
-- UI_ERROR_MESSAGE, then MAIL_FAILED: the client is free. So Mail asks for one
-- thing at a time, each at the MAIL_FAILED of the one before. Emptying some mail
-- (auction, a C.O.D. payment, no text) makes the client delete it itself:
-- CLOSE_INBOX_ITEM gives its place, and that delete's answer is one more
-- MAIL_FAILED, before the answer to anything asked after it. As a list comes,
-- expired mail is dropped from it and deleted or sent back unannounced: an answer
-- that changes nothing of Mail's. CheckInbox fetches the list once a minute;
-- sooner it fires MAIL_INBOX_UPDATE at once with the list it has.

-- The pace (seen in play 2026-12-11). Open All read and took two mails, each read
-- and request sent the moment the answer before it came, and then the server
-- answered nothing more: not Mail, not the client's own buttons, since the client
-- waits for its one answer until a /reload or a logout resets its mail (WoW.exe
-- 1.12.1: the UI loader runs the logout routine, which fires PLAYER_LOGOUT). So
-- every mail message waits PACE after the one before: Mail's reads, requests,
-- lists and letters wait for it, and the client's own buttons and deletes count.

-- Unread mail (WoW.exe 1.12.1, read 2026-12-11). The minimap's "You have unread
-- mail" is the server's answer to "is any mail unread?", which the client asks at
-- login and, as the mailbox closes, only if a mail was read there. Reading is
-- GetInboxText: it marks the mail read (and, unless C.O.D., shows 3 days left) and
-- fires MAIL_INBOX_UPDATE at once, and once more when a text it had to fetch comes.
-- So Mail reads each mail, as a step of its own, before the request that empties,
-- returns or deletes it, as opening it would, and a mail it leaves stays unread.
-- Never after: the client sends the delete of a mail it emptied before
-- CLOSE_INBOX_ITEM.

local ROWS = INBOXITEMS_TO_DISPLAY
local WAIT = 3 -- seconds a request or a list waits for its answer
local TRIES = 2 -- more waits before Mail stops waiting
local PACE = 0.5 -- seconds from one mail message to the next (the header: The pace). UNVERIFIED: the server's limit
local LISTED = 50 -- the most mails a list holds (1.12's). UNVERIFIED: test in game with more than 50 mails
local AUCTION = {} -- the start of each auction mail subject
for _, subject in ipairs({ AUCTION_SOLD_MAIL_SUBJECT, AUCTION_REMOVED_MAIL_SUBJECT, AUCTION_EXPIRED_MAIL_SUBJECT,
    AUCTION_WON_MAIL_SUBJECT, AUCTION_OUTBID_MAIL_SUBJECT }) do
    AUCTION[#AUCTION + 1] = string.gsub(subject, "%%s.*", "")
end

local run -- the work in progress: Begin lists its fields
local events = CreateFrame("Frame")
local openAll = CreateFrame("Button", "MailOpenAllButton", InboxFrame, "UIPanelButtonTemplate")
-- While anything is ticked, these three stand in for Open All.
local returnButton = CreateFrame("Button", "MailReturnButton", InboxFrame, "UIPanelButtonTemplate")
local takeButton = CreateFrame("Button", "MailTakeButton", InboxFrame, "UIPanelButtonTemplate")
local deleteButton = CreateFrame("Button", "MailDeleteButton", InboxFrame, "UIPanelButtonTemplate")
local all = CreateFrame("CheckButton", nil, InboxFrame, "UICheckButtonTemplate") -- Select all, over the tick boxes

-- The ticked mails, by index (Note's tables), each with what can be done with it:
-- back (it can be sent back), free (not C.O.D.: it can be taken) and bin (it can be
-- deleted).
local ticked, ticks = {}, 0
local last -- the mail ticked or unticked last: a Shift-click ticks from there
local pending -- the ticked mails a Delete would destroy something in, while it asks

local function Count(button, n)
    button.n = n
    if n > 0 then button:Enable() else button:Disable() end
end

local function Label()
    local picking = ticks > 0 and not run
    openAll:SetText(run and "Stop" or "Open All")
    openAll:SetShown(not picking)
    returnButton:SetShown(picking)
    takeButton:SetShown(picking)
    deleteButton:SetShown(picking)
    all:SetChecked(ticks > 0 and ticks == GetInboxNumItems())
    if not picking then return end
    local back, free, bin = 0, 0, 0
    for _, mail in pairs(ticked) do
        if mail.back then back = back + 1 end
        if mail.free then free = free + 1 end
        if mail.bin then bin = bin + 1 end
    end
    Count(returnButton, back)
    Count(takeButton, free)
    Count(deleteButton, bin)
end

local function Untick()
    table.wipe(ticked)
    ticks, last = 0, nil
    Label()
end

local function Mails(n)
    return n .. (n == 1 and " mail" or " mails")
end

-- What the client is doing ------------------------------------------------------

local gone = {} -- requests not Mail's still to be answered, in turn: the place of the mail each removes, or 0
local asked -- the run's request out: "money", "item", "return" or "delete"
local ahead, listed = 0, 0 -- the requests of gone answered before it; the mail count at the last answer
local err, errAt -- the error shown while it was out, and when: an answer's error comes with its MAIL_FAILED
local busy -- the client waits for an answer: a request now would do nothing
local listing -- the list is on its way
local fetched -- when the list was last fetched (GetTime)
local fresh -- the server holds mail the list does not show
local updates = 0 -- MAIL_INBOX_UPDATEs: one that comes inside CheckInbox is the list the client had
local Finish, Go, Pass, Fetch, Late

-- The inbox works, or the client waits: Send waits too (Send.lua).
function M.Running() return run ~= nil or busy or #gone > 0 end

-- A mail message went: the next waits PACE. M.Pace gives the seconds still to
-- wait, 0 once it may go (under a hundredth left is in time: timers end on a frame).
local lastSent = 0
function M.Paced() lastSent = GetTime() end
function M.Pace()
    local left = lastSent + PACE - GetTime()
    return left > 0.01 and left or 0
end

-- A wait, made once: C_Timer.After takes a container, so a wait makes no garbage
-- ("### C_FunctionContainers.CreateCallback(func)"). Set again, it moves, and the
-- wait set before runs out to nothing. Gives the setter and when the wait ends.
local function Timer(f)
    local ends = 0
    local callback = C_FunctionContainers.CreateCallback(function()
        if GetTime() >= ends - 0.1 then f() end
    end)
    return function(seconds)
        ends = GetTime() + seconds
        C_Timer.After(seconds, callback)
    end, function() return ends end
end

-- A list on its way. Seen in play 2026-11-23: after a login the list never came
-- and the inbox stayed empty. With no answer in WAIT s it is asked for again,
-- TRIES times; then Mail says so.
local listTries = 0
local ListWait -- set below: the wait sets itself again
ListWait = Timer(function()
    if not listing then return end
    if listTries == TRIES then
        listing, busy = nil, false
        local why = "The mailbox did not answer. A /reload may help."
        if run and run.wait == "list" then return Finish(why) end
        M.Print(why)
        if not M.Running() then SendMailFrame_CanSend() end
        return
    end
    listTries = listTries + 1
    local before = updates
    CheckInbox()
    if updates == before then fetched = GetTime(); M.Paced() end
    if listing then ListWait(WAIT) end
end)
local function Listed()
    fetched, busy, listing, listTries = GetTime(), true, true, 0
    M.Paced()
    ListWait(WAIT)
end

-- The list is fetched again when the server holds mail it does not show: a
-- mailbox opened again within the minute shows the list the client had, and Open
-- All goes on past a full list. Mail that comes while the mailbox is open is not
-- announced (WoW.exe 1.12.1, read 2026-12-11): it shows at the next visit. The
-- list is fetched as soon as the minute allows and nothing else is out (an answer
-- then would be taken for the list).
local FetchIn, FetchEnds = Timer(function() Fetch() end)
function Fetch()
    if not fresh or listing or busy or asked or #gone > 0 or run and run.wait ~= "fetch" then return end
    -- A new list puts other mail at an open or a ticked mail's place (OpenMail_Update
    -- reads by place, and so do the ticks): it waits until the mail is closed (the
    -- OpenMailFrame_OnHide hook) and nothing is ticked (Tick, Select all).
    if OpenMailFrame:IsShown() or ticks > 0 then return end
    -- While letters go, their answers would be taken for the list.
    local wait = M.Sending() and WAIT or fetched and fetched + 60.5 - GetTime() or 0
    if wait > 0.1 or M.Pace() > 0 then
        -- A wait set before goes on, unless this is it ending (Timer runs it up to a tenth early).
        if FetchEnds() <= GetTime() + 0.1 then FetchIn(math.max(wait, M.Pace())) end
        return
    end
    local before = updates
    CheckInbox()
    if updates ~= before then return FetchIn(5) end -- the list it had: by the client's clock the minute is not up
    fresh = nil
    if run then run.wait = "list" end
    Listed()
end

-- The end of a run, with what it did. A request still out is answered as one not
-- Mail's, in its turn (gone): the next run is not mistaken for it.
function Finish(why)
    if not run then return end
    if asked then
        for k = #gone, ahead + 1, -1 do gone[k + 1] = gone[k] end
        local mail = run.mail
        gone[ahead + 1] = (asked == "return" or asked == "delete") and mail and mail.index or 0
        asked = nil
    end
    if run.money > 0 then M.Print("Collected " .. GetCoinTextureString(run.money) .. ".") end
    if run.did and run.done > 0 then M.Print(run.did .. " " .. Mails(run.done) .. ".") end
    if run.did and run.missed > 0 then
        M.Print(Mails(run.missed) .. " moved or can't be " .. run.can .. ", left in the inbox.")
    end
    if why then M.Print(why) end
    run = nil
    Label()
    if not M.Running() then SendMailFrame_CanSend() end
    if fresh then FetchIn(0) end
end

-- Mails and their places -------------------------------------------------------------

-- A mail as it was chosen: its place, and what tells it from the mails around it.
local function Note(i)
    local _, _, sender, subject, _, cod = GetInboxHeaderInfo(i)
    return { index = i, sender = sender, subject = subject, cod = cod }
end

local function Is(i, mail)
    local _, _, sender, subject, _, cod = GetInboxHeaderInfo(i)
    return sender == mail.sender and subject == mail.subject and cod == mail.cod
end

-- A request not Mail's is removing the mail at i.
local function Going(i)
    for _, p in ipairs(gone) do if p == i then return true end end
end

-- Where a mail is now: at its place, or one off when a mail above it went or came
-- unannounced; never one that is being removed.
local NEAR = { 0, -1, 1 }
local function Find(mail)
    for _, d in ipairs(NEAR) do
        local i = mail.index + d
        if not Going(i) and Is(i, mail) then
            mail.index = i
            return i
        end
    end
end

-- The mail at p went: the ones below it move up one place. A mail of the run's
-- list that went by another request loses its place: it is no longer the run's.
local function Went(p)
    for k, q in ipairs(gone) do if q > p then gone[k] = q - 1 end end
    if not run then return end
    for _, mail in ipairs(run.list) do
        local i = mail.index
        if i == p then mail.index = nil elseif i and i > p then mail.index = i - 1 end
    end
end

-- Taking, returning and deleting --------------------------------------------------

-- A mail is read before the request that takes its last thing, returns it or
-- deletes it (the header: Unread mail). The read is a message of its own: true
-- when it read, and the request waits for the pace. Once per mail.
local function Read(mail)
    local _, _, _, _, _, _, _, _, read = GetInboxHeaderInfo(mail.index)
    if read or mail.read then return end
    mail.read = true
    GetInboxText(mail.index)
    return true
end

-- A run asks of each mail of its list in turn (ask: the request it sent, "read",
-- or nothing when the mail is done; refuse: the mail found can't have it).
-- Emptying: the money, then the item, then the mail, unless the client deletes it itself.
local function Emptying(mail)
    if run.auto then return end
    local i = mail.index
    local _, _, _, _, money, _, _, item = GetInboxHeaderInfo(i)
    if money > 0 then
        if not item and Read(mail) then return "read" end -- the money is its last thing
        run.cash = money
        TakeInboxMoney(i)
        return "money"
    end
    if Read(mail) then return "read" end
    if item then
        TakeInboxItem(i)
        return "item"
    end
    DeleteInboxItem(i)
    return "delete"
end
local function Returning(mail)
    if Read(mail) then return "read" end
    ReturnInboxItem(mail.index)
    return "return"
end
local function Deleting(mail)
    if Read(mail) then return "read" end
    DeleteInboxItem(mail.index)
    return "delete"
end
-- C.O.D. mail is paid for before it is taken.
local function Unfree(i)
    local _, _, _, _, _, cod = GetInboxHeaderInfo(i)
    return cod > 0
end
-- The client deletes a player's mail only once it carries nothing (InboxItemCanDelete).
local function Kept(i) return not InboxItemCanDelete(i) end

-- A request waits WAIT s for its answer.
local Wait = Timer(function() Late() end)
-- A read or a request waits for the pace (M.Pace).
local PaceIn = Timer(function()
    if run and run.wait == "pace" then
        run.wait = nil
        Go()
    end
end)

-- Whether the request out was answered: its change is in the list.
local function Answered(kind)
    if kind == "return" or kind == "delete" then return GetInboxNumItems() < listed end
    local _, _, _, _, money, _, _, item = GetInboxHeaderInfo(run.mail.index or 0)
    if kind == "money" then return money == 0 end
    return money ~= nil and not item
end

-- The answer to Mail's request (done: its change came; else an error did).
local function Answer(kind, done)
    run.tries = 0
    if not done then
        if err == ERR_INV_FULL then return Finish("Your bags are full.") end
        run.missed, run.mail = run.missed + 1, nil -- you carry the most of its item, or the like: it is left
    elseif kind == "money" then
        run.money = run.money + run.cash
    elseif kind ~= "item" then -- sent back or deleted
        if run.mail.index then Went(run.mail.index) end
        run.done, run.mail = run.done + 1, nil
    end
    Go()
end

-- The end of the list. Open All fetches the list again when it took some mail
-- from a full one: the rest of the mail is past it.
local function Done()
    if run.open and run.full and run.done > run.from then
        run.wait, fresh = "fetch", true
        if not run.told and fetched and GetTime() < fetched + 60 then
            run.told = true
            M.Print("Asking for more mail: the mailbox allows that once a minute.")
        end
        return Fetch()
    end
    Finish()
end

-- On with the run: the next read or request for this mail, or the next mail.
-- While the client waits for another answer, the run waits for it, and each
-- read and request waits for the pace.
function Go()
    while true do
        local mail = run.mail
        if mail and not (mail.index and Is(mail.index, mail)) then -- it went, or moved unannounced
            if run.auto then
                run.done = run.done + 1
            elseif mail.index then
                run.missed = run.missed + 1
            end
            mail, run.mail = nil, nil
        end
        if not mail then
            mail = run.list[run.at + 1] -- at the end, run.at stays on the last: a right-click may add one
            if not mail then return Done() end
            run.at = run.at + 1
            if not mail.index or Going(mail.index) then -- another request removed it
                mail = nil
            elseif Find(mail) and not run.refuse(mail.index) then
                run.mail, run.auto, run.tries = mail, nil, 0
            else
                run.missed, mail = run.missed + 1, nil
            end
        end
        if mail then
            if busy then
                run.wait = "free"
                return Wait(WAIT)
            end
            local left = M.Pace()
            if left > 0 then
                run.wait = "pace"
                return PaceIn(left)
            end
            busy = true -- before the call, so the hooks below take it for Mail's
            local kind = run.ask(mail)
            if kind then M.Paced() end
            if kind == "read" then -- the mail was read: its request comes after the pace
                busy = false
            elseif kind then
                asked, ahead, listed, err = kind, #gone, GetInboxNumItems(), nil
                return Wait(WAIT)
            else
                busy = false
                run.done, run.mail = run.done + 1, nil -- emptied, and the client deletes it
            end
        end
    end
end

-- No answer in time.
function Late()
    if run and run.wait == "free" then -- what kept the client waiting never answered
        busy, run.wait = false, nil
        table.wipe(gone)
        return Go()
    end
    if not asked then return end
    local kind = asked
    if Answered(kind) then
        asked = nil
        return Answer(kind, true)
    end
    run.tries = run.tries + 1
    if run.tries > TRIES then
        asked, busy = nil, false
        return Finish("The server did not answer. A /reload may help.")
    end
    if busy then -- nothing answered since: ask again (if it is still out, the client drops this one)
        asked, busy = nil, false
        return Go()
    end
    Wait(WAIT) -- another answer freed the client meanwhile: asking again could ask twice
end

-- Open All takes every mail with money or an item, from the first; C.O.D. mail
-- and a GM's are left for you to open.
local function Opens(i)
    local _, _, _, _, money, cod, _, item, _, _, _, _, gm = GetInboxHeaderInfo(i)
    return cod == 0 and not gm and (money > 0 or item)
end
-- Open All's pass over the list. Mail right-clicked while the list was on its way
-- that Open All passes by (a GM's, a letter carrying nothing) goes after it.
function Pass()
    local list, total = {}, GetInboxNumItems()
    for i = 1, total do
        if Opens(i) and not Going(i) then list[#list + 1] = Note(i) end
    end
    for k = run.at + 1, #run.list do
        local mail = run.list[k]
        if mail.index and Find(mail) and not Opens(mail.index) then list[#list + 1] = mail end
    end
    run.list, run.at, run.full, run.from, run.told = list, 0, total >= LISTED, run.done, nil
    Go()
end

-- A new run. The ticks are cleared, and an open mail closes: its place may change.
local function Begin(fields)
    if M.Sending() then return M.Print("Wait until the letters on their way have gone.") end
    Finish()
    Untick()
    HideUIPanel(OpenMailFrame)
    fields.list = fields.list or {}
    fields.at, fields.tries, fields.money, fields.done, fields.missed = 0, 0, 0, 0, 0
    run = fields
    Label()
    if listing then run.wait = "list" elseif run.open then Pass() else Go() end
end

-- The client's own buttons ask too: an open mail's money, item, copy, Return and
-- Delete, and a letter whose text was copied, deleted as it closes (FrameXML
-- OpenMailFrame_OnHide). While one is out the client takes no other request, and
-- a mail it removes moves the ones below. Mail's own calls are made while busy;
-- while a letter waits for its answer, the client drops these (an open mail stays
-- open on the Send tab). Between letters they go, and the next letter waits.
local function Foreign(i, removes)
    if busy or M.LetterOut() then return end
    busy = true
    gone[#gone + 1] = removes and i or 0
    M.Paced()
end
hooksecurefunc("TakeInboxMoney", function() Foreign() end)
hooksecurefunc("TakeInboxItem", function() Foreign() end)
hooksecurefunc("TakeInboxTextItem", function() Foreign() end)
hooksecurefunc("ReturnInboxItem", function(i) Foreign(i, true) end)
hooksecurefunc("DeleteInboxItem", function(i) Foreign(i, true) end)
hooksecurefunc("OpenMailFrame_OnHide", function() Fetch() end)

-- The ticked mails that can (can: "back", "free" or "bin"), the last first.
local function Gather(can)
    local list = {}
    for _, mail in pairs(ticked) do
        if mail[can] then list[#list + 1] = mail end
    end
    table.sort(list, function(a, b) return a.index > b.index end)
    return list
end

-- Taking ticked mail: each is emptied before it is deleted, so nothing it carries is lost.
local function Take()
    Begin({ list = Gather("free"), ask = Emptying, refuse = Unfree, did = "Emptied and deleted", can = "emptied" })
end

local function Return()
    Begin({ list = Gather("back"), ask = Returning, refuse = InboxItemCanDelete, did = "Returned", can = "returned" })
end

local function Remove(list)
    Begin({ list = list, ask = Deleting, refuse = Kept, did = "Deleted", can = "deleted" })
end

-- Delete destroys what the mails carry: when any carries money or an item, it
-- asks first, as the client does for one mail (FrameXML StaticPopup.lua, DELETE_MAIL).
StaticPopupDialogs.MAIL_DELETE_TICKED = {
    text = "%s", button1 = ACCEPT, button2 = CANCEL, showAlert = 1, timeout = 0, hideOnEscape = 1,
    OnAccept = function()
        local list = pending
        pending = nil
        if list then Remove(list) end
    end,
}
local function Delete()
    local list, lost = Gather("bin"), 0
    for _, mail in ipairs(list) do
        local _, _, _, _, money, _, _, item = GetInboxHeaderInfo(mail.index)
        if money and (money > 0 or item) then lost = lost + 1 end
    end
    if lost == 0 then return Remove(list) end
    pending = list
    StaticPopup_Show("MAIL_DELETE_TICKED", #list == 1 and "Delete this mail?\nIts money and items will be destroyed."
        or "Delete " .. #list .. " mails?\nThe money and items in " .. (lost == #list and "all of them" or lost .. " of them")
        .. " will be destroyed.")
end

openAll:SetPoint("BOTTOM", InboxFrame, "BOTTOM", -10, 90)
openAll:SetWidth(120)
openAll:SetHeight(25)
openAll:SetText("Open All")
openAll.icon = openAll:CreateTexture(nil, "OVERLAY") -- Mail's icon, at the left of the text
openAll.icon:SetSize(18, 18)
openAll.icon:SetPoint("LEFT", openAll, "LEFT", 6, 0)
openAll.icon:SetTexture("Interface\\AddOns\\Mail\\media\\Mail-Icon") -- a letter
openAll:SetScript("OnClick", function()
    if run then Finish() else Begin({ open = true, ask = Emptying, refuse = Unfree }) end
end)

-- Take, Return and Delete share Open All's place between Prev and Next: Prev's
-- label ends 96 left of the middle, Next's starts 76 right of it (FrameXML MailFrame.xml,
-- InboxPrevPageButton at x 50, InboxNextPageButton at x 314, 32 wide, in a frame 384 wide).
local function Place(button, x, text, onClick, tip)
    button:SetPoint("BOTTOM", InboxFrame, "BOTTOM", x, 90)
    button:SetWidth(54)
    button:SetHeight(25)
    button:SetText(text)
    button:SetScript("OnClick", onClick)
    button:SetScript("OnEnter", function()
        GameTooltip:SetOwner(button, "ANCHOR_TOP")
        GameTooltip:SetText(string.format(tip, Mails(button.n)))
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    button:Hide()
end
Place(takeButton, -66, "Take", Take, "Take the money and items from %s, then delete them.")
Place(returnButton, -10, "Return", Return, "Send %s back to the senders.")
Place(deleteButton, 46, "Delete", Delete, "Delete %s and all they carry.")

-- A right-click on a row takes that mail, or deletes it when it carries nothing,
-- after the ones taken before it; a left-click opens it, as the row's own script
-- did (FrameXML MailFrame.xml, MailItemTemplate).
local function RowClick()
    if arg1 ~= "RightButton" then return InboxFrame_OnClick(this.index) end
    this:SetChecked(nil)
    local i = this.index
    local _, _, _, _, _, cod = GetInboxHeaderInfo(i)
    if cod ~= 0 or Going(i) then return end
    if not run then return Begin({ list = { Note(i) }, ask = Emptying, refuse = Unfree }) end
    if run.ask ~= Emptying or run.mail and run.mail.index == i then return end
    for k = run.at + 1, #run.list do
        if run.list[k].index == i then return end
    end
    run.list[#run.list + 1] = Note(i)
    if run.wait == "fetch" then -- Open All waits for the minute: this one goes now
        run.wait = nil
        Go()
    end
end

hooksecurefunc("InboxFrameItem_OnEnter", function()
    if this.cod then return end
    GameTooltip:AddLine((this.hasItem or this.money) and "Right-click to take" or "Right-click to delete", 0, 1, 0)
    GameTooltip:Show()
end)

-- What the rows and the title show --------------------------------------------

-- A badge is its picture alone: each image's drawing fills only part of its 64 x 64
-- (Auction.blp x 12 to 52, y 19 to 42; Returned.blp x 20 to 47, y 19 to 46), so the
-- rest is cut off and the frame is as big as what is seen, kept to the subject's height.
local function Badge(row, texture, width, height, left, right, top, bottom, tip)
    local frame = CreateFrame("Frame", nil, _G["MailItem" .. row .. "ExpireTime"])
    frame:SetWidth(width)
    frame:SetHeight(height)
    frame.width = width
    local image = frame:CreateTexture(nil, "BACKGROUND")
    image:SetAllPoints(frame)
    image:SetTexture("Interface\\AddOns\\Mail\\media\\" .. texture)
    image:SetTexCoord(left / 64, right / 64, top / 64, bottom / 64)
    image:SetVertexColor(NORMAL_FONT_COLOR.r, NORMAL_FONT_COLOR.g, NORMAL_FONT_COLOR.b)
    frame:EnableMouse(true)
    frame:SetScript("OnEnter", function()
        GameTooltip:SetOwner(frame, "ANCHOR_RIGHT")
        GameTooltip:SetText(tip)
    end)
    frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
    frame:Hide()
    return frame
end

-- A tick box between the icon and the sender: the ticked mails go with the
-- Return, Take and Delete buttons, which stand in for Open All while anything is ticked.
-- Sent back or deleted, never both: the client deletes what it does not send back.
local function Mark(index, on)
    if on and not ticked[index] then
        local mail = Note(index)
        mail.back = not InboxItemCanDelete(index)
        mail.bin, mail.free = not mail.back, mail.cod == 0
        ticked[index], ticks = mail, ticks + 1
    elseif not on and ticked[index] then
        ticked[index], ticks = nil, ticks - 1
    end
end

-- A Shift-click ticks (or unticks) every mail from the last one clicked, on any page.
local function Tick()
    local index, on = this.index, this:GetChecked() and true
    if IsShiftKeyDown() and last then
        for i = math.min(last, index), math.max(last, index) do Mark(i, on) end
        InboxFrame_Update()
    else
        Mark(index, on)
    end
    last = index
    PlaySound(on and "igMainMenuOptionCheckBoxOn" or "igMainMenuOptionCheckBoxOff")
    Label()
    if ticks == 0 then Fetch() end
end

-- The tip says which of Return and Delete this mail can't have, and why.
local function TickTip()
    GameTooltip:SetOwner(this, "ANCHOR_RIGHT")
    GameTooltip:SetText("Tick to take, return or delete this mail.")
    GameTooltip:AddLine("Shift-click ticks every mail from the last one.", 1, 1, 1)
    local _, _, _, _, money, cod, _, item, _, returned = GetInboxHeaderInfo(this.index)
    local why
    if not InboxItemCanDelete(this.index) then
        why = cod > 0 and "C.O.D. mail can only go back." or "A player's mail can't be deleted while it carries money or items."
    elseif returned then
        why = "Returned mail can't go back again."
    elseif money == 0 and not item then
        why = "A mail that carries nothing can't go back."
    else
        why = "Auction house, vendor and C.O.D. payment mail can't go back."
    end
    GameTooltip:AddLine(why, 1, 0.5, 0.25)
    GameTooltip:Show()
end

-- Across a row (FrameXML MailFrame.xml, MailItemTemplate, 305 wide): the names
-- start at NAMES. The days left end 4 from the right (MailItem1ExpireTime at x -4),
-- the badges end there too, on the subject's line, whose text sits 20 to 30 down
-- (the sender, 16 high at y -4, then GameFontHighlightSmall). Text stops GAP short of a badge.
local NAMES, SENDER_END, SUBJECT_END, RIGHT_EDGE, GAP = 74, 47 + 200, 47 + 248, 305 - 4, 8

-- Shows or hides a badge; a shown one ends at edge, 4 clear of the next one.
-- Returns where the next one may end.
local function BadgeAt(row, badge, on, edge)
    badge:SetShown(on)
    if not on then return edge end
    if badge.edge ~= edge then
        badge.edge = edge
        badge:ClearAllPoints()
        badge:SetPoint("RIGHT", row, "TOPRIGHT", edge - 305, -25)
    end
    return edge - badge.width - 4
end

local rows = {}
for i = 1, ROWS do
    local row, button = _G["MailItem" .. i], _G["MailItem" .. i .. "Button"]
    button:SetScript("OnClick", RowClick)
    local count = button:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    count:SetPoint("BOTTOMRIGHT", _G["MailItem" .. i .. "ButtonIcon"], "BOTTOMRIGHT", -1, 1)
    local tick = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    tick:SetSize(22, 22)
    -- The box's art leaves about 3 clear on each side of the 22 (UI-CheckBox-Up): 6 off the icon
    -- (MailItemTemplate's button, x 4 to 41) and the names 8 past it put 8 of space either side.
    tick:SetPoint("LEFT", button, "RIGHT", 6, 0)
    tick:SetScript("OnClick", Tick)
    tick:SetScript("OnEnter", TickTip)
    tick:SetScript("OnLeave", function() GameTooltip:Hide() end)
    -- The sender and subject move right to make room; each still ends where the client's
    -- does (FrameXML MailFrame.xml, MailItemTemplate: x 47, sender 200 wide, subject 248),
    -- the sender clear of the days left. The subject is cut shorter beside a badge.
    local sender = _G["MailItem" .. i .. "Sender"]
    sender:ClearAllPoints()
    sender:SetPoint("TOPLEFT", row, "TOPLEFT", NAMES, -4)
    sender:SetWidth(SENDER_END - NAMES)
    rows[i] = { frame = row, count = count, tick = tick, subject = _G["MailItem" .. i .. "Subject"],
        returned = Badge(i, "Returned", 12, 12, 20, 47, 19, 46, "This mail was returned to you."),
        auction = Badge(i, "Auction", 21, 12, 12, 52, 19, 42, "This mail is from an auction house.") }
end

-- Select all ticks every mail the inbox holds, on every page, or unticks them
-- all. Box and words are centred as one over the list (the player's pick,
-- 2026-12-10), in the strip between the title bar (36 below the top, seen in play
-- 2026-12-09) and the first row (80 below: FrameXML MailFrame.xml, MailItem1):
-- 22 over row 1, at its middle. The words are placed and the box hangs at their
-- left, so the game measures them: the pair, from the box's art (3 in) to the
-- words' end, has its middle 10.5 left of the words' middle.
local allText = all:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
allText:SetPoint("CENTER", MailItem1, "TOP", 10, 22)
allText:SetText("Select all")
all:SetSize(22, 22)
all:SetPoint("RIGHT", allText, "LEFT", -2, 0)
all:SetHitRectInsets(0, -50, 0, 0) -- its words click too
all:SetScript("OnClick", function()
    local on = this:GetChecked() and true
    for i = 1, GetInboxNumItems() do Mark(i, on) end
    last = nil
    PlaySound(on and "igMainMenuOptionCheckBoxOn" or "igMainMenuOptionCheckBoxOff")
    InboxFrame_Update()
    Label()
    if ticks == 0 then Fetch() end
end)

local function IsAuction(sender, subject)
    if sender and string.find(sender, "Auction House$") then return true end
    for _, start in ipairs(AUCTION) do
        if string.find(subject or "", start, 1, true) == 1 then return true end
    end
end

hooksecurefunc("InboxFrame_Update", function()
    local total = GetInboxNumItems()
    for index, mail in pairs(ticked) do -- a ticked mail moved: the ticks no longer hold
        if not Is(index, mail) then
            Untick()
            break
        end
    end
    all:SetShown(total > 0)
    local first = (InboxFrame.pageNum - 1) * ROWS
    for i, row in ipairs(rows) do
        local index = first + i
        local _, _, sender, subject, _, _, _, _, _, returned = GetInboxHeaderInfo(index)
        local _, _, count = GetInboxItem(index)
        row.count:SetText(count and count > 1 and count or "")
        local edge = BadgeAt(row.frame, row.returned, index <= total and returned, RIGHT_EDGE)
        edge = BadgeAt(row.frame, row.auction, index <= total and IsAuction(sender, subject), edge)
        local width = math.min(SUBJECT_END, edge + 4 - GAP) - NAMES
        if row.width ~= width then row.width = width; row.subject:SetWidth(width) end
        local tick = row.tick
        tick.index = index
        tick:SetShown(index <= total)
        tick:SetChecked(ticked[index] ~= nil)
    end
    InboxTitleText:SetText(INBOX .. " [" .. (total > 0 and InboxFrame.pageNum .. "/" .. math.ceil(total / ROWS) or EMPTY) .. "]")
end)

-- Events ---------------------------------------------------------------------

local handlers = {}
function handlers.MAIL_SHOW()
    for event in pairs(handlers) do events:RegisterEvent(event) end
    table.wipe(gone) -- answered while the mailbox was closed
    busy, listed = false, GetInboxNumItems()
    -- FrameXML's CheckInbox has just fetched the list, or given the one the client
    -- had: asked again, the client says which (a list it has comes at once).
    local before = updates
    CheckInbox()
    if updates == before then return Listed() end
    fetched, fresh = fetched or GetTime(), true -- mail may have come since that list
    Fetch()
end
function handlers.MAIL_CLOSED()
    fresh, listing, pending = nil, nil, nil
    StaticPopup_Hide("MAIL_DELETE_TICKED")
    Finish()
    Untick()
    events:UnregisterAllEvents()
    events:RegisterEvent("MAIL_SHOW")
end
-- The list's own update comes with the client free (it fires no MAIL_FAILED).
function handlers.MAIL_INBOX_UPDATE()
    updates = updates + 1
    if not listing then return end
    listing, busy, listed = nil, false, GetInboxNumItems()
    if run and run.wait == "list" then
        run.wait = nil
        if run.open then Pass() else Go() end
    elseif not M.Running() then
        SendMailFrame_CanSend()
    end
end
-- An answer: the client is free.
function handlers.MAIL_FAILED()
    busy = false
    if err and GetTime() - errAt > 0.1 then err = nil end -- shown before: not this answer's
    local kind = asked
    local ours = kind and ahead == 0
    local done = ours and Answered(kind)
    local n = GetInboxNumItems()
    local removed = n < listed
    listed = n
    if ours then
        if not (done or err) then return end -- an answer to the client's own request: Mail's is still out
        asked = nil
        Answer(kind, done)
    elseif gone[1] then
        local p = gone[1]
        for k = 1, #gone do gone[k] = gone[k + 1] end
        if removed and p > 0 then Went(p) end
        if asked then ahead, err = ahead - 1, nil end
        if run and run.wait == "free" then
            run.wait = nil
            Go()
        end
    end
    if not M.Running() then SendMailFrame_CanSend() end
    Fetch()
end
-- The client deletes the mail at arg1 itself: it was emptied.
function handlers.CLOSE_INBOX_ITEM()
    gone[#gone + 1] = arg1
    M.Paced()
    if run and run.mail and run.mail.index == arg1 then run.auto = true end
end
function handlers.UI_ERROR_MESSAGE() if asked then err, errAt = arg1, GetTime() end end
events:SetScript("OnEvent", function() handlers[event]() end)
events:RegisterEvent("MAIL_SHOW")
