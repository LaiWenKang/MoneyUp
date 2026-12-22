import copy
import hashlib
import io
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from appstore_release import prepare, submit, validate_config, resolve_media_root, resource, ReleaseClient, AppStoreAPIError, optional_resource, withdraw
from appstore_screenshots import screenshot_manifest, upload_parts, sync_screenshots
from appstore_support import prepare_support, verify_price
from appstore_previews import movie
from appstore_media_inspection import inspect_media

ROOT = Path(__file__).resolve().parents[2] / "docs/app-store/0.7.7"


class AppStoreReleaseTests(unittest.TestCase):
    def setUp(self):
        self.config = json.loads((ROOT / "release.json").read_text())

    def test_media_inspection_includes_other_display_families_and_processing_states(self):
        client = Mock()
        client.all.side_effect = [
            [{"id": "locale", "attributes": {"locale": "en-US"}}],
            [{"id": "new", "attributes": {"screenshotDisplayType": "APP_IPHONE_65"}},
             {"id": "other", "attributes": {"screenshotDisplayType": "APP_IPHONE_69"}}],
            [{"attributes": {"assetDeliveryState": {"state": "COMPLETE"}}}],
            [{"attributes": {"assetDeliveryState": {"state": "UPLOAD_COMPLETE"}}}],
            [],
        ]
        result = inspect_media(client, "version")["en-US"]
        self.assertEqual([row["type"] for row in result["screenshots"]], ["APP_IPHONE_65", "APP_IPHONE_69"])
        self.assertEqual(result["screenshots"][1]["states"], {"UPLOAD_COMPLETE": 1})
        self.assertEqual(result["previews"], [])
        client.request.assert_not_called()

    def test_transient_reads_retry_but_uncertain_writes_do_not(self):
        client = ReleaseClient(Path("unused-test-key"), "test-key", "test-issuer", True)
        for method, expected_calls in [("GET", 2), ("POST", 1)]:
            error = HTTPError("https://api.appstoreconnect.apple.com/v1/apps", 500, "failure", {},
                              io.BytesIO(b'{"errors":[{"code":"UNEXPECTED_ERROR","detail":"private detail"}]}'))
            response = Mock()
            response.__enter__ = Mock(return_value=response)
            response.__exit__ = Mock(return_value=False)
            response.read.return_value = b'{"data":[]}'
            with patch("appstore_release.token", return_value="test-token"), \
                 patch("appstore_release.time.sleep"), patch("appstore_release.build_opener") as opener:
                opener.return_value.open.side_effect = [error, response]
                if method == "GET":
                    self.assertEqual(client.request(method, "/v1/apps"), {"data": []})
                else:
                    with self.assertRaisesRegex(RuntimeError, "HTTP 500 during POST /v1/apps") as caught:
                        client.request(method, "/v1/apps", {"data": {}})
                    self.assertNotIn("private detail", str(caught.exception))
                self.assertEqual(opener.return_value.open.call_count, expected_calls)

    def test_optional_related_resource_accepts_only_not_found(self):
        client = Mock()
        client.request.side_effect = AppStoreAPIError(404, "GET", "/optional", ["NOT_FOUND"], False)
        self.assertIsNone(optional_resource(client, "/optional"))
        for status in [401, 403, 500]:
            client.request.side_effect = AppStoreAPIError(status, "GET", "/optional", [], False)
            with self.assertRaises(AppStoreAPIError):
                optional_resource(client, "/optional")

    def test_price_readback_resolves_scheduled_id_in_authorized_product_list(self):
        for actual in ["1.00", "5.00"]:
            client = Mock()
            client.request.side_effect = [{"data": {"id": "schedule"}}, {"data": {"id": "SGP"}}]
            client.all.side_effect = [[{"id": "price", "attributes": {}, "relationships": {
                "inAppPurchasePricePoint": {"data": {"id": "point"}}}}],
                [{"id": "point", "attributes": {"customerPrice": actual}}]]
            if actual == "1.00":
                self.assertEqual(verify_price(client, "product", "SGP", "1.00")["customer_price"], "1.00")
            else:
                with self.assertRaisesRegex(ValueError, "price differs"):
                    verify_price(client, "product", "SGP", "1.00")
            self.assertTrue(client.all.call_args.args[0].startswith("/v2/inAppPurchases/product/pricePoints?"))
            self.assertEqual(client.request.call_count, 2)

    def test_release_type_is_limited_to_reviewed_values_and_manual_is_pinned_for_0_7_7(self):
        self.assertEqual(self.config["version"], "0.7.7")
        self.assertEqual(self.config["releaseType"], "MANUAL")
        for value in ["AFTER_APPROVAL", "MANUAL"]:
            config = copy.deepcopy(self.config)
            config["releaseType"] = value
            self.assertEqual(set(validate_config(config, ROOT)), {"en-US", "zh-Hans"})
        for value in ["SCHEDULED", "", None]:
            config = copy.deepcopy(self.config)
            config["releaseType"] = value
            with self.assertRaises(ValueError):
                validate_config(config, ROOT)

    def test_submit_refuses_a_version_whose_release_type_differs_from_the_reviewed_config(self):
        for remote in ["AFTER_APPROVAL", "SCHEDULED"]:
            client = Mock()
            client.all.return_value = [{"id": "v1", "attributes": {
                "versionString": self.config["version"], "appStoreState": "PREPARE_FOR_SUBMISSION", "releaseType": remote}}]
            client.request.return_value = {"data": {"id": "build"}}
            with self.assertRaisesRegex(ValueError, "build or release setting changed"):
                submit(client, {"id": "app"}, {"id": "build", "attributes": {}}, self.config, ROOT)
            self.assertEqual([c.args[0] for c in client.request.call_args_list], ["GET"])

    def test_reviewed_bilingual_manifest_matches_real_pngs(self):
        manifest = validate_config(self.config, ROOT)
        self.assertEqual(set(manifest), {"en-US", "zh-Hans"})
        self.assertEqual(len(manifest["en-US"]), 8)

    def test_rejects_unreviewed_images_and_path_escape(self):
        for field, value in [("sha256", "0" * 64), ("file", "../private.png")]:
            config = copy.deepcopy(self.config)
            config["screenshots"]["en-US"][0][field] = value
            with self.assertRaises(ValueError):
                screenshot_manifest(config, resolve_media_root(self.config, ROOT))

    def test_preview_movies_match_reviewed_digests_and_reject_escape(self):
        for locale in ["en-US", "zh-Hans"]:
            self.assertIsNotNone(movie(self.config, resolve_media_root(self.config, ROOT), locale))
        media_root = resolve_media_root(self.config, ROOT)
        for key, value in [("sha256", "0" * 64), ("file", "../private.mp4")]:
            config = copy.deepcopy(self.config)
            config["previews"]["en-US"][key] = value
            with self.assertRaises(ValueError):
                movie(config, media_root, "en-US")
        config = copy.deepcopy(self.config)
        del config["previews"]["en-US"]["audio"]
        with self.assertRaises(ValueError):
            movie(config, media_root, "en-US")

    def test_rejects_missing_locale_and_overlong_store_copy(self):
        config = copy.deepcopy(self.config)
        del config["localizations"]["zh-Hans"]
        with self.assertRaises(ValueError):
            validate_config(config, ROOT)
        self.config["localizations"]["en-US"]["keywords"] = "x" * 101
        with self.assertRaises(ValueError):
            validate_config(self.config, ROOT)

    def test_upload_rejects_non_apple_origin_and_incomplete_ranges_before_network(self):
        for operations in [
            [{"url": "https://apple.com.attacker.test/upload", "method": "PUT", "offset": 0, "length": 3}],
            [{"url": "https://upload.apple.com/a", "method": "PUT", "offset": 1, "length": 2}],
            [{"url": "https://upload.apple.com/a", "method": "POST", "offset": 0, "length": 3}],
            [{"url": "https://upload.apple.com/a", "method": "PUT", "offset": 0, "length": 3,
              "requestHeaders": [{"name": "Authorization", "value": "secret"}]}]
        ]:
            with self.assertRaises(ValueError):
                upload_parts(operations, b"abc")

    def test_withdraw_cancels_only_the_pending_submission_of_a_queued_version(self):
        version = {"id": "v1", "attributes": {"versionString": self.config["version"], "appStoreState": "WAITING_FOR_REVIEW"}}
        client = Mock()
        client.all.side_effect = [
            [version],
            [{"id": "s1", "attributes": {"state": "WAITING_FOR_REVIEW"}},
             {"id": "s0", "attributes": {"state": "COMPLETE"}}],
            [dict(version, attributes=dict(version["attributes"], appStoreState="PREPARE_FOR_SUBMISSION"))],
        ]
        client.request.side_effect = [
            {"data": {"id": "s1", "attributes": {"state": "CANCELING"}}},
            {"data": {"id": "s1", "attributes": {"state": "CANCELED"}}},
        ]
        result = withdraw(client, {"id": "app"}, self.config)
        patch_call = client.request.call_args_list[0]
        self.assertEqual(patch_call.args[0], "PATCH")
        self.assertEqual(patch_call.args[1], "/v1/reviewSubmissions/s1")
        self.assertTrue(patch_call.args[2]["data"]["attributes"]["canceled"])
        self.assertTrue(result["withdrawn_now"])
        self.assertEqual(result["state"], "PREPARE_FOR_SUBMISSION")

        editable = Mock()
        editable.all.return_value = [{"id": "v1", "attributes": {"versionString": self.config["version"], "appStoreState": "PREPARE_FOR_SUBMISSION"}}]
        self.assertFalse(withdraw(editable, {"id": "app"}, self.config)["withdrawn_now"])
        editable.request.assert_not_called()

    def test_public_preparation_rejects_internal_only_and_unprocessed_builds(self):
        client = Mock()
        for attrs in [{"processingState": "PROCESSING"},
                      {"processingState": "VALID", "buildAudienceType": "INTERNAL_ONLY"}]:
            with self.assertRaises(ValueError):
                prepare(client, {"id": "app"}, {"id": "build", "attributes": attrs}, self.config, ROOT)
        client.request.assert_not_called()

    def test_support_product_validation_precedes_external_writes(self):
        for price in ["0", "-1", "NaN", "0.999"]:
            config = copy.deepcopy(self.config)
            config["supportProducts"][0]["basePrice"] = price
            client = Mock()
            with self.assertRaises(ValueError):
                prepare_support(client, {"id": "app"}, config, ROOT)
            client.request.assert_not_called()

    def test_verify_only_never_replaces_or_uploads_screenshots(self):
        client = Mock()
        client.all.side_effect = [[{"id": "set", "attributes": {"screenshotDisplayType": "APP_IPHONE_65"}}],
                                  [{"id": "asset", "attributes": {"fileName": "a.png", "assetDeliveryState": {"state": "UPLOADED"}}}]]
        with self.assertRaises(ValueError):
            sync_screenshots(client, "locale", [(Path("a.png"), b"abc")], verify_only=True)
        client.request.assert_not_called()
        client.delete_screenshot.assert_not_called()

    def test_verified_asset_must_match_both_bytes_and_order(self):
        client = Mock()
        client.all.side_effect = [[{"id": "set", "attributes": {"screenshotDisplayType": "APP_IPHONE_65"}}],
            [{"id": "asset", "attributes": {"fileName": "a.png", "assetDeliveryState": {"state": "COMPLETE"},
                                            "sourceFileChecksum": hashlib.md5(b"abc", usedforsecurity=False).hexdigest()}}]]
        self.assertTrue(sync_screenshots(client, "locale", [(Path("a.png"), b"abc")], verify_only=True)["processed"])
        client.request.assert_not_called()

    def test_0_7_7_reuses_reviewed_0_7_4_media_without_local_binaries(self):
        self.assertEqual(self.config["mediaVersion"], "0.7.4")
        self.assertEqual(sorted(p.name for p in ROOT.iterdir()), ["release.json"])
        media_root = resolve_media_root(self.config, ROOT)
        self.assertEqual(media_root, ROOT.parent / "0.7.4")
        manifest = validate_config(self.config, ROOT)
        self.assertEqual(set(manifest), {"en-US", "zh-Hans"})
        for locale in ["en-US", "zh-Hans"]:
            self.assertEqual(len(manifest[locale]), 8)
            self.assertTrue(all(path.is_relative_to(media_root) for path, _ in manifest[locale]))
            path, _ = movie(self.config, media_root, locale)
            self.assertTrue(path.is_relative_to(media_root))
        # prepare_support validates the support review image before any network call.
        client = Mock()
        client.all.side_effect = ValueError("reached network after support screenshot validation")
        with self.assertRaisesRegex(ValueError, "reached network"):
            prepare_support(client, {"id": "app"}, self.config, media_root)
        with self.assertRaises(FileNotFoundError):
            prepare_support(Mock(), {"id": "app"}, self.config, ROOT)

    def test_media_root_defaults_to_the_config_directory(self):
        config = dict(self.config, mediaVersion=None)
        self.assertEqual(resolve_media_root(config, ROOT), ROOT)
        config = copy.deepcopy(self.config)
        del config["mediaVersion"]
        self.assertEqual(resolve_media_root(config, ROOT), ROOT)
        self.assertEqual(resolve_media_root({}, ROOT.parent / "0.7.4"), ROOT.parent / "0.7.4")

    def test_media_version_rejects_traversal_malformed_and_missing_directories(self):
        for value in ["../0.7.4", "/tmp", "0.7", "9.9.9", "0.7.4/", "..", "", 74, ["0.7.4"]]:
            config = dict(self.config, mediaVersion=value)
            with self.subTest(value=value), self.assertRaises(ValueError):
                resolve_media_root(config, ROOT)
            with self.subTest(value=value, call="validate_config"), self.assertRaises(ValueError):
                validate_config(config, ROOT)


if __name__ == "__main__":
    unittest.main()
