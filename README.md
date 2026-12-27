# Auction Tides

When is the best time to **buy your reagents** and **sell your crafts**? Auction Tides records Auction House prices every time you're there and learns each item's weekly rhythm: which day of the week and which hours it's usually cheap or expensive.

It covers two kinds of items:

- **Reagents:** gathered and farmed materials (herbs, ore & stone, leather, cloth, meat & fish, elemental, enchanting), picked up automatically from full scans, plus every reagent your recipes use.
- **Crafts:** everything your character's recipes make, with the margin over reagent cost now and with the best timing.

## Use

- `./install.sh` links this folder into WoW Forever's AddOns folder (once).
- Open each profession window once so it knows your recipes.
- Open the Auction House and click **Auction Tides** under its window to open the window (`/tides autoopen on` opens it with the AH, on the **Now** tab). Nothing scans until you say so: a small **Scan the Auction House?** window asks first (`/tides onopen auto` scans right away instead, as before; `off` never asks). It offers:
  - **Full scan (every addon):** if the 15-minute server cooldown allows it. One request, read by Auction Tides, VendorPrinter and WaylaidWise alike. If another addon started a full scan, that one is read too.
  - **AuctionTides: Quick scan:** just your tracked items (a few seconds, no cooldown), if the newest scan is over 45 minutes old.
  - **Not now:** use the AH right away.
  - With VendorPrinter or WaylaidWise installed, their own quick scans show in the same window, so there's only ever one question. Nothing to offer (fresh prices, full scan on cooldown) means no window. Closing the AH closes it.
  - Anything you search for in the AH yourself is recorded too.
- Visit at different times of day and on different days. Patterns firm up after about two weeks.

### The window

| Tab | What it shows |
| --- | --- |
| **Now** | **Time to sell: yours:** tradable items in your bags and bank worth selling now. Items you **bought on the AH or crafted** are compared with **what you paid**: listed when selling now beats it after the 5% AH cut ("+42% on what you paid"; the % column is the profit). What you paid = your newest buys and crafts of it, averaged over as many as you hold; a craft costs its reagents (what you paid for them, else their AH price, else a vendor's price) divided by the items made. Bought or crafted items selling for less than you paid go to **sell later** if a time this week should beat it, else to one gray "under what you paid" line. Items you **didn't buy or craft** (looted, gathered) have nothing to compare with, so they follow the market: above usual, nobody else selling, the market falling (later only pays less), or no better time this week. Gray x20 is how many you have; hover for what you paid, the profit and the total after the AH cut. The bank counts as of your last visit (open it once). **Yours: sell later:** bought or crafted items that should beat what you paid later this week, and looted or gathered ones that should sell for at least 3% more, with when ("sell Sat 20-24"). Items you own are recorded by every full scan, so they get a price history even if no recipe uses them. At the AH, one chat line lists what you have that's worth selling now (`/tides remind off` turns it off). **Buy now:** fresh prices clearly below where the item's trend says they should be (7% by default), or the time slot it's usually cheapest, unless the market is falling. Each buy says **when to come back and sell** ("sell Sat 20-24": the best time slot within a week, after the dip has had time to recover), colored by whether it's likely to go up again: green (earlier dips like this recovered, or the trend is rising) or yellow (no record yet). Hover it for the expected price, the profit after the AH cut, and the evidence. "To use, not resell" means no time this week is expected to beat today's price after the cut. **Cheap, but wait:** below usual, but falling, so it will likely be cheaper later. **Selling high:** tracked items above usual, nobody selling, or at their usual priciest time, whether you have any or not (with **fades 3/4** when earlier spikes fell back, **rising** when it may still go up). **Craft and sell now:** your recipes that make money at current prices after the 5% AH cut. **Coming up (24 h):** items whose best buy or sell time starts within a day. |
| **Reagents** | Each reagent's typical price, its price now vs. typical, and its cheapest time of the week. |
| **Crafts** | Margin now, price now vs. typical, and the best time to sell. |
| **Patterns** | The same heatmap pooled over whole groups (all Herbs, all your Alchemy crafts...), which has the most data. |

**Sections fold:** click a section header (+/-) to fold or open it, right-click one to fold or open every section on that tab. Folded sections stay folded.
**Columns sort:** click a column header (Item, Price, vs usual, Why / when...) to sort the rows inside each section: ascending, descending, then off (the usual order, best first). Each tab keeps its own sort.

**Buy now needs fresh prices.** Buy now, Cheap but wait and Selling high only use prices from the last 2 hours. When your newest full or quick scan is older, the Now tab starts with "Prices are 5 h old: click to scan for what to buy now" (a click starts a quick scan at the AH), and those sections say "nothing yet: no fresh prices".

**Deposits on tooltips.** Item tooltips anywhere (bags, bank, chat links) say what posting the item on the AH costs, for 12, 24 and 48 hours, and for the whole stack you hover: "Auction Tides deposit 12h 15s · 24h 30s · 48h 60s". The game only works deposits out at the AH, so each visit asks it for the exact deposit of everything in your bags (kept, and shown without "about") and learns the rate: the share of the vendor price per duration, and any minimum deposit. Other items are estimated from their vendor price at that rate and say "(about)"; until your first visit the rate is retail's (15%, 30%, 60%). Soulbound and quest items get no line. `/tides deposit` shows the rates in use, `/tides deposit off` hides the line.

**Totals under the Auctions tab.** While the AH's Auctions tab is open, two lines under the window add up your auctions: "On the way: 28g 50s (2 sold for 30g, after the AH cut)" is the money from sold auctions coming by mail, and "Still up: 345g (12 auctions, 328g after the AH cut if all sell)" is what everything still listed is worth. On WoW Forever the Buyout column is already each auction's whole price, so that's what is added up; bid-only auctions count at their bid.

**AH price in the Bid column.** Hardly anyone bids, so on the Auctions tab the Bid column of each auction you have up shows instead what the same quantity costs at the AH's cheapest price, from the newest scan (the header reads "AH Price"): red when someone sells it for less than you (undercut), green when you're the cheapest or tied. A price older than 2 hours shows its age ("~5h"): scan again. Hovering the row gives the price each, how long ago it was seen, and by how much you're undercut. Every scan records the price of the items you have up, even if nothing else tracks them. Auctions someone has bid on keep their bid. `/tides ahprice off` gives Blizzard its column back.

**Scan your auctions.** `/tides auctions` (or **Scan auctions** in VendorPrinter's panel beside the AH) searches each item you have up, one by one, the way the AH does when you click an item (about 2 s per item, no cooldown, with the progress bar). Quick scans can't do this job: they read the browse list, whose one cheapest price per item can lag behind, and on WoW Forever it kept showing your own old price while someone already sold for less. A search lists every auction as it is now and marks yours, so the AH Price column then shows **the cheapest price from someone else**: red when it's below yours, green when you're the cheapest (it shows the next seller's price, so you see your margin), "only yours" when nobody else sells it. That live price wins over quick-scan and browse samples until the next full scan. Any search of an item you have up refreshes it too: clicking it in the Buy tab, or the Sell tab looking it up while you post. You don't have to open the Auctions tab first: if the server hasn't sent your auctions since the AH opened, it asks and waits for them (falling back to the items remembered from earlier visits). Afterwards one chat line says how many are undercut and which. Other addons start it through `AuctionTidesAPI.ScanMyAuctions()` and label their button with `AuctionTidesAPI.MyAuctionsScanState()` (text, enabled, tooltip).

**Buttons under the AH window.** Auction Tides, Farm Folio, WaylaidWise and VendorPrinter each put a button in one row under the AH window (they share `AHButtons.lua`), right to left in that order, so none overlap.

Click an item for its **chart** (the default) or its **pattern** (buttons at the top right of the detail panel).

The **chart** shows the item's price over the last two weeks (white line, one point per 4 hours), its **trend line** (red falling, green rising, gray flat), the 2-week typical price (dashes) and the latest price (yellow dot). Hover it for the price, time and number listed at any point. Under it: the verdict (BUY NOW, CHEAP BUT WAIT, SELL NOW), the evidence ("after 5 earlier dips like this it went up again 5 times, median +19% within 4 days" or "the price is falling 7% a week"), and the trend.

The **pattern** is the heatmap: 7 days × six 4-hour blocks (your local time). Green cells are cheaper than usual (buy), red cells pricier (sell). Faded cells have no samples of their own and show the group's pattern. The yellow box marks the current time. Hover a cell for the expected price, sample count and supply. Below the heatmap: best buy/sell time and when the next one comes, cheapest and priciest day and hours, and for crafts the reagent breakdown and margins. Item tooltips get two lines with the same information.

## How it works

- **Samples.** Quick scans only record the items their batch search returns: WoW Forever's batch search leaves out many listed items, so a missing item gets no sample rather than a false "not listed". One per item per hour at most: the cheapest unit price, the units listed, and (full scans only) the average price of the cheapest 20 units. "Not listed" is recorded too: no supply is a selling signal. History is kept 120 days (`/tides retention`), separately per realm and faction, saved as compact strings (a few hundred KB for hundreds of items).
- **Herb change of 18 December 2026.** A hotfix doubled the herbs per node, and herbs and everything made from them dropped to about half their price in 12 hours. For herbs, potions, elixirs, flasks and any craft that uses herbs, samples from before 18 Dec 14:00 UTC are left out of typical prices, trends, dips and patterns. They stay in the saved history: `/tides shift off` uses them again. Other items keep their full history.
- **Taking out the trend.** Prices drift (new phases, inflation), so averaging raw prices by weekday would mostly show the trend. Each sample is compared with the item's own baseline: the geometric mean of its prices within 3.5 days either side. That window is one full week, so the weekly pattern itself cancels out of the baseline. The index is `ln(price / baseline)`.
- **Day × time cells.** Indexes are grouped into 42 cells (day of week × 4-hour block) and the median is taken.
- **Trend.** A price below its 2-week median is no bargain if the item keeps falling: every scan would look cheap. So each item gets a trend line through its daily prices of the last two weeks, with the weekly pattern taken out. It's a Theil-Sen line: the median slope between every pair of days, which a few odd prices can't swing. It needs prices on 4+ days spread over 5+ days. It counts as falling or rising at 3%+ a week, and only if at least 65% of the day pairs agree on the direction. "Below usual" means below the trend line plus this time of the week's usual offset. A price that just follows a falling market isn't a deal.
- **Will it go up again?** The item's own history is searched for earlier dips as big as the buy threshold (against the week before them), at most one per day. For each, the prices 12 hours to 4 days later are compared with the dip price: at least 5% higher (enough to cover the AH cut) counts as "went up again", 3%+ lower as "kept falling". A buy is:
  - **rebound** when 60%+ of 3+ earlier dips went up again, or when the trend is rising;
  - **wait** when the trend is falling, or fewer than 40% of 3+ earlier dips went up again;
  - **unproven** otherwise (shown in yellow).
  Sales are checked the same way: earlier spikes that fell back confirm "sell now", and a rising trend says holding may pay more. This is evidence from the item's past, not a promise: a patch or a new farming spot can change any market.
- **Sparse data.** You only scan when you're at the AH, so many cells are thin. Each item's cell is blended with its group's pattern, weighted by how many samples the item has in that cell (shrinkage). A new item follows its group; an item with lots of data follows itself. Confidence is low under 12 samples or 2 weeks, high at 40+ samples over 3+ weeks.
- **When to sell.** For each upcoming 4-hour slot of the next 7 days: the trend line's price at that hour (extended at most 2 days) times that slot's usual offset. The best slot wins; a later one must beat an earlier one by 1%. After a buy, slots in the first 12 hours (or the time earlier dips took to recover, if longer) don't count.
- **Your purchases.** Auction Tides watches the AH buy calls (commodity purchases and buyouts, including those made through other addons) and saves each purchase: price, quantity, character. It prints when to sell right after you buy. Tooltips say "You last bought 20x at 17s 20c each" and what selling now would make; the chart marks your buys with green dots. Kept per realm and faction, the last 10 per item.
- **Your crafts.** Each craft of one of your recipes (`UNIT_SPELLCAST_START`/`SUCCEEDED` with the recipe's spell ID) saves its cost per item made: the reagents that left your bags, each at what you paid for it (else its AH price, else a vendor price), divided by how many came out. Repeated crafts at the same cost merge into one entry. Tooltips say "You last crafted 5x at 34s 40c each (reagents)" when that's newer than your last buy. Kept per realm and faction, the last 10 per item.
- **Crafting.** Reagent cost uses the cheapest alternative per slot: the fresh AH price (under 2 hours old) or else the typical one. With no AH price at all, it uses the vendor's price: Auction Tides remembers what vendors with unlimited stock ask whenever you open a shop (if VendorPrinter is installed, the prices it recorded count too). Sale = price × average yield × 0.95. "Best timing" buys each reagent at its cheapest slot and sells at the craft's priciest slot.
- **Sharing the AH with other addons.** Search results come back on shared events with nothing saying who asked for them. So Auction Tides watches the AH requests themselves, and sends its quick scan only once nobody else has had a request out for 2.5 seconds. A batch that overlaps someone else's request is discarded and resent.

## Commands

| Command | What it does |
| --- | --- |
| `/tides` | Open or close the window (`/tides now`, `reagents`, `crafts` open a tab) |
| `/tides best` | What to buy, sell and craft now, and what's coming up, in chat |
| `/tides sell` | What in your bags and bank to sell now, and when to sell the rest |
| `/tides remind [on\|off]` | At the AH, say in chat what you have that's worth selling now (default on) |
| `/tides item <link>` | One item's best times, price now and craft margin |
| `/tides scan` | Quick scan of tracked items (AH open; run again to stop) |
| `/tides auctions` | Live search of each item you have up: who undercuts you (AH open; run again to stop) |
| `/tides full` | Full AH scan (AH open, once per 15 min, shared with other addons) |
| `/tides watch <link>` / `unwatch` | Track any item by hand |
| `/tides ignore <link>` / `unignore` | Never record or show an item |
| `/tides onopen ask\|auto\|off` | When the AH opens: ask whether to scan (default), scan right away, or nothing |
| `/tides autoscan`, `autofull` `[on\|off]` | Which scans `auto` runs: quick scan / full scan (both on) |
| `/tides autoopen [on\|off]` | Open the window with the AH (off: use the Auction Tides button under the AH window) |
| `/tides unlearned [on\|off]` | Also track crafts of recipes you haven't learned |
| `/tides threshold <buy%> [sell%]` | How far from the expected price counts as "buy/sell now", and how big earlier dips/spikes must be to count (default 7) |
| `/tides retention <days>` | History length (default 120, minimum 14) |
| `/tides shift [on\|off]` | Ignore herb-based items' prices from before the herb change of 18 Dec 2026 (on) |
| `/tides deposit [on\|off]` | The deposit line on tooltips; without on/off, the rates it uses |
| `/tides ahprice [on\|off]` | The Auctions tab's Bid column shows the AH price of your auctions, red when undercut |
| `/tides tooltip [on\|off]`, `progress <milestones\|all\|off>` | Tooltip lines; chat progress during scans |
| `/tides stats`, `debug` | Data size and coverage; client and API check |
| `/tides reset confirm` | Delete this realm/faction's history |
| `/tides forget` | Forget this character's recipes (reopen professions to read them again) |
| `/tides log [n]`, `log level <debug\|info\|warn\|error>`, `log echo`, `log clear` | The action log (also in `WTF/Account/<ACCOUNT>/SavedVariables/AuctionTides.lua`) |

## Prior art

Similar ideas exist on CurseForge (AH Price Tracker, TreenAH, AuctionTrends, HarvestProfit, TokenTrend: weekday/hour grids, best sell times). Auction Tides differs in three ways. It takes the trend out before looking for weekly patterns. It borrows group patterns while an item's own data is thin. And it ties the timing to your recipes: what to buy now, what to craft now, and when to sell.

## Tests

- `luajit tests/trend_sim.lua`: five synthetic markets (steady with dips that recover, falling 8% a week, falling with a dip, rising with a dip, staircase down) and the verdict each one must get, with stand-ins for the WoW API.
- Sandbox use case `AuctionTides/trends` (in `addon-sandbox/profile/usecases/`): four weeks of generated prices for five materials, the Now tab's Buy / Cheap but wait / Sell sections, the chart and the Pattern/Chart toggle.
- Sandbox use case `AuctionTides/vendor-reagents`: a craft with a vendor-only reagent has no cost until you open that vendor's shop once, with no other addon installed.
- Sandbox use case `AuctionTides/sections`: folding sections (click, right-click for all), column sorting inside a section, and the "prices are too old" line.
- Sandbox use case `AuctionTides/ah-price`: the Bid column before a scan ("no scan"), after a quick scan (undercut in red, cheapest in green), the row tooltip, an old price's age, scrolling, and `/tides ahprice off`.
- Sandbox use case `VendorPrinter/scan-auctions`: VendorPrinter's Scan auctions button before the Auctions tab was opened, with the browse list's price lagging behind (`client.browseStale`) and your auctions on sale (`client.ownAuctionsListed`): the chat summary, red/green rows showing other sellers' prices, the row tooltip, a search of one item refreshing its row, and `/tides auctions`.
- Sandbox use case `AuctionTides/deposit-totals`: the deposit line before and after a visit to the AH (learned rate and minimum), the two total lines under the Auctions tab (money on the way, what's still up) and how a sale moves an auction from one to the other.

## Languages

English, Spanish (Spain and Latin America) and Brazilian Portuguese, picked from the game's own language. Terms follow Blizzard's official translations. Slash commands stay the same in every language, and log lines are in English.

To add or fix one, edit the files in `Locales/`: each line is the English text and its translation, and anything missing shows in English.

## License

MIT No Attribution (see [LICENSE](LICENSE)): use it, change it, share it, sell it. No credit needed.
