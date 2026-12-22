# Public payment screen tests

These examples come from published educational material. They show screen layouts and do not prove settlement or represent live customer payments. They do not establish support for a bank's current app, exported receipt PDF or every export from that bank.

## Sample index

For Singapore the [Digital for Life online banking guide](https://www.digitalforlife.gov.sg/api/media/89000ea4-240a-48cf-8c7c-6e307e1f8ab9/Online-Banking.pdf) includes phone screens inside a multi-panel PDF. Page numbers below count from the first PDF page, including the cover. The test extracts individual embedded phone images.

| Source | Completion for manual review | Screen to reject |
| --- | --- | --- |
| PayNow simulator | Page 14 step 6, SGD 50.00 | Page 14 amount entry |
| DBS digibank | Page 27 step 13, SGD 10.00 | Page 27 step 12, Review Transfer |
| OCBC | Page 43 step 10, SGD 50.00 | Page 43 step 9, Confirm Transfer |
| UOB TMRW | Page 59 step 12, SGD 20.00 | Page 58, Review and confirm |
| Maybank Singapore | None | [Confirm](https://www.maybank2u.com.sg/iwov-resources/sg/images/eservices/paynow-send-1k-6.png) and [Malaysia exchange quote](https://www.maybank2u.com.sg/iwov-resources/sg/images/crossborder/paynow-overseas/step5.png) |
| Maybank MAE Malaysia | [SoyaCincau eMADANI walkthrough](https://soyacincau.com/2023/12/22/claim-your-rm100-emadani-with-the-maybank-mae-app-and-spend-it-at-over-700000-merchants-nationwide/), fourth panel of “Customer scans the merchant’s QR code”, RM 10.00 | None |
| CIMB OCTO Malaysia | [CIMB Clicks guide](https://www.cimbclicks.com.my/app-handy-tips.html), [transaction summary](https://www.cimbclicks.com.my/assets/images/octoapp-fav-ack.png), MYR 90.10 | None |
| HSBC Malaysia | [DuitNow QR completion](https://www.hsbc.com.my/content/dam/hsbc/my/images/ways-to-bank/screenshots/step-5-5-dcm-42489.jpg), 38.00 MYR | [Transfer review](https://www.hsbc.com.my/content/dam/hsbc/my/images/ways-to-bank/screenshots/22354-duitnow-step9-1600x900.jpg) |

## How to reproduce

The standard Share tests use minimal, anonymized transcriptions in [PublicBankReceiptTests.swift](../Tests/MoneyUpAppTests/PublicBankReceiptTests.swift). They verify all seven amounts and currencies, the seven incomplete screens, alternate OCR line breaks, mixed currencies, conflicting statuses, incomplete scans and low confidence. Unlabelled names and transfers must never become automatic expenses. Each accepted image needs explicit review.

To replay original images, manually run **Release QA on a short screen** with **public_receipts** enabled. The extra job is separate from the offline suite and does not upload original screens or OCR text. It uses curl, SHA-256 checks, Poppler and sips on the Mac runner. It stages only the individual panels in the test target. The share reader runs under the extension's OCR resolution limit. Source updates require review before changing the pinned checksums.

The optional job reports an outcome for each image. An accepted amount or currency must match exactly, an accepted name is a failure, and no unfinished screen may become a draft. A missing or changed source is excluded before decoding and reported as unavailable. The local staging script requires every source by default. The hosted measurement explicitly requests available samples, requires at least one completed payment screen, and requires recognition of at least one completion per available currency. Read the individual missed and unreadable counts before assessing recognition. A successful safety check alone does not imply every screenshot was read.

The staging script also runs on Linux with ImageMagick in place of sips. For an independent local OCR check, run the following against a new output path.

```sh
bash Scripts/prepare_public_receipts.sh /path/to/new-sample-directory
tesseract /path/to/new-sample-directory/dbs.png stdout --psm 6
```

Use page segmentation modes 3 and 6 separately on each completion. Preserve each mode's output without filling in missing text. The illustrative source material may contain identifiers. Keep it out of version control, CI artifacts and diagnostic logs.

## Offline image and PDF regression

The test-only [PaymentRows](../Tests/MoneyUpAppTests/PaymentRows) files retain text regions from the above teaching materials at their original pixel positions. Only reviewed rectangles are copied onto a blank canvas. Names, identifiers, reference numbers, branding and unrelated controls are excluded. The rows- prefix distinguishes these excerpts from the full images. They are never included in the app or extension.

To audit them, fetch the pinned public editions into a fresh directory using the script above. Run **bash Scripts/extract_receipt_rows.sh /path/to/new-sample-directory /path/to/new-output** with ImageMagick. Inspect every region before accepting any source or coordinate change. Never use real customer screenshots.

SharedPaymentTests.testPaymentRowsThroughImagesAndPDFs sends each case through the file provider three times. The PNG uses the extracted rows, the scan embeds the rows in an image-only PDF, and the text PDF uses the anonymized transcription. The PDFs are generated tests. No production bank exports are implied. The manual short-screen workflow runs the same test with the share extension's resolution limits, even without network access to guide sites. The optional full-image measurement stays separate.

A single low-confidence amount below a recognized payment label can be checked again on the same pixel row, within the existing scanner timeout. Currency and digits must be identical and independently reach the normal confidence threshold. A different reading, a weak status, multiple weak lines or a missing number cannot be repaired by this check.

The share reader renders a single PDF page for Vision. If a usable text layer exists, both sources must independently yield a reviewable payment with the same amount and currency. The displayed fields come from the visible page. The tests cover a matching pair, a stale amount, a pending foreground over an old successful text layer, and a two-page file for each currency.

For unusually wide currency and amount rows, the repeat pass can remove only an uninterrupted band of uniform background. Both sides retain a margin. An intervening mark breaks the band. The existing timeout still applies. The share-settings job requires all six measured bank completion layouts in every format and reports the PayNow learning simulator separately. Wrong amounts, currencies and premature acceptances fail for every sample.

When the first read contains only high-confidence digits to the right of a separate “Amount in” label, the scanner can read the full horizontal row. Both Vision modes must independently recover the same explicit currency and the unchanged digits. It never infers a currency from the bank, previous transaction or device locale. A conflicting symbol, ambiguous amount or weak status still blocks review.
