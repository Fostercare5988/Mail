# Mail

A better mailbox for WoW 1.12.1. Needs [ClassicAPI](https://github.com/brues-code/ClassicAPI).

- **Open All** (the button with Mail's letter icon) takes the money and items
  from every mail and deletes the mail it emptied, each as soon as the server
  has answered the one before. C.O.D. mail, GM mail and plain letters are left
  alone. With more mail than the game lists at once, it goes on with the rest
  when the mailbox allows (once a minute). Right-click a mail to take just that
  one, or to delete a letter that carries nothing.
- **Work on several mails at once**: tick the box beside each mail (Shift-click
  ticks every mail from the last one you clicked; **Select all** above the list
  ticks every mail on every page). While anything is ticked, three buttons take
  Open All's place:
  - **Take** puts their money and items in your bags, then deletes them.
  - **Return** sends them back. Auction house, vendor, C.O.D. payment and
    already returned mail can't go back, nor can a mail that carries nothing.
  - **Delete** deletes them with whatever they carry, after asking when
    anything would be destroyed. The game deletes a player's mail only once
    it is empty: Take empties it first.

  C.O.D. mail can only be returned.
- **Send many items at once**: right-click bag items at the mailbox (right-click
  again to take one off), or drop them on the letter. Each item goes as its own
  mail, up to 21. Items waiting to go look locked in your bags, and you can
  still move or sort your bags.
- **Names complete** as you type: the people you mailed first, then your other
  characters, group, guild, friends and whispers. Tab picks the next name, and
  the friends list opens beside the mailbox.
- The inbox shows stack counts, marks returned and auction-house mail, and shows
  the page you are on. Open the mailbox again within a minute and the game shows
  its old list: Mail fetches the new one as soon as the game allows.

No settings and no chat command: it just works at the mailbox.

## Install

Download `Mail.zip` from [Releases](https://github.com/Fostercare5988/Mail/releases/latest)
and extract it into `Interface\AddOns`.
