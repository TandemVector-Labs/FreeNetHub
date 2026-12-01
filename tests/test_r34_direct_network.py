import json
import pathlib
import runpy
import socket
import ssl
import sys
import unittest
from unittest.mock import MagicMock, patch
from urllib.parse import urlsplit

R = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(R / "app"))
import engine as E


def fake_direct_curl(url, *args, **kwargs):
    """Pure test double: only exact HTTPS probe authorities receive simulated success."""
    failed = {
        "exit": 1, "code": "000", "seconds": .2, "body": "",
        "fetchPath": "SYSTEM_DNS", "error": "reset",
    }
    try:
        target = urlsplit(url)
        host = target.hostname
    except ValueError:
        return dict(failed)
    if target.scheme != "https" or target.username or target.password:
        return dict(failed)

    if host == "www.cloudflare.com" and target.path == "/cdn-cgi/trace":
        return {
            "exit": 0, "code": "200", "seconds": .1,
            "body": "ip=164.215.159.13\nloc=IR\nwarp=off\ngateway=off",
            "fetchPath": "SYSTEM_DNS", "error": "",
        }

    codes = {
        "api.openai.com": "401",
        "www.youtube.com": "000",
        "www.google.com": "204",
        "github.com": "200",
    }
    if host not in codes:
        return dict(failed)
    code = codes[host]
    exit_code = 63 if host == "github.com" else 1 if code == "000" else 0
    return {
        "exit": exit_code, "code": code, "seconds": .2, "body": "",
        "fetchPath": "SYSTEM_DNS",
        "error": "MAX_FILESIZE_EXCEEDED" if exit_code == 63 else "reset" if code == "000" else "",
    }


class DirectAuditUnit(unittest.TestCase):
    def test_dispatch_wires_direct_audit(self):
        with patch.object(E, "direct_network_audit", return_value={"status": "PASS_READ_ONLY"}) as called:
            self.assertEqual(E.dispatch("DirectNetworkAudit", "", "")["status"], "PASS_READ_ONLY")
            called.assert_called_once_with()

    def test_direct_audit_is_read_only_and_route_stable(self):
        route = {
            "trustedPhysical": True, "ifIndex": 18, "nextHop": "192.168.20.1",
            "ip": "192.168.20.5", "adapterName": "Ethernet 3", "systemOverrideRoutes": [],
        }
        nat = {
            "cgnatConfirmed": True, "udpTraversalCandidate": True,
            "portControl": {"pcp": {"supported": False}, "natPmp": {"supported": False}},
            "natClassification": "CGNAT_CONFIRMED_SHARED_100_64_10",
        }
        adapter = {
            "available": True, "ipv6DefaultRoutes": 0,
            "receivedPacketErrors": 0, "outboundPacketErrors": 0,
        }
        with patch.object(E, "direct_route", side_effect=[route, route]), \
             patch.object(E.DN, "audit", return_value=nat), \
             patch.object(E.DN, "dns_interception_probe", return_value={"interceptionConfirmed": True}), \
             patch.object(E, "direct_adapter_snapshot", return_value=adapter), \
             patch.object(E, "curl", side_effect=fake_direct_curl), \
             patch.object(E, "write") as written:
            result = E.direct_network_audit()
        self.assertEqual(result["status"], "PASS_READ_ONLY")
        self.assertTrue(result["routeStable"])
        self.assertTrue(result["nat"]["cgnatConfirmed"])
        self.assertEqual(result["mutationsApplied"], [])
        self.assertTrue(result["applicationChecks"]["github"]["reachable"])
        self.assertFalse(result["applicationChecks"]["youtube"]["reachable"])
        written.assert_called_once()

    def test_mock_curl_rejects_substring_url_bypass(self):
        expected = {
            "https://api.openai.com/v1/models": "401",
            "https://github.com/": "200",
            "https://www.google.com/generate_204": "204",
            "https://www.youtube.com/generate_204": "000",
            "https://www.cloudflare.com/cdn-cgi/trace": "200",
        }
        for url, code in expected.items():
            with self.subTest(url=url):
                self.assertEqual(fake_direct_curl(url)["code"], code)
        rejected = (
            "http://github.com/",
            "https://github.com.evil.example/",
            "https://evil.example/api.openai.com/v1/models",
            "https://www.google.com@evil.example/generate_204",
            "https://evil.example/?destination=www.youtube.com",
            "https://evil.example/cdn-cgi/trace",
            "https://[malformed",
        )
        for url in rejected:
            with self.subTest(url=url):
                self.assertEqual(fake_direct_curl(url)["code"], "000")

    def test_sni_diagnostic_requires_tls12_and_trusted_chain_without_live_network(self):
        observed = []
        test_case = self

        class FakeContext:
            def __init__(self):
                self.minimum_version = ssl.TLSVersion.TLSv1
                self.verify_mode = ssl.CERT_REQUIRED
                self.check_hostname = True

            def wrap_socket(self, _raw, server_hostname=None):
                test_case.assertGreaterEqual(self.minimum_version, ssl.TLSVersion.TLSv1_2)
                test_case.assertEqual(self.verify_mode, ssl.CERT_REQUIRED)
                test_case.assertEqual(self.check_hostname, server_hostname is not None)
                observed.append(server_hostname)
                wrapped = MagicMock()
                wrapped.version.return_value = "TLSv1.3"
                wrapped.cipher.return_value = ("TLS_AES_256_GCM_SHA384", "TLSv1.3", 256)
                return wrapped

        fake_addr = [(socket.AF_INET, socket.SOCK_STREAM, 0, "", ("203.0.113.10", 443))]
        with patch("socket.getaddrinfo", return_value=fake_addr), \
             patch("socket.socket", return_value=MagicMock()), \
             patch("ssl.create_default_context", side_effect=FakeContext), \
             patch("builtins.print") as output:
            runpy.run_path(str(R / "tests" / "r34_sni_probe.py"), run_name="__main__")
        rows = json.loads(output.call_args.args[0])
        self.assertEqual(len(rows), 6)
        self.assertEqual(len(observed), 6)
        self.assertEqual(observed.count(None), 3)
        self.assertTrue(all(item["tls"] for item in rows))
        self.assertEqual(
            {item["certificateValidation"] for item in rows},
            {"TRUSTED_CHAIN_ONLY_NO_HOSTNAME", "TRUSTED_CHAIN_AND_HOSTNAME"},
        )

    def test_public_dns_prefers_validated_doh_and_rejects_private(self):
        with patch.object(E.DN, "doh_a", return_value={"ips": ["10.10.34.35", "142.251.156.4"]}), \
             patch.object(E, "native") as native:
            self.assertEqual(E.public_dns_ips("www.youtube.com"), ["142.251.156.4"])
            native.assert_not_called()


if __name__ == "__main__":
    unittest.main()
