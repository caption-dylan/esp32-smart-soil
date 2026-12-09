import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("merge_caddy", Path(__file__).with_name("merge-caddy.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

IP = "192.0.2.1"
ORIGINAL = """{
    auto_https disable_redirects
    default_sni 192.0.2.2
    debug
}

https://192.0.2.1 {
    tls {
        issuer acme {
            dir https://acme-v02.api.letsencrypt.org/directory
            profile shortlived
        }
    }

    reverse_proxy 127.0.0.1:8766
}

https://other.example {
    reverse_proxy 127.0.0.1:9999
}
"""

class MergeTests(unittest.TestCase):
    def test_preserves_existing_site_and_global_options(self):
        result = module.merge(ORIGINAL, IP, 8767)
        self.assertIn("default_sni 192.0.2.2", result)
        self.assertIn("profile shortlived", result)
        self.assertIn("handle_path /soil/* {\n        reverse_proxy 127.0.0.1:8767", result)
        self.assertIn("handle {\n        reverse_proxy 127.0.0.1:8766", result)
        self.assertIn("https://other.example {\n    reverse_proxy 127.0.0.1:9999\n}", result)
        self.assertEqual(result.count("https://192.0.2.1 {"), 1)
        self.assertEqual(module.merge(result, IP, 8767), result)

    def test_port_change_and_conflict(self):
        result = module.merge(ORIGINAL, IP, 8767)
        updated = module.merge(result, IP, 8768)
        self.assertEqual(updated.count("handle_path /soil/*"), 1)
        self.assertIn("127.0.0.1:8768", updated)
        self.assertNotIn("127.0.0.1:8767", updated)
        for candidate in [ORIGINAL, result]:
            with self.assertRaises(ValueError):
                module.merge(candidate, IP, 8766)

    def test_reject_custom_or_missing_site(self):
        with self.assertRaises(ValueError):
            module.merge(ORIGINAL, "192.0.2.3", 8767)
        custom = ORIGINAL.replace("    reverse_proxy 127.0.0.1:8766", "    handle_path /soil/* {\n        reverse_proxy 127.0.0.1:8766\n    }")
        with self.assertRaises(ValueError):
            module.merge(custom, IP, 8767)
        with self.assertRaises(ValueError):
            module.merge(ORIGINAL + ORIGINAL, IP, 8767)

    def test_migrate_previous_managed_site(self):
        old = ORIGINAL + "\n# BEGIN SMART-HOME MANAGED IP\nhttps://192.0.2.1:8443 {\n    reverse_proxy 127.0.0.1:8767\n}\n# END SMART-HOME MANAGED IP\n"
        result = module.merge(old, IP, 8767)
        self.assertNotIn(":8443", result)
        self.assertEqual(result.count("handle_path /soil/*"), 1)

if __name__ == "__main__":
    unittest.main()
