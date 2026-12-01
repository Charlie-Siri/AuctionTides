# Auction Tides

When is the best time to **buy your reagents** and **sell your crafts**? Auction Tides records Auction House prices every time you're there and learns each item's weekly rhythm: which day of the week and which hours it's usually cheap or expensive.

It covers two kinds of items:

- **Reagents:** gathered and farmed materials (herbs, ore & stone, leather, cloth, meat & fish, elemental, enchanting), picked up automatically from full scans, plus every reagent your recipes use.
- **Crafts:** everything your character's recipes make, with the margin over reagent cost now and with the best timing.

## Use

- `./install.sh` links this folder into WoW Forever's AddOns folder (once).
- Open each profession window once so it knows your recipes.
- Open the Auction House. The window opens on the **Now** tab and a scan runs:
  - a **full scan** if the 15-minute server cooldown allows it. If another addon (VendorPrinter) started one, that one is read instead.
  - otherwise a **quick scan** of just your tracked items (a few seconds, no cooldown), if the newest scan is over 45 minutes old.
  - anything you search for in the AH yourself is recorded too.
- Visit at different times of day and on different days. Patterns firm up after about two weeks.

### The window

| Tab | What it shows |
| --- | --- |
| **Now** | **Buy now:** fresh prices clearly below the item's 2-week typical (7% by default), or the time slot it's usually cheapest. **Sell now:** above typical, nobody selling, or its usual priciest time. **Craft and sell now:** your recipes that make money at current prices after the 5% AH cut. **Coming up (24 h):** items whose best buy or sell time starts within a day. |
| **Reagents** | Each reagent's typical price, its price now vs. typical, and its cheapest time of the week. |
| **Crafts** | Margin now, price now vs. typical, and the best time to sell. |
| **Patterns** | The same heatmap pooled over whole groups (all Herbs, all your Alchemy crafts...), which has the most data. |

Click an item for its **heatmap**: 7 days × six 4-hour blocks (your local time). Green cells are cheaper than usual (buy), red cells pricier (sell). Faded cells have no samples of their own and show the group's pattern. The yellow box marks the current time. Hover a cell for the expected price, sample count and supply. Below the heatmap: best buy/sell time and when the next one comes, cheapest and priciest day and hours, and for crafts the reagent breakdown and margins. Item tooltips get two lines with the same information.

## How it works

- **Samples.** One per item per hour at most: the cheapest unit price, the units listed, and (full scans only) the average price of the cheapest 20 units. "Not listed" is recorded too: no supply is a selling signal. History is kept 120 days (`/tides retention`), separately per realm and faction, saved as compact strings (a few hundred KB for hundreds of items).
- **Taking out the trend.** Prices drift (new phases, inflation), so averaging raw prices by weekday would mostly show the trend. Each sample is compared with the item's own baseline: the geometric mean of its prices within 3.5 days either side. That window is one full week, so the weekly pattern itself cancels out of the baseline. The index is `ln(price / baseline)`.
- **Day × time cells.** Indexes are grouped into 42 cells (day of week × 4-hour block) and the median is taken.
- **Sparse data.** You only scan when you're at the AH, so many cells are thin. Each item's cell is blended with its group's pattern, weighted by how many samples the item has in that cell (shrinkage). A new item follows its group; an item with lots of data follows itself. Confidence is low under 12 samples or 2 weeks, high at 40+ samples over 3+ weeks.
- **Crafting.** Reagent cost uses the cheapest alternative per slot: the fresh AH price (under 2 hours old) or else the typical one. With no AH price at all, it uses a vendor price recorded by VendorPrinter, if installed. Sale = price × average yield × 0.95. "Best timing" buys each reagent at its cheapest slot and sells at the craft's priciest slot.
- **Sharing the AH with other addons.** Search results come back on shared events with nothing saying who asked for them. So Auction Tides watches the AH requests themselves, and sends its quick scan only once nobody else has had a request out for 2.5 seconds. A batch that overlaps someone else's request is discarded and resent.

## Commands

| Command | What it does |
| --- | --- |
| `/tides` | Open or close the window (`/tides now`, `reagents`, `crafts` open a tab) |
| `/tides best` | What to buy, sell and craft now, and what's coming up, in chat |
| `/tides item <link>` | One item's best times, price now and craft margin |
| `/tides scan` | Quick scan of tracked items (AH open; run again to stop) |
| `/tides full` | Full AH scan (AH open, once per 15 min, shared with other addons) |
| `/tides watch <link>` / `unwatch` | Track any item by hand |
| `/tides ignore <link>` / `unignore` | Never record or show an item |
| `/tides autoscan`, `autofull`, `autoopen` `[on\|off]` | Quick scan / full scan / window when the AH opens (all on) |
| `/tides unlearned [on\|off]` | Also track crafts of recipes you haven't learned |
| `/tides threshold <buy%> [sell%]` | How far from typical counts as "buy/sell now" (default 7) |
| `/tides retention <days>` | History length (default 120, minimum 14) |
| `/tides tooltip [on\|off]`, `progress <milestones\|all\|off>` | Tooltip lines; chat progress during scans |
| `/tides stats`, `debug` | Data size and coverage; client and API check |
| `/tides reset confirm` | Delete this realm/faction's history |
| `/tides forget` | Forget this character's recipes (reopen professions to read them again) |
| `/tides log [n]`, `log level <debug\|info\|warn\|error>`, `log echo`, `log clear` | The action log (also in `WTF/Account/<ACCOUNT>/SavedVariables/AuctionTides.lua`) |

## Prior art

Similar ideas exist on CurseForge (AH Price Tracker, TreenAH, AuctionTrends, HarvestProfit, TokenTrend: weekday/hour grids, best sell times). Auction Tides differs in three ways. It takes the trend out before looking for weekly patterns. It borrows group patterns while an item's own data is thin. And it ties the timing to your recipes: what to buy now, what to craft now, and when to sell.
