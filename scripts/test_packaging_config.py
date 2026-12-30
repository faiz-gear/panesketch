#!/usr/bin/env python3
from __future__ import annotations

import base64
import os
import unittest
from unittest.mock import patch

import package_app
from release_materials_validator import validate_packaged_json_shapes


class SparklePackagingConfigurationTests(unittest.TestCase):
    def test_release_json_shape_preflight_rejects_wrong_top_level_types(self) -> None:
        manifest = {"artifacts": {}, "sparkle": {}}
        actions = {"actions": {}, "autoShortcuts": []}
        self.assertEqual(validate_packaged_json_shapes(manifest, actions), [])
        invalid_cases = [
            ([], actions),
            ({"artifacts": [], "sparkle": {}}, actions),
            ({"artifacts": {}, "sparkle": []}, actions),
            (manifest, []),
            (manifest, {"actions": [], "autoShortcuts": []}),
            (manifest, {"actions": {}, "autoShortcuts": {}}),
        ]
        for invalid_manifest, invalid_actions in invalid_cases:
            with self.subTest(manifest=invalid_manifest, actions=invalid_actions):
                self.assertTrue(validate_packaged_json_shapes(invalid_manifest, invalid_actions))

    def test_both_values_absent_disable_updates(self) -> None:
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(package_app.sparkle_configuration(), (None, None))

    def test_half_config_is_rejected(self) -> None:
        with patch.dict(os.environ, {"PANESKETCH_SPARKLE_FEED_URL": "https://updates.example.test/feed"}, clear=True):
            with self.assertRaisesRegex(ValueError, "requires both"):
                package_app.sparkle_configuration()

    def test_http_feed_and_invalid_key_are_rejected(self) -> None:
        key = base64.b64encode(bytes(32)).decode("ascii")
        values = {
            "PANESKETCH_SPARKLE_FEED_URL": "http://updates.example.test/feed",
            "PANESKETCH_SPARKLE_PUBLIC_ED_KEY": key,
        }
        with patch.dict(os.environ, values, clear=True):
            with self.assertRaisesRegex(ValueError, "HTTPS"):
                package_app.sparkle_configuration()
        values["PANESKETCH_SPARKLE_FEED_URL"] = "https://updates.example.test/feed"
        values["PANESKETCH_SPARKLE_PUBLIC_ED_KEY"] = "invalid"
        with patch.dict(os.environ, values, clear=True):
            with self.assertRaisesRegex(ValueError, "Base64"):
                package_app.sparkle_configuration()

    def test_valid_https_feed_and_ed25519_key_are_accepted(self) -> None:
        key = base64.b64encode(bytes(32)).decode("ascii")
        feed = "https://updates.example.test/appcast.xml"
        values = {
            "PANESKETCH_SPARKLE_FEED_URL": feed,
            "PANESKETCH_SPARKLE_PUBLIC_ED_KEY": key,
        }
        with patch.dict(os.environ, values, clear=True):
            self.assertEqual(package_app.sparkle_configuration(), (feed, key))

    def test_unconfigured_bundle_has_no_partial_feed_or_key(self) -> None:
        self.assertIsNone(package_app.sparkle_bundle_configuration_error({}, False))
        self.assertIsNotNone(
            package_app.sparkle_bundle_configuration_error({"SUFeedURL": "https://updates.example.test/feed"}, False)
        )
        self.assertIsNotNone(
            package_app.sparkle_bundle_configuration_error({"SUPublicEDKey": "key"}, False)
        )

    def test_configured_bundle_requires_signed_feed_and_bundle_identifier(self) -> None:
        info = {
            "SUFeedURL": "https://updates.example.test/feed",
            "SUPublicEDKey": base64.b64encode(bytes(32)).decode("ascii"),
            "SURequireSignedFeed": True,
            "SURequireFeedBundleIdentifier": True,
        }
        self.assertIsNone(package_app.sparkle_bundle_configuration_error(info, True))

        for key in ("SURequireSignedFeed", "SURequireFeedBundleIdentifier"):
            unsafe_info = dict(info)
            unsafe_info.pop(key)
            with self.subTest(missing=key):
                self.assertIsNotNone(
                    package_app.sparkle_bundle_configuration_error(unsafe_info, True)
                )

        unsafe_info = {**info, "SURequireSignedFeed": False}
        self.assertIsNotNone(package_app.sparkle_bundle_configuration_error(unsafe_info, True))
        unsafe_info = {**info, "SURequireFeedBundleIdentifier": False}
        self.assertIsNotNone(package_app.sparkle_bundle_configuration_error(unsafe_info, True))

    def test_bundle_configuration_status_requires_a_boolean_and_matching_keys(self) -> None:
        info = {
            "SUFeedURL": "https://updates.example.test/feed",
            "SUPublicEDKey": base64.b64encode(bytes(32)).decode("ascii"),
            "SURequireSignedFeed": True,
            "SURequireFeedBundleIdentifier": True,
        }
        self.assertIsNone(package_app.sparkle_bundle_configuration_error(info, True))
        self.assertIsNotNone(package_app.sparkle_bundle_configuration_error(info, False))
        self.assertIsNotNone(package_app.sparkle_bundle_configuration_error(info, 1))


if __name__ == "__main__":
    unittest.main(verbosity=2)
