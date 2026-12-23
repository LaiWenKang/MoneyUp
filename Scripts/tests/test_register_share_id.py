import os
from pathlib import Path
import stat
import sys
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import register_share_id as share

TEAM = "A123456789"


class Fake:
    def __init__(self):
        self.bundles = {share.BUNDLE: "MAIN", share.BUNDLE + ".Widget": "WIDGET"}
        self.groups = {"MAIN", "WIDGET"}
        self.writes = []
        self.profiles = []
        self.override = {}
        self.confirm = True

    def all(self, path):
        if path.startswith("/v1/bundleIds?"):
            name = parse_qs(urlsplit(path).query)["filter[identifier]"][0]
            if name not in self.bundles:
                return []
            attrs = {"identifier": name, "platform": "UNIVERSAL", "seedId": TEAM}
            if name == share.SHARE:
                attrs.update(self.override)
            return [{"id": self.bundles[name], "type": "bundleIds", "attributes": attrs}]
        if path == "/v1/bundleIds/SHARE/profiles?limit=1":
            return self.profiles
        if path.endswith("/bundleIdCapabilities"):
            return [{"attributes": {"capabilityType": "APP_GROUPS"}}] if path.split("/")[3] in self.groups else []
        raise AssertionError(path)

    def request(self, method, path, payload):
        self.writes.append((method, path, payload["data"]))
        if path == "/v1/bundleIds":
            self.bundles[share.SHARE] = "SHARE"
            return {"data": {"id": "SHARE"}}
        if path == "/v1/bundleIdCapabilities" and self.confirm:
            self.groups.add("SHARE")


class ShareTests(unittest.TestCase):
    def setUp(self):
        self.client = Fake()

    def test_default_never_writes(self):
        self.assertIn("absent", share.prepare(self.client, TEAM))
        self.client.bundles[share.SHARE] = "SHARE"
        self.assertIn("disabled", share.prepare(self.client, TEAM))
        self.assertEqual(self.client.writes, [])

    def test_host_lookup_can_include_widget_and_share_in_any_order(self):
        self.client.bundles[share.SHARE] = "SHARE"
        original = self.client.all

        def related(path):
            rows = original(path)
            if not path.startswith("/v1/bundleIds?"):
                return rows
            name = parse_qs(urlsplit(path).query)["filter[identifier]"][0]
            if name != share.BUNDLE:
                return rows
            widget = original(share.query("/v1/bundleIds", **{"filter[identifier]": name + ".Widget"}))
            child = original(share.query("/v1/bundleIds", **{"filter[identifier]": share.SHARE}))
            return child + rows + widget

        with patch.object(self.client, "all", side_effect=related):
            self.assertIn("disabled", share.prepare(self.client, TEAM))
        self.assertFalse(self.client.writes)

    def test_no_write_on_duplicate_or_unexpected_nonempty_results(self):
        self.client.bundles[share.SHARE] = "SHARE"
        result = self.client.all(share.query("/v1/bundleIds", **{"filter[identifier]": share.SHARE}))
        for rows in (result + result, [dict(result[0], attributes={"identifier": share.SHARE + ".Demo"})]):
            with patch.object(self.client, "all", return_value=rows), self.assertRaises(ValueError):
                share.bundle(self.client, share.SHARE, TEAM, optional=True)
        self.assertFalse(self.client.writes)

    def test_exact_writes_and_repeat(self):
        for _ in range(2):
            self.assertIn("enabled", share.prepare(self.client, TEAM, True))
        self.assertEqual(self.client.writes, [
            ("POST", "/v1/bundleIds", {"type": "bundleIds", "attributes": {
                "identifier": "com.laiwenkang.MoneyUp.Share", "name": "MoneyUp Share", "platform": "IOS"}}),
            ("POST", "/v1/bundleIdCapabilities", {"type": "bundleIdCapabilities",
                "attributes": {"capabilityType": "APP_GROUPS"},
                "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": "SHARE"}}}}),
        ])

    def test_reject_wrong_bundle_team_or_platform(self):
        self.client.bundles[share.SHARE] = "SHARE"
        for attr in ({"identifier": share.BUNDLE}, {"platform": "MAC_OS"}, {"seedId": "ZZZZZZZZZZ"}):
            self.client.override = attr
            with self.assertRaises(ValueError):
                share.prepare(self.client, TEAM, True)
        self.assertFalse(self.client.writes)

    def test_require_host_and_widget(self):
        for missing in ("MAIN", "WIDGET"):
            client = Fake()
            client.groups.remove(missing)
            with self.assertRaises(ValueError):
                share.prepare(client, TEAM, True)
            self.assertFalse(client.writes)

    def test_never_invalidate_existing_share_profiles(self):
        self.client.bundles[share.SHARE] = "SHARE"
        self.client.profiles = [{"id": "PROFILE"}]
        with self.assertRaises(ValueError):
            share.prepare(self.client, TEAM, True)
        self.assertFalse(self.client.writes)

    def test_verify_result_and_do_not_retry_ambiguous_request(self):
        self.client.bundles[share.SHARE] = "SHARE"
        self.client.confirm = False
        with self.assertRaises(ValueError):
            share.prepare(self.client, TEAM, True)
        self.assertEqual(len(self.client.writes), 1)
        with patch.object(self.client, "request", side_effect=TimeoutError) as post:
            with self.assertRaises(TimeoutError):
                share.prepare(self.client, TEAM, True)
            post.assert_called_once()

    def test_key_is_private_and_removed_on_error(self):
        paths = []

        def interrupted(path, key_id, issuer, writable):
            paths.append(path)
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            self.assertNotIn("ASC_API_KEY_P8", os.environ)
            self.assertFalse(writable)
            raise TimeoutError

        with patch.dict(os.environ, {"ASC_API_KEY_P8": "fixture", "ASC_ISSUER_ID": "issuer",
                                     "ASC_KEY_ID": "key", "APPLE_TEAM_ID": TEAM}), \
                patch.object(sys, "argv", ["command"]), patch.object(share, "Client", interrupted):
            with self.assertRaises(TimeoutError):
                share.main()
        self.assertFalse(paths[0].exists())
