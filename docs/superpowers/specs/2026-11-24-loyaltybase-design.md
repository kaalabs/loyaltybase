# LoyaltyBase design

LoyaltyBase is a native macOS application for one person on this Mac. It keeps a local database of that person's loyalty cards. The person can list, create, change, delete, and print cards.

A card record is a downloaded picture of a loyalty card plus the person's own data. The picture comes from a live image search inside the app. The card number is drawn as a barcode on screen and on paper. A payload that is a valid EAN-13 is drawn as EAN-13. Every other payload is drawn as Code 128. Printed cards are the size of a real plastic card, 85.60 mm by 53.98 mm (ISO/IEC 7810 ID-1). Scale is never used to squeeze a card onto a page.

The app is built with Swift and SwiftUI, using the Swift toolchain and the macOS SDK already on this machine. Xcode is not required. The minimum system is macOS 15. The bundle identifier is `app.loyaltybase.LoyaltyBase`.

## Units

Each unit has one job. Tests call the pure units directly.

| Unit | Job | Depends on |
| --- | --- | --- |
| Card validation | Accept or reject a draft before save | Nothing |
| Barcode metrics | Module width and whether a payload can be printed | Nothing |
| Card renderer | Draw one card into a rectangle | Barcode metrics, Core Image, ImageIO |
| Print layout | Place card rectangles and crop marks on pages | Nothing |
| Image search | Query Brave and download a chosen image | Network, Keychain token |
| Card store | Save records and image files | SwiftData, file system |
| App interface | Library, editor, settings, print command | All of the above |

The renderer never receives the private note. The print layout never receives images or barcodes. The store never draws.

## Card record

Stored fields:

| Field | Rule |
| --- | --- |
| `id` | UUID, assigned at creation |
| `programName` | Required. Trimmed. 1 to 80 characters. |
| `memberName` | Required. Trimmed. 1 to 80 characters. |
| `cardNumber` | Required. Trimmed. 1 to 48 characters. Every character is printable ASCII, code points U+0020 through U+007E. |
| `expiryMonth` | Optional. Integer 1 through 12. Present only together with `expiryYear`. |
| `expiryYear` | Optional. Integer 1 through 9999. Present only together with `expiryMonth`. |
| `note` | Optional. Trimmed. Empty string means no note. At most 2000 characters. Never drawn on a card. |
| `imageFilename` | Required. File name only, not a path. |
| `createdAt` | Set once at first save |
| `updatedAt` | Set on every save |

Two cards may share a program name. Nothing is unique except `id`.

The list order is program name, then member name, using `localizedStandardCompare`. Equal names then sort by the canonical UUID string of `id` ascending. Print uses this same order for the selected cards.

The display number is the trimmed card number, spaces included. The barcode payload is the display number with every U+0020 removed. Hyphens and other printable characters stay in the payload.

A past expiry is valid. It is stored and printed like any other expiry. The interface shows it as `MM/YYYY`, month padded to two digits.

## Where files live

Everything is under `~/Library/Application Support/LoyaltyBase/`.

- SwiftData store in that directory
- Chosen images in `images/`
- An image that has been downloaded but not saved yet in `tmp/`

The database stores the file name. The app rebuilds the full path from the directory above.

On save of a new image, the app moves the temp file into `images/` and then updates the record. On change, the previous image file is deleted only after the new file is in `images/` and the record save has succeeded. On cancel, the temp file is deleted and the stored card is unchanged.

Deleting a card removes the record first. The app then deletes that card's image file. A failure to delete the file does not restore the record and does not block the delete.

## Image search

Settings has one field, the Brave Search API token. The token is stored in the Keychain under service `app.loyaltybase.LoyaltyBase` and account `brave-search-token`. An empty field deletes the Keychain item. A Keychain failure is shown as "The token could not be saved to the Keychain." The field is not written to UserDefaults or to the card store.

Search runs only from the editor, when the program name is non-empty after trim. The button is disabled when the program name is empty.

The request is:

```
GET https://api.search.brave.com/res/v1/images/search
    ?q={programName}%20loyalty%20card
    &count=12
    &country=ALL
    &safesearch=strict
```

Headers: `Accept: application/json`, `X-Subscription-Token` set to the Keychain token, and a Safari-on-macOS `User-Agent`. `search_lang` is omitted. Spellcheck stays at the API default.

The query uses the trimmed program name, percent-encoded as one query component, followed by ` loyalty card`. The search timeout is 20 seconds. A new search cancels the one still running.

Results are shown in the order Brave returns them. A result without a non-empty `results[].properties.url` is omitted. The grid shows at most 12 remaining results. The app downloads `properties.url` only. Thumbnails are not stored and cannot be chosen.

A result can be chosen only after its image bytes download and ImageIO decodes them to a `CGImage`. A multi-frame image uses its first frame. JPEG, PNG, GIF, TIFF, and HEIC are kept as the original bytes, with a matching extension (`.jpg`, `.png`, `.gif`, `.tif`, `.heic`). Any other decodable data is re-encoded as PNG. The download timeout is 30 seconds per image. Downloads start when the result grid is shown, so a click can select an image that is already local. A result that fails to download or fails to decode stays visible and cannot be selected.

Messages:

| Condition | Message |
| --- | --- |
| No token | Add a Brave Search API token in Settings to search for card images. |
| HTTP error, timeout, or undecodable JSON | The image search failed. Check the connection and try again. |
| HTTP 200 and no usable results, and `query.show_strict_warning` is not true | No card images found. Change the program name and search again. |
| HTTP 200, no usable results, and `query.show_strict_warning` is true | No card images found. Strict safe search hid results for this search. |

When the response contains at least one usable result, those results are shown and `query.show_strict_warning` is ignored.

A failed search leaves the current grid in place. An empty grid stays empty. Choosing a new image does not change the stored card until Save. Cancel throws away the temp download and leaves the stored image in place.

The network is used only for search and for these downloads. The library, the preview, and printing use the local files.

The chosen image is kept only in this local database so the user can show and print their own card. The app does not upload it.

## Editor and library

The main window is a split view.

The list shows one row per card: a small thumbnail of the stored picture, the program name, and the member name. The thumbnail is the picture, aspect-filled into an ID-1 rectangle. It is not the rendered barcode card. The list supports multiple selection.

The detail pane shows the rendered card for the selected record, scaled uniformly to fit. Under the card, the pane shows the program name, the display number, the expiry when present, and the private note. The note is labeled "Private note". When several cards are selected, the detail pane shows the rendered card of the first selected card in list order.

Settings… in the app menu opens the token window.

The toolbar holds New, Delete, and Print. New opens the editor sheet. Change opens the same sheet for one existing card, from a Change button under the preview or by double-clicking that card's row. A double-click edits the clicked card only.

The sheet fields are program name, member name, card number, optional expiry month and year, and optional private note. The expiry control is either empty or a complete month and year. It cannot store one without the other. Search sits beside the program name. Results are a grid of ID-1 thumbnails. The chosen image is marked. Save is disabled until validation passes and an image is chosen. The sheet shows the first failing requirement only, in this order:

| Failure | Message |
| --- | --- |
| Program name empty or longer than 80 characters | Enter a program name of 1 to 80 characters. |
| Member name empty or longer than 80 characters | Enter a member name of 1 to 80 characters. |
| Card number empty, longer than 48 characters, or not printable ASCII | Use 1 to 48 printable characters. |
| Note longer than 2000 characters | Use at most 2000 characters for the note. |
| No chosen image | Choose a card image. |

Cancel closes the sheet without writing. Delete is enabled when the selection is not empty. It asks first: "Delete {program name}?" for one card, or "Delete {count} cards?" for more than one. Confirming deletes those records and then their image files.

Print is enabled only when the selection is not empty and every selected card has a readable image file and a printable barcode. Otherwise Print stays disabled. Under the preview, each selected card that fails is named as "{program name} — {member name}", followed by "The card image is missing." or "This number is too long to print a barcode a scanner can read." A card can show both lines. Eligibility is a pure check over the selection, independent of the print panel.

An empty library shows "No cards yet" and a New button.

If the image file for a stored card is missing, the list and the preview show a placeholder of the card size. The text of the record stays. Change can search for a replacement. The store reports the missing file. It does not invent a picture.

If Application Support cannot be created or written, save fails with "LoyaltyBase could not save the card on this Mac." The sheet stays open.

## Card face

One renderer draws every card, on screen and on paper. The destination rectangle is always the ID-1 aspect ratio. On screen the app scales that drawing uniformly. On paper the rectangle is exactly ID-1.

Millimetres convert to points by `points = millimetres * 72 / 25.4`.

The picture is aspect-filled and cropped to the whole card. The app does not draw the program name onto the card. Whatever wording is in the picture remains part of the picture.

A white band covers the bottom 18 mm of the card and covers any barcode that was inside the picture. Inside the band, from the top of the band:

- 1.5 mm of white padding
- 12 mm of barcode bars
- the remaining 4.5 mm holds the display number, centered horizontally, in black monospaced type with a 2.4 mm cap height. If that string is wider than 77.60 mm, the cap height shrinks uniformly until it fits. The barcode is not shrunk to make the text fit.

The barcode, including its quiet zones, always spans the full 85.60 mm width of the band. The bitmap is scaled up with nearest-neighbor sampling so bar edges stay sharp. The card is not clipped and not drawn larger than the band. The screen and the paper use this same drawing.

A payload is EAN-13 when it has exactly 13 characters, every character is a digit U+0030 through U+0039, and the last digit is the check digit of the first 12. Positions of those 12 digits are counted from the left, starting at 1. Add the digits in the odd positions. Add three times the digits in the even positions. The check digit is the amount that raises that sum to the next multiple of 10, and it is 0 when the sum is already a multiple of 10. `2621100000004` is EAN-13. `2621100000005` is not. Spaces are already removed before this test, so `2621 1000 0000 4` is EAN-13. A hyphen remains in the payload, so `262110000000-4` is not EAN-13.

EAN-13 is produced by `CIEAN13BarcodeGenerator` from those 13 digits, with the filter's quiet space set to 0. The symbol's module count is the pixel width of that bitmap. The left quiet zone is 11 modules and the right quiet zone is 7 modules. The total is the symbol's module count plus 18. The module width is `X = 85.60 / (symbol modules + 18)` millimetres. A 95-module symbol therefore uses 113 modules across the band. An EAN-13 payload is always printable. The too-long warning does not apply to it.

Every payload that is not EAN-13 is Code 128, produced by `CICode128BarcodeGenerator`. A 13-digit number whose check digit does not match is Code 128. It still saves, and it can still be printed when the Code 128 rule below says it is printable.

Code 128 module count for a payload of `n` characters is `11 * n + 35` (start, data, check character, and the 13-module stop). Quiet zones add 10 modules on each side. The total is `11 * n + 55`. The module width is `X = 85.60 / (11 * n + 55)` millimetres.

A Code 128 payload is printable when `X >= 0.25`. That is true for `n <= 26` and false for `n >= 27`. A card with a longer payload still saves. The detail pane shows "This number is too long to print a barcode a scanner can read." Print stays disabled while that card is selected. A Code 128 payload that is not printable uses the same drawing. The bars are thinner.

The member name and expiry sit on the picture, just above the band:

- A black gradient covers the full width, from transparent 12 mm above the band to 55% black at the top edge of the band.
- The member name is white, semibold, 3.2 mm cap height, 4 mm from the left edge. Its baseline is 4 mm above the band.
- The expiry, when present, is white, regular, 2.6 mm cap height, 4 mm from the right edge, on that same baseline, formatted `MM/YYYY`.
- At least 8 mm stays clear between the name and the expiry. The name truncates with an ellipsis to keep that gap. With no expiry, the name may run to 4 mm from the right edge.

## Print

Print sends the selected cards, in list order, to the system print panel. The app sets print scaling to 1.0 before drawing and draws in true points. It does not follow any other scale. Save as PDF in that panel uses this same drawing.

The layout unit takes the imageable rectangle of the page, in points, and the card count. It converts with the millimetre formula above.

- Card size: 85.60 mm by 53.98 mm
- Gutter between card rectangles: 12 mm horizontal and vertical
- Columns = `floor((imageableWidth + 12) / (85.60 + 12))`, or 0 when the imageable width is below 85.60 mm
- Rows per page use the same formula with the imageable height and 53.98 mm
- Cards fill that grid left to right, then top to bottom
- A short last row stays left-aligned inside the grid
- The bounding box of the grid on each page is centered in the imageable rectangle
- A page that would be empty is not produced
- The card after a full page starts the next page

When the imageable rectangle is the full page, portrait A4 (210 mm by 297 mm) and portrait US Letter (215.9 mm by 279.4 mm) each hold 8 cards, in 2 columns and 4 rows. A4 landscape (297 mm by 210 mm) holds 9, in 3 columns and 3 rows. A smaller imageable area uses the same formula and may hold fewer. The app does not scale the card down to recover a slot.

Crop marks are drawn for every placed card. Each mark is a 0.25 pt black stroke, 4 mm long, starting 1.5 mm outside the card and running further outward. Each corner has one horizontal and one vertical mark. The marks do not touch the card. They may fall outside the imageable rectangle. The card rectangle itself must lie fully inside the imageable rectangle. Marks from neighboring cards extend 5.5 mm into the 12 mm gutter, so they do not meet and do not cross the neighboring card.

If the formula yields 0 columns or 0 rows, printing stops before the panel's draw step and shows "This paper is too small for a loyalty card at real size. Choose a larger paper size. The card will not be scaled down."

One selected card is a 1 by 1 grid, centered, at ID-1 size.

## Failure behavior

| Situation | Result |
| --- | --- |
| Save with invalid fields or no image | Save stays disabled. The sheet names the missing requirement. |
| Search or download error | The messages in Image search. Stored cards stay as they are. |
| Token missing | Search shows the token message. The library still opens. |
| Keychain write or delete fails | The settings message above. The previous token stays. |
| Image file missing later | Placeholder on screen. Record kept. |
| Application Support not writable | Save message above. Sheet stays open. |
| Code 128 module width under 0.25 mm | Card saved. Print disabled while it is selected. The too-long warning under the preview names it. An EAN-13 payload does not take this path. |
| Selected card's image file missing | Print disabled while it is selected. Placeholder and the missing-image line name it. |
| Paper cannot hold one card | Print message above. No scaled output. |
| Delete confirmed | Record removed, then its image file. |
| Delete cancelled | No change. |

## Tests

Tests do not call the live Brave API.

Validation tests cover empty names, an 80-character name, an 81-character name, a 48-character number, a 49-character number, a character outside printable ASCII, a spaces-only number, a 2000-character note, a 2001-character note, expiry month without year, year without month, month 0, and month 13.

Barcode tests cover payload space removal, a hyphen that remains, `n = 26` printable at `X >= 0.25`, and `n = 27` not printable. The expected Code 128 module formula is `11 * n + 55` across the full 85.60 mm. They also cover `2621100000004` and `2621 1000 0000 4` as EAN-13, `2621100000005` and `262110000000-4` as Code 128, and an EAN-13 payload as printable with module width `85.60 / (symbol modules + 18)`.

Renderer tests draw a card into a bitmap at 8 pixels per millimetre, using the payload `453922180041`. The pixel 1 mm in from the left edge, at the vertical center of the 12 mm bar area, is white (quiet zone). Some pixel in the central 40% of the bar area is black. The private note is not an input to the renderer.

Print-layout tests, with the imageable rectangle equal to the full page, cover:

| Case | Expected |
| --- | --- |
| 1 card, A4 portrait | One page, one card, center within 0.001 points of the imageable center |
| 3 cards, A4 portrait | One page, two columns, second row has one card on the left |
| 8 cards, A4 portrait | One full page |
| 9 cards, A4 portrait | Eight on page 1, one centered card on page 2 |
| 8 cards, US Letter portrait | One full page |
| 9 cards, A4 landscape | One full page of nine |
| Imageable area 80 mm by 297 mm | Layout refuses. No rectangles. |

A further layout test checks that every crop mark starts 1.5 mm outside its card and is 4 mm long, that the mark segments do not intersect the card rectangle, and that marks of two side-by-side cards do not intersect each other.

Print-eligibility tests cover a readable printable card, a missing image, a payload of 27 characters, and a selection that mixes a printable card with either failure. Only the all-readable, all-printable selection is eligible.

Point conversion tests: 85.60 mm and 53.98 mm equal `mm * 72 / 25.4` within 0.001 points.

Image-search tests use a saved JSON fixture. They check the query string, `country=ALL`, `count=12`, the token header, omission of a result with no `properties.url`, and the strict-safe-search message when `query.show_strict_warning` is true.

## Out of scope

These are not part of this app:

- iCloud or any other sync
- Barcode types other than EAN-13 and Code 128
- Cropping or filters on the downloaded picture
- Accounts, sign-in, or Apple Wallet passes
- A separate export command besides the system print panel
- Localization of the interface
