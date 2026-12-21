# MoneyUp 0.7.7 · Singapore and Malaysia

## Delivery plan

1. Accept statements from any bank in either market through a common CSV contract. Read supported text PDF rows on device. Add PayNow, SGQR and FAST to the existing DuitNow and bank transfer review.
2. Reconcile one account at a time. Show missing entries, possible repeats, amount discrepancies and skipped rows. Prepare a single editable entry only on request. Keep saving explicit.
3. Use the same review for Shortcuts, private suggestions and receipt scans. Add payday guidance, a monthly comparison, review prompts and accessible motion.
4. Verify with fictitious MYR and SGD fixtures, architecture checks, iOS tests and release checks. Ship through the existing manual release process after review.

## What coverage means

No bank allowlist. A bank or digital bank can be used with a compatible export, including a locally reformatted file. Header variants and payment rails are format support. They do not establish compatibility with every proprietary export, app version, language or PDF layout. There is no live sync, credential collection, notification scraping or background posting.

Use one account and currency per file. Prefer UTF-8 CSV with Date,Description,Debit,Credit,Currency or Date,Description,Amount,Currency. Use YYYY-MM-DD or day first dates with a four digit year. Signed negative amounts and debits decrease the account. Positive amounts and credits increase it. Use DR/CR or explicit signs on a text PDF. Check sign conventions, posting dates, foreign transactions, transfers and refunds. Do not include account numbers or private identifiers in descriptions.

## Direct access assessment

[SGFinDex](https://www.sgfindex.gov.sg/about-us) documents participating institutions and consent. [BNM Open Finance](https://www.bnm.gov.my/documents/20124/938039/pd-openfinance-nov26.pdf) defines the obligations of participants. Neither establishes access for MoneyUp to every account or a real-time payment feed. Before a connector ships, confirm participant eligibility, bank coverage, transaction scope and freshness, consent, revocation, incident handling and deletion with each provider. [DuitNow QR](https://paynet.my/personal-solutions/duitnow-qr.html) identifies a payment method. [MAE receipt sharing](https://www.maybank2u.com.my/maybank2u/malaysia/en/personal/frequent_queries/mae-app/share-receipt.page) is a user-initiated source.
