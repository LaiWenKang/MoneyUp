"""Register the fixed MoneyUp Share identifier. Group membership is verified at signing."""
import argparse
import os
from pathlib import Path
import re
import tempfile

from distribute_testflight import BUNDLE, Client, query

SHARE = BUNDLE + ".Share"


def bundle(client, identifier, team, *, optional=False):
    # The identifier filter can include extensions sharing the host's prefix.
    # Select the exact identifier across all pages before checking uniqueness.
    rows = client.all(query("/v1/bundleIds", **{
        "filter[identifier]": identifier, "fields[bundleIds]": "identifier,platform,seedId",
    }))
    if not rows and optional:
        return None
    matches = [row for row in rows if row["attributes"]["identifier"] == identifier]
    if len(matches) != 1:
        raise ValueError(f"{identifier}: {len(matches)} exact matches from {len(rows)} candidates")
    row = matches[0]
    attributes = row["attributes"]
    if row.get("type") != "bundleIds" or not re.fullmatch(r"[A-Za-z0-9-]+", row.get("id", "")):
        raise ValueError("Unexpected bundle resource")
    if attributes.get("platform") not in {"IOS", "UNIVERSAL"}:
        raise ValueError("Expected an iOS or universal identifier")
    if attributes.get("seedId") != team:
        raise ValueError("Team prefix verification failed")
    return row["id"]


def has_groups(client, resource):
    rows = client.all(f"/v1/bundleIds/{resource}/bundleIdCapabilities")
    return any(row["attributes"]["capabilityType"] == "APP_GROUPS" for row in rows)


def prepare(client, team, register=False):
    # Require the existing iOS identities on this team before making any change.
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError("Invalid team configuration")
    for identifier in (BUNDLE, BUNDLE + ".Widget"):
        if not has_groups(client, bundle(client, identifier, team)):
            raise ValueError("Existing MoneyUp App Groups configuration missing")

    resource = bundle(client, SHARE, team, optional=True)
    if not register:
        if not resource:
            return "Share identifier absent"
        return ("Share identifier present, App Groups enabled" if has_groups(client, resource)
                else "Share identifier present, App Groups disabled")

    if not resource:
        created = client.request("POST", "/v1/bundleIds", {"data": {
            "type": "bundleIds",
            "attributes": {"identifier": SHARE, "platform": "IOS", "name": "MoneyUp Share"},
        }})
        resource = bundle(client, SHARE, team)
        if resource != created["data"]["id"]:
            raise ValueError("Created Share identifier could not be verified")
    if not has_groups(client, resource):
        # Changing capabilities can invalidate profiles. Never touch an active one.
        if client.all(f"/v1/bundleIds/{resource}/profiles?limit=1"):
            raise ValueError("Existing Share profiles require manual review")
        client.request("POST", "/v1/bundleIdCapabilities", {"data": {
            "type": "bundleIdCapabilities",
            "attributes": {"capabilityType": "APP_GROUPS"},
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": resource}}},
        }})
        if not has_groups(client, resource):
            raise ValueError("Share capability could not be verified")
    return "Share identifier present, App Groups enabled"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--register-share", action="store_true")
    args = parser.parse_args()
    secret = os.environ.pop("ASC_API_KEY_P8")
    with tempfile.TemporaryDirectory(prefix="moneyup-share-") as directory:
        key = Path(directory) / "key.p8"
        with os.fdopen(os.open(key, os.O_CREAT | os.O_WRONLY | os.O_EXCL, 0o600), "w") as handle:
            handle.write(secret)
        del secret
        client = Client(key, os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"], args.register_share)
        print(prepare(client, os.environ["APPLE_TEAM_ID"], args.register_share))
        print("Specific group membership remains unverified until the signed IPA passes validation.")


if __name__ == "__main__":
    main()
