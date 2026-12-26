# Family Finance · QA checklist

Test on the phone (APK), signed in as your own account. Work top to bottom —
later sections use the data created earlier.

**How to report:** note the ID (A3, D7…), what you expected, what happened, and
a screenshot if it looks wrong. "Pass" for the rest is enough.

**Not bugs** (by design):
- Transactions are never edited or deleted, only reversed. The original stays.
- Goal contributions are recorded against the goal only. They do not change any
  account balance and do not create a transaction.
- A payment from a bank account to a credit card is a transfer, not an expense.
- Amounts are not converted between currencies in reports; each currency is
  totalled separately.

---

## A. Start-up and sign-in

- [ ] **A1** App opens, shows the sign-in screen, gradient background, no flash of white.
- [ ] **A2** Wrong password gives a clear message, not a crash.
- [ ] **A3** Correct password signs in and lands on the dashboard.
- [ ] **A4** Close the app from recents, reopen → still signed in.
- [ ] **A5** Settings → App lock → turn on, set a PIN. Close, reopen → asks for the PIN.
- [ ] **A6** Wrong PIN refuses; correct PIN opens. Enter two wrong PINs, close the app fully, reopen: the tries left carry on from there.
- [ ] **A7** Leave the app for a few minutes, come back → asks for the PIN again.
- [ ] Settings → App lock → **Unlock with fingerprint** on. Lock, reopen → the prompt opens the app; "Use PIN" goes back to the keypad.
- [ ] Add a new fingerprint in the phone's settings → the app asks for the PIN and turns fingerprint unlock off.
- [ ] Notifications → **Remind me on this phone** on, allow it, **Try it** → a notification shows. With a bill due tomorrow, one shows around the chosen hour, also after a phone restart.
- [ ] **A8** Rotate the phone on the dashboard → layout adapts, nothing cut off.

## B. Accounts

- [ ] **B1** Add a **bank** account with an opening balance. It appears with the right balance.
- [ ] **B2** Add a **cash** account with 0 opening balance.
- [ ] **B3** Add a **wallet** account.
- [ ] **B4** Add a **credit card**: credit limit, statement day, due day, last four digits.
- [ ] **B5** The card tile shows Outstanding, Available credit, Credit limit and a usage bar.
- [ ] **B6** Add a **loan** (principal, rate, EMI, start date).
- [ ] **B7** Add an **investment** account.
- [ ] **B8** Edit an account name → saves, and the change shows everywhere.
- [ ] **B9** Dashboard shows only everyday accounts (bank, cash, wallet, cards) with "N more accounts · View all".
- [ ] **B10** "View all" opens the Accounts screen with every account.
- [ ] **B11** Search and the Account type filter both work.

## C. Transactions

- [ ] **C1** Add an **expense** from the bank account → balance drops by that amount.
- [ ] **C2** Add an **income** → balance rises.
- [ ] **C3** Add a **transfer** bank → cash → first drops, second rises, and it is not counted as spending.
- [ ] **C4** Add an expense on the **credit card** → outstanding rises, available credit falls.
- [ ] **C5** Pay the card from the bank (transfer) → card outstanding falls, bank falls, Spent this month does **not** rise.
- [ ] **C6** Reverse a transaction → a reversal entry appears, both are marked, balances return to where they were.
- [ ] **C7** A reversed transaction is excluded from Spent this month and from Reports.
- [ ] **C8** Add a transaction with a very long description → it cuts off cleanly with "…" everywhere it appears.
- [ ] **C9** Add a transaction dated last month → it lands in the right month in Reports, not in this month.
- [ ] **C10** Add an amount with paise (e.g. 1234.56) → shown as ₹1,234.56 with Indian grouping.

## D. Bill scan (phone only)

- [ ] **D1** Add transaction → scan a paper bill with the camera. The camera opens.
- [ ] **D2** It reads an amount and a date from a clear bill.
- [ ] **D3** You can correct what it read before saving.
- [ ] **D4** A blurry or non-bill photo fails politely, no crash.
- [ ] **D5** Denying the camera permission shows a message rather than a blank screen.

## E. Statement import

- [ ] **E1** Import a bank CSV → rows are listed for review.
- [ ] **E2** Tick and untick rows; only ticked ones import.
- [ ] **E3** Import the same file twice → duplicates are flagged, not silently doubled.
- [ ] **E4** Categories are suggested from the description where a rule matches.
- [ ] **E5** Imported transactions appear with the right dates and signs.

## F. Budget

- [ ] **F1** Add a budget for a category → it shows with a progress bar.
- [ ] **F2** Spend against that category → Spent and Remaining update.
- [ ] **F3** Spend past the limit → it turns "Over budget" and the Over by figure is right.
- [ ] **F4** The pace line ("At this pace you will spend…") appears mid-month and reads sensibly.
- [ ] **F5** Copy last month → budgets are copied, not duplicated.
- [ ] **F6** Set expected income → "unplanned" figure is income minus budgets.
- [ ] **F7** Turn on rollover for a category → next month shows the carried amount.
- [ ] **F8** "Spending without a budget" lists categories you spent on with no budget.

## G. Recurring

- [ ] **G1** Add a monthly **rent** that posts automatically.
- [ ] **G2** Add a monthly **salary** (income).
- [ ] **G3** Add an **EMI** linked to the loan.
- [ ] **G4** Add a **SIP** as a transfer to the investment account.
- [ ] **G5** Items due today appear under "Due now" with the right status pill.
- [ ] **G6** Confirm a due item → the transaction is created with the right date and amount.
- [ ] **G7** Skip an occurrence → no transaction, and the next date moves on.
- [ ] **G8** Stop an item → it moves to "Stopped or finished" and stops posting.
- [ ] **G9** Automatic items post on their own when you open the app after the due date.

## H. Credit card statements

- [ ] **H1** Open the card → Statements. The overview card shows Amount due, Due date, Limit used, Total limit.
- [ ] **H2** The "Recent transactions" tab lists card spending.
- [ ] **H3** The "Statement" tab lists statements with their periods.
- [ ] **H4** Record a payment against a statement → the amount due falls.
- [ ] **H5** Overdue statements show the red Overdue pill.
- [ ] **H6** Utilisation above 100% is shown truthfully as a number, with the bar full.

## I. Loans

- [ ] **I1** Loans screen totals: You owe, Paid, Remaining.
- [ ] **I2** Record a payment → outstanding falls, and principal/interest split looks right.
- [ ] **I3** Loan details → the repayment schedule table is readable, the rows line up.
- [ ] **I4** A fully repaid loan is marked closed and leaves the active total.

## J. Investments

- [ ] **J1** Add an investment (name, type, institution, amount invested).
- [ ] **J2** Update value → Worth now, Gain or loss and the return percentage change.
- [ ] **J3** Invest more / Withdraw → Put in and Taken out update.
- [ ] **J4** With a value older than a month, the stale note shows in red.
- [ ] **J5** Yearly return (XIRR) appears once there is a month between money in and the value date.
- [ ] **J6** A mutual fund with a scheme code picks up its NAV automatically.
- [ ] **J7** Details dialog → value history table, delete a value, Mark closed, Edit.
- [ ] **J8** Add dialog with a blank name shows the error immediately, without scrolling.

## K. Goals and milestones

- [ ] **K1** Create a goal with a target and date.
- [ ] **K2** Add a contribution → Saved rises, "Still needed" falls, bar moves.
- [ ] **K3** Account balances do **not** change (expected).
- [ ] **K4** Add a milestone → shows Pending, then Reached once saved passes it.
- [ ] **K5** Pause a goal → marked paused and excluded from active totals.
- [ ] **K6** Reaching the target shows the goal as completed.

## L. Reports and the other views

Cross-check the same month across screens — the numbers must agree.

- [ ] **L1** Dashboard "Money in / Money out" matches Reports Total income / Total expenses.
- [ ] **L2** Cash Flow totals match Reports for the same period.
- [ ] **L3** Balance Sheet: Total assets − Total liabilities = Net worth, and matches the dashboard.
- [ ] **L4** Net Worth "Today" row matches the Balance Sheet.
- [ ] **L5** Yearly Trends: the 12 months add up to the yearly totals.
- [ ] **L6** Safe to spend = money in your spendable accounts − bills still to come.
- [ ] **L7** The forecast chart line steps down on bill dates; hovering or tapping shows that day.
- [ ] **L8** The spending chart on the dashboard: tap a bar → date and amount appear.
- [ ] **L9** The category flow chart: tap a ribbon → it highlights and shows the amount and share.
- [ ] **L10** Switch the reporting currency → figures change, nothing shows a wrong symbol.
- [ ] **L11** A month with no data shows an empty state, not a crash or a blank screen.

## M. Categories and reminders

- [ ] **M1** Add the default categories.
- [ ] **M2** Hide a category → it disappears from new transaction pickers but stays on old transactions.
- [ ] **M3** Show it again → it comes back.
- [ ] **M4** Reminders lists what is due, with Overdue / Due soon / Later counts matching the list.

## N. Settings and account

- [ ] **N1** Change your display name → saves and shows in the account menu.
- [ ] **N2** Change the household name → updates in the title bar.
- [ ] **N3** Change the base currency → new transactions default to it.
- [ ] **N4** Sign out → back to sign-in. Sign in again → data is all there.

## O. Family workspace and sharing (do this with the second account)

- [ ] **O1** Create a Family Workspace from the ⋮ menu.
- [ ] **O2** Invite the second user by email → "Invite ready"; Send message opens the share menu with their email in the text.
- [ ] **O3** On the other phone, sign in with that email → Home shows the invite; Join opens the family workspace. Decline removes it.
- [ ] The invited person also gets an email, with "Invite emailed" shown to you.
- [ ] Both phones open on the family workspace: an expense added on one shows on the other's Home within a few seconds. A private account's entries do not cause anything on the other phone.
- [ ] After `tools/announce_release.sql` with a higher number, Home shows "Version ... is ready"; Update opens the link; Later hides it.
- [ ] **O4** A shared account added by you is visible to them.
- [ ] **O5** **Your personal accounts are NOT visible to them** — check carefully.
- [ ] **O6** Their personal accounts are not visible to you.
- [ ] **O7** A member (not admin) cannot create shared accounts; the message says so.
- [ ] **O8** Switching workspaces changes every screen's figures consistently.

## P. Rough edges

- [ ] **P1** Turn on airplane mode and try to save something → a clear error, no crash, no silent loss.
- [ ] **P2** Come back online → the app recovers after a refresh.
- [ ] **P3** Pull to refresh on the dashboard updates the figures.
- [ ] **P4** Enter 0 or a negative amount → rejected with a message.
- [ ] **P5** Enter a very large amount (e.g. 99,99,99,999) → stored and displayed correctly, no overflow.
- [ ] **P6** Phone back button never leaves you on a blank screen.
- [ ] **P7** Leave the app open for ten minutes, come back → it still works (session refresh).
- [ ] **P8** Text stays inside its box on every screen you visit (no overflow stripes).

## Family controls and goal undo

- [ ] Goals → open a goal → History → undo on a "moved" contribution: the goal goes down and the transfer is reversed.
- [ ] Family workspace → Members: tap a role to change it; cancel a waiting invite; a member sees the list and can leave.
- [ ] Home opens quickly after closing the app fully (figures kept encrypted on the phone).
- [ ] Account menu → Speed check lists any "problem:" lines. Send them along when something looks wrong.
- [ ] Web, after a deploy: sign in, open Home, Investments and a PDF bill. A blank page means the security policy blocked something; the browser console names it.

## Adding without a connection

- [ ] Airplane mode on, app already opened once today: add an expense → "Kept on this phone"; Home shows "1 entry not saved yet"; balances unchanged.
- [ ] Close the app fully and reopen it, still in airplane mode → the entry is still listed.
- [ ] Airplane mode off → within a minute it is saved, exactly once, and the balance changes.
- [ ] Offline, add an expense larger than the account holds, then go online → it says "Not accepted" with the reason; Remove works.
- [ ] Offline, add one, sign out, go online, sign in again → it is saved.

## Credit card EMIs

- [ ] Loans → + → **Credit card EMI** → Choose file (Excel, PDF or screenshots) → name, months billed, amount left and next month match the bank.
- [ ] Loans → + → **Bank or finance loan** → Choose file with a repayment schedule (Excel, CSV and PDF) → amount, rate, months left, EMI and next date match the bank.
- [ ] A PDF with a password asks for it; Cancel goes back to the form. A scanned PDF, a photo and two overlapping screenshots are read with ML Kit, also in flight mode.
- [ ] "I lent" and "Borrowed from someone" → a file fills in the amount, the rate and what is still owed.
- [ ] On the first EMI date: the loan shows "Check and add"; adding puts principal, interest and GST on the card, dated that day.
- [ ] The next month is added by itself when the app is opened; opening it on two phones adds it once.
- [ ] Correct a billed month's GST → the card and its statement follow.
- [ ] Pay the card bill → the month shows "Card bill paid" and the EMI's balance does not change.
- [ ] Import the card's statement file → the EMI lines show as already in the app.
