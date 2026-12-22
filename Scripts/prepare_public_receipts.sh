#!/bin/bash
# Optional QA only. Fetch the exact public tutorial editions documented in
# docs/RECEIPT_SAMPLES.md. Never include them in the product or publish them.
set -euo pipefail
target="$1"
work="$(mktemp -d "$target.work.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir "$work/screens"
missing=0
fetch() {
    local file="$work/$1" expected="$2" source
    shift 2
    for source in "$@"; do
        if curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location \
            --http1.1 --compressed --user-agent "MoneyUp-receipt-layout-check/0.7.7" \
            --retry 1 --retry-all-errors --connect-timeout 15 --max-time 45 --max-filesize 32000000 --output "$work/download" "$source" &&
            printf '%s  %s\n' "$expected" "$work/download" | shasum -a 256 -c -; then
            mv "$work/download" "$file"
            return
        fi
        if test -f "$work/download"; then
            file -b --mime-type "$work/download"
            wc -c < "$work/download"
            rm -f "$work/download"
        fi
    done
    printf 'Unavailable or changed, excluded from OCR: %s\n' "$(basename "$file")" >&2
    missing=$((missing+1))
}
fetch guide.pdf 6f7160a4fb99986cc54b6e1a8ca479369e16f621cffa2104a26646ecd2bd996b \
    "https://www.digitalforlife.gov.sg/assets/89000ea4-240a-48cf-8c7c-6e307e1f8ab9" \
    "https://www.digitalforlife.gov.sg/api/media/89000ea4-240a-48cf-8c7c-6e307e1f8ab9/Online-Banking.pdf"
fetch screens/cimb.png 667f2db620150e753c815a91a7de9a915bbce09cf3fd0db54540764045ed7430 \
    "https://www.cimbclicks.com.my/assets/images/octoapp-fav-ack.png"
fetch mae-guide.png 5462b24f6111760480a1754ae77b76ffbcf663045bc4e94a173399bc043eb7d1 \
    "https://soyacincau.com/wp-content/uploads/2023/12/eMADANI-Cust-Scan-EN.png"
fetch screens/hsbc.jpg 822811ade58a8053d60527baf5e2a07ca213789a01aa3035e94e98c651041443 \
    "https://www.hsbc.com.my/content/dam/hsbc/my/images/ways-to-bank/screenshots/step-5-5-dcm-42489.jpg"
fetch screens/hsbc-review.jpg f8abeeb85d7cd6889a61ded34c448ead0b751ea71ee3dc04029513f6403af616 \
    "https://www.hsbc.com.my/content/dam/hsbc/my/images/ways-to-bank/screenshots/22354-duitnow-step9-1600x900.jpg"
fetch screens/maybank-confirm.png eca7516979f71abd82e6a17187c78872c2490e99edb5870abcd2066be0f2f450 \
    "https://www.maybank2u.com.sg/iwov-resources/sg/images/eservices/paynow-send-1k-6.png"
fetch screens/maybank-quote.png f5fef27e434c475444c2311df83d9c46144604e6ad15cde3ce10b53a353bfbda \
    "https://www.maybank2u.com.sg/iwov-resources/sg/images/crossborder/paynow-overseas/step5.png"

if test -f "$work/guide.pdf"; then
    for page in 14 27 43 58 59; do
        pdfimages -png -f "$page" -l "$page" "$work/guide.pdf" "$work/$page"
    done
    for pair in 14-002:simulator 27-004:dbs 43-005:ocbc 59-000:uob \
                14-000:simulator-input 27-002:dbs-review 43-000:ocbc-confirm 58-001:uob-review; do
        cp "$work/${pair%:*}.png" "$work/screens/${pair#*:}.png"
    done
fi
# Panel four only. Other panels contain QR setup and an account balance.
if test -f "$work/mae-guide.png"; then
    if command -v sips >/dev/null; then
        sips --cropToHeightWidth 478 220 --cropOffset 304 1539 "$work/mae-guide.png" --out "$work/screens/mae.png"
    else
        convert "$work/mae-guide.png" -crop 220x478+1539+304 +repage "$work/screens/mae.png"
    fi
fi
if test "$missing" -gt 0; then
    if test "${2:-}" != "--report-available"; then exit 1; fi
    echo "::warning::$missing public sources unavailable. Only verified screens can be measured."
fi
# Refuse to merge into an existing directory, even for a local replay.
mkdir "$target"
cp "$work/screens/"* "$target/"
