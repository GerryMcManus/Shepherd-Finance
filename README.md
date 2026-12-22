<p align="center">
  <img src="Sources/Shepherd.png" alt="Shepherd Finance dog logo" width="148">
</p>
<h1 align="center">Shepherd Finance</h1>
<p align="center">A local-first macOS app for tracking cash flow, account balances, and investments.</p>

**Work in progress.** Shepherd Finance imports CSV exports, keeps a local encrypted ledger, and lets you ask questions about it using a local model. It has no bank login or automatic account sync. The security flow has not been independently audited. Start with fictional data.

## What works

| View | What you can do |
| --- | --- |
| Dashboard | Filter by date preset, custom range, or account to inspect recorded and historical net worth, monthly income vs. expenses, category drill-downs, savings rate, emergency runway, transfers, pending items, and balance exceptions. Set a checking or savings balance manually. |
| Transactions | Import bank and brokerage CSV files or a whole folder from one screen. Search by merchant or category. Select rows and choose **Set category…** to classify them. Choose **Review categories…** to check suggestions from the local AI model. |
| Portfolio | Import positions, refresh quotes, compare modeled returns with the S&P 500, and review risk, allocation and fund overlap across accounts. See the odds of your investments growing by an amount. |
| Analyst | Ask about spending, balances, runway or investments. Shepherd calculates common answers with the dashboard’s rules and shows the evidence. Other questions use one read-only query. Ask it to refile transactions or remember something, then approve the preview. Turn an answer into a report with charts, then save or export it. |
| Goals | Plan a savings target or a retirement date. See how often your plan works across many simulated futures, compare better and worse cases, and try a change without saving it. |
| Security | Export a password-protected backup of the database key. Recover a missing key from the lock screen. Manage memories, and review or undo category and transfer changes. |

## Shared financial calculations

Pure Swift financial calculation services (`Sources/Finance/`) provide deterministic `Decimal` calculations across recorded and historical net worth, posted movement, income, gross and net expenses, category drill-downs, operating surplus, operating savings rate, emergency runway, and portfolio summaries:

- **Units and currency safety**: Amounts keep full `Decimal` precision internally; display rounding helpers use 2 decimal places (`.bankers`) for currency, 2 decimal places (`.plain`) for percentages, and 1 decimal place (`.plain`) for runway months. Combined totals across mixed or unknown currencies are withheld with an explanation instead of assuming an exchange rate.
- **Dates and ledger days**: Scopes use inclusive local start and exclusive next-day end, preserving midnight-UTC imported ledger days (`00:00:00 UTC`) and end-of-day observations (`23:59:59 UTC`) across time zones, leap days, and daylight-saving transitions. Partial periods compare elapsed days against matching prior elapsed portions.
- **Net worth and history**: Assets minus liabilities are summed once using explicit debt sign normalization (preserving credit card overpayments, never double-negating signed debt, and never adding holdings on top of brokerage balances). Missing balances, unknown debt signs, stale observations (over 30 days by default), and inactive accounts are surfaced explicitly. Historical net worth never projects today’s balance backward when earlier observations are missing, and carries forward prior observations whenever an interval has an unresolved reconciliation discrepancy.
- **Cash flow, transfers, refunds, and pending**: Confirmed internal transfers and card payments (`isTransfer` or approved transfer candidates) are excluded from household income and expenses even across month boundaries while remaining inside per-account posted movement. Identified expense refunds offset expenses in the refund period while keeping gross purchases and refunds visible. Loan proceeds, principal repayments, and asset trades are separated from ordinary operating surplus, unclassified rows stay visible separately by default, and open pending outflows never double-count against matched postings.
- **Savings rate and runway**: Operating savings rate divides operating surplus by positive external income (preserving negative savings rates and marking nonpositive income or insufficient coverage unavailable). Emergency runway defaults to eligible active checking and savings balances divided by the 3-month average of net essential expenses over complete prior calendar months, explaining missing history, unknown essentials, or nonpositive denominators.

> **Dashboard integration:** `Dashboard` reads directly from `DashboardReport` and `FinancialMetricsService` so every metric, chart, coverage pill, and drill-down transaction list reflects the same deterministic calculations. Ask Shepherd uses the same services for its calculated answers.

### Categories

Income, expenses, savings rate and runway count categorized transactions only. Bank and posted activity imports keep the category column when the CSV has one. For everything else, choose **Transactions → Review categories…**. Shepherd groups the rows that need a category by merchant and suggests one for each. It uses how you filed that merchant before, then your saved memories, then the AI model on this Mac. Suggestions it is sure of start ticked. Payments to people, checks and unsupported transfers start unticked. Nothing changes until you choose **Apply**, and each category can be undone in **Security → Change history**. You can also check the categories your bank supplied. Without Ollama running, you can still choose categories in the same list.

You can also select rows in Transactions or in a dashboard drill-down and choose **Set category…**. You can include similar rows from the same merchant, and choose how a new category counts. Money coming in under a spending category counts as a refund. If pay is filed that way, or refunds exceed purchases, the dashboard and Ask Shepherd point it out so you can change it to **Income**. Setting a category marks the rows reviewed. Replacing a row during a later import keeps a category you reviewed.

An imported transfer or card payment label is not treated as confirmation, so those rows stay unclassified until you set the category or approve the match in Reconcile. An inflow with an unrecognized category also stays unclassified. Rows imported before categories were read need to be classified in the app, because importing the same file again skips them as duplicates.

**Set balance…** on the dashboard records today’s balance for a checking, savings, credit card or loan account, or adds a new one. For cards and loans, enter what you owe as a positive number, or use a minus sign if you overpaid. Shepherd subtracts what you owe from net worth. Credit limits, due dates and minimum payments are not tracked.

Recorded net worth and its chart hold the latest recorded balance. The dashboard shows how many later transactions are not included. Filtering to retirement, brokerage, card or loan accounts does not count them as emergency cash.

## Goals and scenarios

Open **Goals → New goal**, or tell Shepherd something like “I want to save $20,000 for a car by June 2030.” Nothing is saved until you choose **Save**.

### Can you afford it?

A savings goal needs the cost, the date, the accounts you’re starting from, how much you’ll add each month and where that money will be invested. You don’t enter returns, volatility or inflation. Shepherd works them out from your holdings and past markets, using the same method as **Growth odds**. If stocks are involved, import a stock history there first.

- **Odds**: a range, with the dates and share of your holdings behind it.
- **How it could turn out**: what you’d have in poor, middle and strong markets, and how far over or short of the cost that is.
- **What would it take?**: the monthly amount that reaches the cost in 50%, 70%, 80% and 90% of trials.
- **If you wait**: the odds one, two, three and five years later.
- **Where the new money goes**: the same plan with new money in your current mix, US stocks, Treasuries or cash. You can also pick a holding you own. For a fund you don’t own, choose the closest broad market.
- **In chat**: ask “If I invest $500 a month in stocks, can I afford a $60,000 car by December 2031?” or name a saved goal.

Your current holdings are never moved in the simulation. Bank accounts in the goal are counted with no growth or interest. At least one account needs imported positions. Taxes on selling are left out. Results are estimates, not promises or advice.

### Will your money last?

A retirement goal needs the month you retire, the month the money must last through, yearly spending, any other income, your accounts, how much you’ll add each month and where that goes. Shepherd works out the rest from your holdings and past markets, as it does for savings goals.

- **Odds**: how often every planned withdrawal is paid, as a range.
- **How it could turn out**: what you’d have at retirement, how long the money lasts and what is left, in poor, middle and strong markets. Everything is in today’s money.
- **What would it take?** and **What could you spend?**: the monthly saving, or the yearly spending, that lasts in 50%, 70%, 80% and 90% of trials.
- **If you retire later**: the odds one, two, three and five years later.
- **In chat**: ask “Am I on track for retirement?” or “What if I put $900 a month into stocks for retirement?”

Withdrawals come from every investment in proportion to its size, and the mix never changes. Moving to safer investments with age isn’t included. Type any pension or Social Security yourself as other income. Taxes and withdrawal rules are left out.

### Your own estimates

Any goal can add your own return, volatility and inflation under **Use my own estimates**. That shows this second result beside the first:

- **Result**: the share of trials that succeed, with what counts as success written beside it. A savings trial succeeds if the balance reaches the target at the end of the target month. A retirement trial succeeds if every planned withdrawal is paid in full through the last month.
- **Range**: the chart shows the middle result, the middle half of trials and the middle 8 in 10. Switch between future money and today’s money.
- **Cases**: the better and worse cases add points to your return and inflation. The starting values are examples you can edit.
- **Try a change**: compare a different contribution, date, amount, return, volatility or inflation with your saved plan. It isn’t saved.
- **In chat**: ask “Am I on track for my house goal?” or “What if I retire in 2050?” The numbers in a what-if come only from your words. The local model can choose a projection, but it never words one.

Each month’s return is random around your average, with the spread set by your volatility. Months don’t depend on each other, which leaves out long slumps and recoveries. With zero volatility, every trial matches the steady calculation. The same seed and inputs repeat the same result. Taxes, account rules and anything you haven’t entered are left out. Results are estimates from your assumptions, not promises, and running one never changes a recorded balance.

## Optional Gmail connection

Use the signed Mac app. **Security → Gmail** verifies a dedicated account using Google’s [desktop OAuth flow](https://developers.google.com/identity/protocols/oauth2/native-app). The [read-only permission](https://developers.google.com/workspace/gmail/api/auth/scopes) covers all mail in the selected account. Connecting verifies the profile email address. Mail is read only during inspection and user-requested sync. Background monitoring is off.

1. [Create a separate project](https://console.cloud.google.com/projectcreate) for Shepherd and [enable Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com) in that project.
2. Under [Google Auth Platform → Branding](https://console.cloud.google.com/auth/branding), select Get started, enter Shepherd Finance and your support and contact email, and select External for a personal Gmail account.
3. In [Audience](https://console.cloud.google.com/auth/audience) add the dedicated Gmail address as a test user. Under [Data Access](https://console.cloud.google.com/auth/scopes) add only `https://www.googleapis.com/auth/gmail.readonly`.
4. In [Clients](https://console.cloud.google.com/auth/clients) create a Desktop app client and download its JSON file. Keep the file private outside the project directory.
5. In Shepherd’s Security view enter the dedicated account’s primary email address and choose the JSON. Sign in to that same account in the browser, review the permission and return to Shepherd. Select **Check connection** to test token refresh.

The client configuration, email and refresh token are saved together in a separate device-only Keychain item. In [Testing mode](https://developers.google.com/identity/protocols/oauth2#expiration), Google normally expires this grant after seven days. Use Reconnect with the same JSON. Disconnect clears local credentials and requests revocation for the project. If you authorized the wrong account, or revocation failed, remove the grant from [Google Account connections](https://myaccount.google.com/connections).

## Inspect an account summary

Choose **Security → Gmail → Inspect account email**. The inspector requests headers for up to ten matches. Change the Gmail query or use **Recent mail** if the default search misses the summary. Selecting a message retrieves the full Gmail payload. The inspector displays plain text, strips HTML tags when needed, ignores attachments and does not load remote images. It does not persist the message body.

Review the sender, delivery date and original text. The sender field is unverified. Choose one existing checking or savings account, select the current balance if appropriate and mark dated amounts as money in or out. Repeat for another account as needed. Labels, dates and amounts are suggestions. Skip anything ambiguous. Only **Apply changes** writes to the ledger.

The parser recognizes US dollar amounts with cents and same-line dates such as 12/10/2026 or 2026-12-10. The balance guard compares Gmail delivery times for previously applied summaries per account. Check the actual statement date yourself, particularly for delayed mail or manual balance updates. Overlapping rows use date, description, original amount and occurrence within the message for duplicate detection. Changed descriptions and repeated identical purchases may need review.

## Sync transactions on demand

Open **Transactions → Sync Now** for initial setup, or use **Security → Gmail → Set up transaction sync** to change the rules. These optional mappings are kept alongside the grant in Keychain. Leave an institution off until ready. If upgrading from an issuer-specific rule, reselect the card and supply the domain. The card rule accepts the specified domain and its subdomains. Use the narrowest trusted domain. Disconnecting clears the settings.

- For account summaries, choose one checking or savings account. Use **Inspect email** to select a known single-account alert and **Use this sender for sync** to fill its address. Enter a distinctive account label copied from that message. Do not enable this rule for combined statements. Dated, single-amount rows require an explicit sign or clear debit or credit wording. Review skipped activity in the inspector.
- For purchase alerts, select a credit card, enter the authenticated sender domain (for example, `cards.example`) and the last four digits. The parser expects a purchase alert with one amount, card identifier and recognizable merchant. If there is no supported date, it uses the local delivery day. The first live alert still needs validation.

**Save settings** does not import. **Save & Sync Now** and subsequent **Transactions → Sync Now** searches cover the last 30 days of matching Gmail messages. The app checks Gmail authentication headers for aligned DKIM and DMARC passes. Unrecognized or conflicting messages are skipped. Review **Pending** for mistakes, especially after changing account mappings. No email summary balance is applied by sync.

## Pending transactions

The encrypted database can accept pending alerts through `AppState.ingestPending`. The inspector uses the same pending storage and reconciliation in an atomic write with any approved balance change. Use a stable source ID per account and a signed amount (negative for purchases). Convert local authorization dates with `PendingTransaction.ledgerDay` to match CSV calendar days.

Dashboard spending includes posted and pending outflows from checking, savings and credit cards, excluding marked transfers. Credits do not reduce this gross total. Account balances and posted cash flow exclude pending items. An unresolved posting and its pending alert can both contribute to spending until linked.

Open **Transactions → Pending** to review suggestions. Matching requires a unique pair on the same account, signed amount and merchant (ignoring case, spaces and punctuation), with a posting zero to seven days after authorization. At 14 days, even an exact match requires review. Linking or dismissing a pending item preserves the original posting and prevents the same alert from returning.

## Run on a Mac

Use macOS 14 or later and Xcode with Swift 6 and support for Xcode 16 project files.

1. Open **LocalFinanceApp.xcodeproj** in Xcode. Select **LocalFinanceApp** and **My Mac**. The package in the same directory is used for tests.
2. Set your signing team in a local file named `Config/Local.xcconfig`. Replace the placeholder below. If your team needs a different bundle ID for a new installation, add a unique `PRODUCT_BUNDLE_IDENTIFIER` in that same file. Git ignores this file.

   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   ```

3. Let Xcode resolve dependencies, then press **⌘R**. Choose **Unlock** and use Touch ID or your Mac password. A local ad hoc signature can cause Keychain error `-34018`.
4. To use Analyst, start [Ollama](https://ollama.com) on this Mac. If needed, install the initial default with `ollama pull qwen3.5:9b`. In **Analyst → Ask Shepherd**, choose an installed **Local model**. Shepherd remembers the choice on this Mac. Use **Refresh models** after starting Ollama or changing installed models. If the saved model is missing, select another or reinstall it. Shepherd never downloads or switches models automatically. If a larger model cannot load, free memory or select a smaller model.

Press **⌘Return** or **Ask**. The model shown with the answer handles SQL, any repair and the plain-English summary. Changing the picker affects the next question. Merchant classification keeps its separate `qwen3.5:9b` default. Choose **Fast**, **Balanced**, or **Deep Analysis** to set local context, timeout and idle-unload defaults for the selected model; these controls do not expand data access. Expand **Runtime controls and diagnostics** to edit those limits and an answer-voice preference. It reports loaded local-model memory when Ollama makes it available and clearly labels unavailable token metrics. Use **Stop** to cancel a slow question: the draft and selected model remain intact, and a late local reply is discarded.

**Talking with Shepherd.** Ask in your own words. The selected local model writes each reply, and Shepherd checks it before you see it. Try “How am I doing?”, “Anything I should look at?”, or follow up with “Why?”, “What about groceries?”, “Is that normal?” or “No, I meant October”. Greetings and questions about Shepherd itself don’t read your ledger. If your records can’t answer something, Shepherd says so. If a reply fails its checks twice, you see the standard answer with a note. Turn on **Brief answers** in model settings to always use the standard sentences.

**Calculated answers.** Questions about net worth, balances, transactions, spending, period comparisons, runway and the portfolio use the same Swift calculations as the dashboard. These answers are marked **Calculated by Shepherd**. **How this was calculated** shows the period, accounts, balance dates, formula, figures and anything missing or old. The model can choose a tool and words the reply. Shepherd checks its amounts, percentages, counts, dates and direction against the evidence. The model can still describe a correct figure clumsily, so open the details when it matters. With **Brief answers** on, the model adds at most one checked comment, and **Fast** mode skips it.

**Custom reads.** When no tool fits, the model writes one read-only query. The answer is labeled as a custom read, because its rules can differ from the dashboard. If the reply has a number that isn’t in the results, Shepherd asks for it again once, then shows the recorded results instead.

**Why did it change?** Ask “Why did my spending go up last month?” or “What made groceries jump in November?”. Shepherd compares the two periods, then breaks the largest changes down by category and merchant, and looks for one-off purchases. It says what spending would have been without them. Each step appears while it runs, with how many reads are left. **Calculated by Shepherd** lists every step with its figures, source transactions, any query and its assumptions. In Balanced and Deep Analysis the local model may ask for more reads, and Shepherd checks each one first. It can't repeat a read, look outside the compared months, or list every transaction. Its custom queries only see the purchases in those months. To read balances or investments, Shepherd asks first with **Allow once** or **Not now**. **Reads per answer** in model settings sets the limit (3, 8 or 16 by mode). If an answer stops at the limit, at the time limit, or when you press **Stop**, the finished steps are kept. Choose **Continue** to carry on without repeating them. Continue isn't offered once the ledger has changed. Use **Retry**.

**Full reviews.** Broad questions, such as whether to buy a second property, need your approval first. Shepherd shows what it would read, which accounts and which dates. Choose **Conduct full review**, **Use current overview** or **Cancel**. Approval covers that question once. It ends when the answer is ready, after 10 minutes, or when you stop, change threads, ask something else or quit. A new or changed account needs a new approval. Queries that combine transactions with holdings need the same approval, which the database checks before returning any rows. Reviews describe what is recorded and are not financial advice.

**Changes you approve.** Ask Shepherd to refile transactions, for example “Categorize Green Market as Groceries” or “Mark Zed Person as a transfer”. It shows every transaction, the old and new values, and the effect on spending or income. Nothing changes until you choose **Apply**. Replying “yes” in the chat does nothing. If the ledger changed after the preview, Shepherd refuses and offers **Update preview**. **Undo** restores the old values unless those transactions changed again. **Security → Change history** lists these changes and those made with **Set category…**. Shepherd can’t move money, make payments or trade.

**Reports.** Choose **Report** under an answer to see it with charts, tables, source dates and warnings. Point at a chart to read a value, or click to see the transactions behind it. Add “as a line chart” to your question, or pick a chart type in the report. **Save report** keeps a snapshot in the encrypted database. It doesn’t change when the ledger does, and it stays if you delete the chat. Find saved ones under **Reports**. **Export** makes a PDF, Excel workbook, CSV or Markdown file. You see a preview first and choose where to save it. Exported files are not encrypted. Answers from a custom query can’t become reports.

**Memories you approve.** Say “Remember that I’m paid on the 15th”, or add a memory under **Security → Memory**. Only saved memories are used, in every chat, until you stop using, delete or let them expire. If a new one may disagree with an old one, you choose which to keep. “Always categorize Green Market as Groceries” saves a merchant memory. It fills in that category in **Review categories…**, and you still approve the change. Shepherd refuses text that looks like a password or an account number. Deleting a chat offers to delete the memories that came from it.

The analyst sends your question, any saved memories and the approved schema to `127.0.0.1:11434`. A separate read-only SQLCipher connection allows one SELECT over approved fields in accounts, posted transactions, holdings and categories. Import source IDs, account links, private tables and schema inspection are excluded. A malformed query can get one repair with generic guidance. Stop interrupts a running ledger query.

Each read has a two-second budget and a five-million SQLite instruction budget, checked during execution. **View data** retains up to 500 complete rows within 128 KiB of JSON. If the result exceeds either limit, Shepherd labels it partial and skips the model summary. Ask for a total or narrow the date range. An unavailable value (NULL) is distinct from zero and from no matching rows.

For summaries, the selected local model receives the question, executed SQL and up to 50 whole rows within 8,000 bytes of JSON. Sampled summaries are labeled. These limits apply in every runtime mode. Check **View SQL** for filters and any model-selected LIMIT before relying on an answer.

Conversations and per-turn evidence (**View data** and **View SQL**) are saved in the encrypted database with your ledger, isolated per thread. Only memories you saved carry over to other chats. Use the **Conversations** sidebar (or sheet in narrow windows) to start a **New chat**, search, rename, delete, or **Retry** a turn. Follow-up questions resolve dates and filters within the active thread’s bounded context and ask for clarification when a purchase, period, or referent is ambiguous. When the ledger changes after a turn ran, Shepherd marks that turn as potentially stale until you retry it.

**Upgrading an existing installation?** Keep the original signing team and bundle identifier to preserve Keychain access. The app still uses the internal name `LocalFinanceApp` for its storage and key identity.

## Import a statement

- **Transactions → Import…** is the one place to import. Drop in CSV, TSV or TXT files or a folder, or choose them. You can also drop files on the Transactions page. Shepherd detects each file's format (**Bank**, **Posted activity**, **Brokerage**, **Brokerage positions** or **Investment trades**) and suggests its account from the file name, a linked brokerage number, or where earlier files with the same naming pattern went. Folders are read one level deep, and hidden files are ignored.
- **Check your import** lists every file with its account, date range and new, replaced and skipped counts. Change an account, rename a new one, or uncheck a file. When rows look like transactions you already have, one menu decides for all of them, and **Details** lets you decide row by row. **Details** also shows the first new rows, money in and out, and how signs were read. If a card file lists purchases as positive amounts, **Reverse amounts** corrects it. Files without an account and files Shepherd cannot read are left out.
- **Import** saves every checked file together, or nothing if one fails. Undo transaction imports from **Reconcile → Import History**. Only use posted transactions. Transaction imports leave existing balances unchanged. For an account the import creates, you can enter today’s balance, or what you owe on a card or loan. A positions file replaces that account's holdings and balance.
- **Transactions → Reconcile** reviews detected cross-account transfer and credit card payment candidates (including cross-month, competing, fee-adjusted, split, and one-sided items), lets you approve, reject, or undo transfer flags atomically while preserving prior flags, and lets you record dated balance observations (with explicit signed vs. positive-debt conventions) to compare opening balance plus posted movements against closing balance. Discrepancies stay visible without automatic balancing entries, pending transactions are excluded, and brokerage valuation changes are separated from cash flows.
- **Approve all** in Reconcile marks the obvious transfer matches together. A match is obvious when the amounts are equal, the dates are within five days and in the same month, only one pairing is possible, and both descriptions read like a transfer or payment. Zelle and Venmo rows, credit card purchases, and rows you gave a different category are never included. Everything else is listed under **Need a look**, and each approval can be undone on its own.
- **Inbox** is an optional folder at `~/Library/Application Support/LocalFinanceApp/Inbox/`. The app watches it after unlock, and the import screen offers to add the files it finds. Wait for each file to finish copying first. Original files stay in place and remain readable outside the encrypted database.
- **Portfolio → Import positions or trades** expects a complete USD Positions export. Select and verify each account separately. Import replaces its previous holdings and sets its balance to the sum of exported values, including cash positions. An incomplete export or omitted liabilities can make this differ from the brokerage balance.

If a file cannot be read, open **Set columns by hand** (or **Details** for other files), change the settings and choose **Read file again**. Enter an unfamiliar header name or a one-based column number such as `#3`. UTF-8 files may use commas, tabs, semicolons or pipes. For files without headers, turn on **No header** and map every required field by number. Skip any introductory rows. Use one account per file. Supply a date, a description and either a signed amount or separate **Money out** and **Money in** columns. For unsigned amounts, map a debit/credit indicator or reverse the sign for positive charges. Month-first dates and decimal points are the defaults. Settings apply to that file only.

For example, a fictional semicolon-separated export with day-first dates and decimal commas could contain

```text
Date;Payee;Money Out;Money In
23/04/2024;Example Café;8,50;
24/04/2024;Example Refund;;2,00
```

If you already have named institutions, pick the existing account when importing transactions. When importing from **Portfolio**, select the original **Local institution**. These labels come from your encrypted database.

## Measure returns from trade dates

1. Import current positions first. For each account, download completed activity as CSV from the broker’s account history. For older purchases, check your statements and individual purchase lots.
2. Open **Portfolio → Performance → Trade history**. Select the matching account and choose **Import activity CSV**. Include all buys, sales, cash distributions and their reinvestments. Review skipped rows before saving. Use **Add manually** for older trades, entering the total dollar amount including fees. A split adjustment takes the signed change in shares with no cash flow.
3. Choose **Refresh prices** to update values and expand older one-year caches. Click a holding to see its first purchase, return and purchase-day markers. Price and modeled performance charts offer 1M, 3M, 6M, 1Y, 2Y, 3Y, 5Y and 10Y. Personal returns use all saved trades, including those older than the price charts.

The portfolio import button recognizes both positions and activity. For multi-account CSV or tab-separated activity files, select each matching USD account and import its rows separately. Cash sweeps and deposits are excluded from investment returns. It uses Trade Date if present, otherwise Run Date or Date. It also reads Action, Symbol, Quantity, Amount ($) or Amount, and Account Number when supplied. Check run dates against confirmations if processing dates differ from trade dates. Repeat downloads are matched by account, ticker, date, action, share count and amount, preserving identical fills within a file. Positions imports preserve history. The separate Transactions importer lacks share details, so import activity again here if needed. This adds no ledger transactions.

**Your investment return** measures the selected securities, including closed positions. Gain equals ending values plus sales and distributions less buys and reinvestments. The annualized [money-weighted return (XIRR)](https://support.microsoft.com/en-us/excel/functions/xirr-function) uses dated flows and a 365-day year. Remaining positions use their quote dates or the dates their snapshots were imported. Import current snapshots promptly. Cash balances and account transfers are outside this calculation, so the result may differ from the broker’s whole-account performance. A share mismatch blocks the result. Missing dividends or omitted closed positions can still affect it. Review any skipped activity, transfers or corporate actions. Historical risk and benchmark charts continue to model current holdings separately.

## Analyze a portfolio

Choose one account or **All accounts**. **Refresh prices** previews the symbols before contacting any provider. A one-time refresh sends tickers to Yahoo Finance for quotes and up to ten years of daily adjusted prices, and to [TickerInside](https://tickerinside.com/api/) for classifications and fund disclosures. Yahoo also receives the [S&P 500 Total Return Index](https://finance.yahoo.com/quote/%5ESP500TR/) symbol. The requests omit account details, quantities, balances and basis. Ticker lists can still reveal investments. Optional live updates fetch Yahoo prices every five minutes while active and stop on leaving Portfolio, switching accounts or importing positions.

- **Holdings** uses USD quotes times reported shares. Cash, missing quantities and unsupported positions retain their import values. Click a symbol for adjusted price history. Unrealized gain subtracts total basis only on rows with known basis and value. The percentage uses those rows’ combined basis when positive.
- **Performance** models buying the current weights at the start of the selected period, reinvesting distributions and leaving cash flat. Chart dates use common trading days and may cover less than the selected range. The model requires history for every noncash position with value. The separate recorded chart keeps one balance per account per import day (New York time), starting with imports made after this upgrade. It carries the last balance forward and includes deposits and withdrawals.
- **Risk** uses modeled returns. Maximum drawdown is the largest decline from a prior peak. Beta divides portfolio/index covariance by index variance. Annualized volatility is the sample standard deviation of daily returns times √252. Beta, volatility and the score require 20 matched daily returns. Shepherd’s descriptive 0–100 score gives up to 50 points each for volatility and absolute drawdown, rising linearly to 40% and 50% respectively. This custom scale does not predict future losses.
- **Allocation** groups stocks by sector and shows ETFs and mutual funds separately. Select a slice or category name for a second chart ranked by market value across selected accounts. Cash and fixed income are excluded from these charts. Expand **Sector exposure including funds** for the full portfolio breakdown. Edit **Classes & targets** to override classes by symbol and set one target mix totaling 100% for all selections. Drift is current minus target in percentage points. Allocation and return modeling require nonnegative values and a positive total.
- **Overlap** adds the smaller reported weight of each shared position for every pair of distinct funds. The same fund held in several accounts counts once. Check the disclosure dates and coverage before comparing funds. Partial or differently dated filings can understate overlap. Sector and overlap calculations use [TickerInside data](https://tickerinside.com/api/) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), aggregated locally. Expand the data sources in the app for individual links.
- **Growth odds** estimates how often your investments would grow by an amount, or reach a total, by a date. It resamples 12-month runs of past monthly returns and shows the odds as a range, with the dates and share of the portfolio behind it. It also compares calmer and riskier mixes and your saved target, and shows the damage a 2008-style fall, 1970s-style inflation or a lost decade would do. Results are estimates, not promises or advice. The method has done badly on past bond and cash returns. Taxes and fees are left out.

Growth odds needs decades of stock returns. Bond, cash and inflation history is included, but no suitable stock source allows it. Import the monthly Fama/French 3 Factors CSV from the [Kenneth French Data Library](https://mba.tuck.dartmouth.edu/pages/faculty/ken.french/data_library.html), or any CSV with the columns `month,return_percent` or `month,total_return_index`, dividends included. You can type an average stock return instead. See [the data record](Documentation/MARKET_DATA.md) for sources and terms.

Quotes may be delayed, and Yahoo’s chart endpoint is unofficial. A failed refresh can leave cached values in use. Check the quote date and coverage. The encrypted cache stays separate from the brokerage snapshots, so Dashboard and Analyst still use imported balances and holdings. The app makes no requests to market providers on unlock or import.

## Sharing examples

Use fictional transactions and generic format names in issues, test files, and screenshots. Keep statements and institution mappings outside the checkout. Review all branches, tags, release attachments, and build logs for identifying details before publishing. A later edit leaves earlier commits readable.

## Storage and recovery

The SwiftUI app uses GRDB with SQLCipher to store `finance.sqlite` under `~/Library/Application Support/LocalFinanceApp/`. A random database key is stored in the macOS Keychain with a user-presence requirement. The current build runs without App Sandbox and stays unlocked until you quit it.

1. After unlocking, open **Security** and choose a backup password of at least 16 characters. Save the encrypted key file separately and retain the password.
2. Back up the database separately with the app closed, including any associated SQLite journal or WAL files. The key backup contains no transactions.
3. To recover a missing Keychain item, restore the database first. Choose **Recover database key** on the lock screen and select the corresponding backup. Recovery checks the key against the restored database and refuses to overwrite an existing Keychain item.

If you lose the original key and cannot decrypt a matching key backup, the database cannot be recovered. Keep original statements, databases, key backups, and private signing settings outside the repository.

## Tests

Run `swift test --build-system native` from the project root on macOS. The suite uses temporary databases, fictional CSV fixtures, and a mock analyst. It covers import validation, repeat imports, rollback, Inbox events, encrypted persistence, recovery key checks, backup tampering, read-only queries, change approval and undo, memories, goal projections, and growth odds.

To check an installed local model with a fictional account, run `TEST_LOCAL_QWEN=1 TEST_QWEN_MODEL=qwen3.5:9b swift test --build-system native --filter AnalystTests.testLocalQwenWithSyntheticAccount`. Substitute the exact installed tag to check another model.

Portfolio tests use synthetic data by default. Run `SHEPHERD_MARKET_SMOKE=1 swift test --build-system native --filter MarketDataTests` to check the providers with your own comma-separated `SHEPHERD_MARKET_SYMBOLS` (two overlapping funds first, then equities).

Before a release candidate, run `bash scripts/verify-release.sh`. It fails if this Mac has no valid signing identity, builds the Release app with normal signing enabled, rejects ad hoc signatures, and verifies the resulting bundle with `codesign`. Keep the resulting app with `KEEP_BUILD_ARTIFACTS=1` and perform the printed Unlock/reject/relaunch check; macOS user-presence prompts require a person and cannot be meaningfully automated. For a distribution-signed artifact, add `VERIFY_GATEKEEPER=1` to run the Gatekeeper assessment.

## Before committing

Run `git config --local core.hooksPath .githooks` once per clone. The hook needs Python 3 and checks staged files locally for private exports, key files and common credential patterns. Run `python3 scripts/scan_secrets.py --worktree` to include unstaged and untracked files that Git does not ignore. Run `python3 scripts/test_secret_hook.py` to test the hook in a temporary repository.

Review the staged diff too. Pattern checks can miss sensitive data and do not inspect earlier commits. Keep local credentials and real statements outside version control.
