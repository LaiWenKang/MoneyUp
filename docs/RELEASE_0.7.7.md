# MoneyUp 0.7.7 · Singapore and Malaysia

## Delivery plan

1. Accept statements from any bank in either market through a common CSV contract. Read supported text PDF rows on device. Add PayNow, SGQR and FAST to the existing DuitNow and bank transfer review.
2. Reconcile one account at a time. Show missing entries, possible repeats, amount discrepancies and skipped rows. Prepare a single editable entry only on request. Keep saving explicit.
3. Use the same review for Shortcuts, private suggestions and receipt scans. Add payday guidance, a monthly comparison, review prompts and accessible motion.
4. Verify with fictitious MYR and SGD fixtures, architecture checks, iOS tests and release checks. Ship through the existing manual release process after review.

## What coverage means

No bank allowlist. A bank or digital bank can be used with a compatible export, including a locally reformatted file. Header variants and payment rails are format support. They do not establish compatibility with every proprietary export, app version, language or PDF layout. There is no live sync, credential collection, notification scraping or background posting.

Use one account and currency per file. If the CSV header is unfamiliar, choose the columns on device. A title page, multiple tables in one file or nonstandard date and amount formats can still require local conversion. Prefer UTF-8 CSV with Date,Description,Debit,Credit,Currency or Date,Description,Amount,Currency. Use YYYY-MM-DD or day first dates with a four digit year. Signed negative amounts and debits decrease the account. Positive amounts and credits increase it. Use DR/CR or explicit signs on a text PDF. Check sign conventions, posting dates, foreign transactions, transfers and refunds. Do not include account numbers or private identifiers in descriptions.

## Review and automation

Open Today → Weekly review & bills → Bank reconciliation. Missing refers to an unmatched statement row in the selected account on the attributed financial day. A likely match also needs the same signed amount and normalized merchant. Nothing is silently merged or written. Review individual drafts before saving. The existing general import tool remains available for batch import. Hidden amounts suppress preview details and creation actions until revealed.

### Native sharing

Open MoneyUp and unlock the book once so the app can prepare its public
recipient key. In a bank app or Photos choose Share → MoneyUp on one image,
one unencrypted PDF page, or payment text. Review the proposed amount and
choose Add to MoneyUp inbox. Open the unlocked app within 24 hours and tap
the shared payment banner. If amounts are hidden, use the eye in the
review sheet before choosing an account. With amounts shown, one merchant
payment with a unique eligible account and no recent matching purchase
opens Quick Log directly. Multiple accounts and personal transfers need a
choice. Check the date, category and amount, then save. Cancel keeps the
draft. The extension cannot read the journal, initiate payments, launch the
containing app on demand or write expenses without review.

Release checks include the embedded share target, signature and App Group.
Before distribution confirm the new App ID in docs/APPLE_SETUP.md. Verify
actual bank share availability and discoverability on a device with a test
account. Check both languages, lock/unlock, cancellation, repeated taps,
wrong currencies, completed vs pending, encrypted PDF rejection and expiry.

### Optional Shortcuts

For an optional iOS Share Sheet shortcut, receive images, extract text on the device, and keep the actual rail, status (including any warning), labelled amount, merchant and date. Add a Text action with BANK alone on line one. Send that text to MoneyUp’s Log with words. Do not supply full alerts, credentials, balances, codes or identifiers. The receipt review declines unknown or possibly truncated input. Set personal reminders via Shortcuts when leaving a bank app or receiving a filtered message. A trigger cannot establish payment status.

An illustrative Shortcuts payload follows.

    BANK
    SGQR
    Payment successful
    Merchant: Example Tea
    Amount: SGD 4.50

The monthly view compares attributed transactions through the current day with the corresponding portion of the previous month. It caps the previous window at month end. Review flags are in-app only. The next-income card assumes zero reserve and opens an editable estimate. A savings completion estimate appears for a continuing goal with a full trailing month of positive net contributions.

## Direct access assessment

[SGFinDex](https://www.sgfindex.gov.sg/about-us) documents participating institutions and consent. [BNM Open Finance](https://www.bnm.gov.my/documents/20124/938039/pd-openfinance-nov26.pdf) defines the obligations of participants. Neither establishes access for MoneyUp to every account or a real-time payment feed. Before a connector ships, confirm participant eligibility, bank coverage, transaction scope and freshness, consent, revocation, incident handling and deletion with each provider. [DuitNow QR](https://paynet.my/personal-solutions/duitnow-qr.html) identifies a payment method. [MAE receipt sharing](https://www.maybank2u.com.my/maybank2u/malaysia/en/personal/frequent_queries/mae-app/share-receipt.page) is a user-initiated source.


## Daily use and regression checks

- Today can lead with the daily share of pinned flexible budgets. Missing or
  hidden guidance, fixed commitments, exhausted categories and inconsistent
  spreads fall back to the month. Mixed currencies never form a total.
- A flexible category at 90% or more but below its limit gets a quiet warning
  if it is at least ten percentage points ahead of the calendar. The notice
  obeys privacy and guidance settings. Private insights surface possible
  duplicates, price increases and unusual spending in that order.
- Select a currency in a multi-currency monthly review. Totals, category
  comparisons and duplicate counts follow the same currency without conversion.
- The inbox offers a usual account only after at least two separate recent
  expenses with the same merchant and currency agree on a single eligible
  account. Only the local recent cache is examined, capped at 200 entries and
  90 days for suggestions. A matching day and amount triggers a review instead.
  The existing full indexed duplicate check still runs at save.
- Retry a failed inbox read without sharing again. A failed cleanup keeps the
  affected ID out of the current review until removal succeeds. On a signed
  device verify interruption after save, lock, expiry, restore and relaunch.
- After saving, Undo and Close stay visible. More reveals Edit, eligible
  favourite creation and budget impact. The six-second timer pauses during
  interaction. Verify the next amount survives Undo on the small-screen journey.
