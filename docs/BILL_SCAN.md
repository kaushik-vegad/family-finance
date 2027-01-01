# Add a transaction from a bill

Add an expense from a bill. Tap **Add transaction** anywhere in the app. It asks
how to start:

- **Enter manually** (the usual form)
- **Take a photo of a bill** (Android app)
- **Choose a bill photo** (Android app)
- **Upload a bill (PDF)**

A bill fills in the usual Add transaction form (amount, date, description,
category). You check it, change anything that is wrong, and save as normal.
Nothing is saved until you tap **Save transaction**.

## What works where

| Source | Android app | Web |
|---|---|---|
| Take a photo | yes | no |
| Choose a photo | yes | no |
| PDF invoice (text PDF) | yes | yes |
| Bank or card statement: PDF, CSV, Excel (photos and scans on Android) | use **Import statements** | use **Import statements** |

A scanned PDF is only a picture, so it has no text to read. The app says so and
asks for a photo instead.

A photo the phone saved sideways or upside down is put right: the rows are
rebuilt from the way the text runs, and when no total is found the photo is
read again turned (`lib/models/bill_turns.dart`). If there is still no total,
the form says so under the amount.

## Privacy

- Photos are read **on the phone** with Google ML Kit. The picture is not sent
  anywhere and is not stored: only the text you confirm is saved, as the
  transaction's description.
- PDFs are read on the device too.
- Nothing about this feature touches the database design. A bill is saved as
  an ordinary expense through the same `transactions` insert as one typed by
  hand, so the same row-level security applies. No migration is needed.
- If an expense with the same amount and date is already in the account, you
  are asked before a second one is saved.

## What it finds

The reader (`lib/models/bill_parser.dart`) looks for:

- **Total.** Labels are ranked: "Grand Total", "Net Payable", "To Pay" first;
  then "Total Amount", "Net Amount", "Amount Paid", "Bill Total"; then a plain
  "Total". Sub totals, item totals, tax lines and savings are skipped. If the
  bill has no total label, the biggest amount with paise is used and the screen
  says it is a guess. Other amounts found are shown as chips to switch to.
  Labels cut off at the edge of the paper ("OTAL AMOUNT") still count, and
  addresses, PIN codes and version numbers are never taken for an amount.
- **Tickets.** "FULL : 2 x 144.0 = 288.00" is checked by its own sum and used
  as the total. The toll on a ticket is a part of the fare, not the total.
- **Total, when the rules are not sure.** On Android phones that have Google's
  on-device model, it reads the text as well (`lib/models/bill_ai.dart`).
  Nothing leaves the phone. Its total is used only when that amount is printed
  on the bill, and its products only when they add up to the total. The form
  says when the AI picked the total. Other phones carry on without it.
- **Leaning photos.** Rows are straightened before prices are matched to names
  (`levelPieces` in `lib/models/ocr_rows.dart`). Two or three degrees is enough
  to move a price up a whole line.
- **The table of taxes** ("GST Breakup Details", "Tax Detail") never gives
  products, and its value before tax is never the total. Loyalty points are not
  products either.
- **Misread prices.** When the lines do not come to the total, a line is set to
  its quantity times its rate if that makes them agree. On a bill of one line,
  an amount one look-alike digit away from the total (203 for 283) is set to
  the total.
- **Checked by arithmetic.** A round-off line, or cash and change, corrects the
  total when the numbers printed on the bill agree. "GST included in total" and
  "Total excluding GST" are never the total.
- **Date.** Prefers "Invoice date", "Order date", "Booking date". Show dates,
  due dates, expiry dates and dates in the future are ignored.
- **Shop.** Known names (DMart, Swiggy, Instamart, Zomato, Zepto, Blinkit,
  BigBasket, Amazon, Flipkart, BookMyShow, PVR, INOX, Tanishq and others), or
  else the first line of the bill.
- **Category.** Your own category rules first (the ones saved from Import
  statements), then built-in shop hints, then the reader's guess. Only
  categories that exist in your list are used.
- **Gold bills.** Purity (22K) and weights are added to the description. A gold
  purchase you mean as an investment belongs in **Investments**, not here.

Every field can be edited before saving.

## Setup

1. `cd frontend/app && flutter pub get`. This adds `image_picker`,
   `google_mlkit_text_recognition` and `pdfrx`. Commit the updated
   `pubspec.lock`.
2. Android: after `flutter create` has made the `android/` folder, set the
   minimum Android version to 24 in `android/app/build.gradle.kts`
   (`minSdk = 24`). `image_picker` needs 24; ML Kit needs 21.
3. No camera permission needs adding. The camera opens through Android's own
   camera app.

## Licences

All three packages are free for commercial use, so the app can grow beyond a
family without a licence cost:

| Package | Used for | Licence |
|---|---|---|
| `pdfrx` (Google's PDFium engine) | text in PDF invoices | MIT |
| `google_mlkit_text_recognition` | text in photos, on the phone | MIT plugin; ML Kit on-device text recognition is free |
| `image_picker` | camera and gallery | BSD |

Check each package's own licence page again before a public launch, and read
Google's ML Kit terms. This is a note, not legal advice.

PDF reading is in one file (`lib/services/bill_pdf_text.dart`), so it can be
replaced without touching anything else. `pdfrx` needs Flutter 3.50 or newer
and a C toolchain to build. If PDF reading does not work in the web build,
check the browser console: the web security headers in `web/_headers` are
report-only at present, so they only log, they do not block.

## Limits (first version)

- One bill is one expense. Line items are not split into categories.
- The bill image is not kept. Storing bill images would need a private storage
  bucket with its own access rules, which is a separate, security-sensitive
  step.
- Handwritten or very crumpled bills may read badly. Always check the amount.
- Latin text only (English and transliterated Hindi). Devanagari bills would
  need an extra ML Kit script package.
