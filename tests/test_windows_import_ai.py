"""Windows AI intake contracts with synthetic credentials, sources and provider."""

from contextlib import contextmanager
from io import BytesIO
import json
from pathlib import Path
import socket
import sys
from tempfile import TemporaryDirectory
from threading import Event, Thread
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows"))
import import_ai as ai


KEY = "test-synthetic-key-without-service"
IMAGE = (
    "data:image/jpeg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDABQODxIPDRQSEBIXFRQYHjIhHhwcHj0sLiQySUBMS0dARkVQWnNi"
    "UFVtVkVGZIhlbXd7gYKBTmCNl4x9lnN+gXz/2wBDARQXFx4aHjshITt8U0ZTfHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8"
    "fHx8fHx8fHx8fHx8fHx8fHz/wAARCAADAAQDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAH/xAAUEAEAAAAAAAAAAAAAAAAAAAAA"
    "/8QAFAEBAAAAAAAAAAAAAAAAAAAABf/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AIAHNP/Z"
)


class Response(BytesIO):
    def __init__(self, body=b"", status=200, **headers):
        super().__init__(body)
        self.status = status
        self.headers = {key.replace("_", "-").lower(): value for key, value in headers.items()}
        self.headers.setdefault("content-length", str(len(body)))

    def getheader(self, name, default=None):
        return self.headers.get(name.lower(), default)


def resolved(host, port, timeout):
    addresses = {"public.example": ("93.184.216.34",), "cdn.example": ("8.8.4.4",),
                 "mixed.example": ("93.184.216.34", "192.168.19.5")}
    return [(socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_TCP, "", (address, port))
            for address in addresses[host]]


def model_response(**fields):
    record = dict.fromkeys(ai._FIELDS)
    record.update(fields)
    payload = {"choices": [{"finish_reason": "stop", "message": {"content": json.dumps({"drafts": [record]})}}]}
    return Response(json.dumps(payload).encode())


class Credentials:
    def __init__(self):
        self.value = {"key": "", "model": ai.DEFAULT_MODEL, "vision": True}

    def load(self):
        return dict(self.value)

    def save(self, profile):
        self.value = dict(profile)


class WindowsImportAI(unittest.TestCase):
    def make_ai(self, **dependencies):
        service = ai.AIImport(Path("test-profile"), credentials=Credentials(), **dependencies)
        service.configure({"model": ai.DEFAULT_MODEL, "vision": True, "key": KEY})
        return service

    @unittest.skipUnless(sys.platform == "win32", "Windows DPAPI is required")
    def test_dpapi_masks_key_and_keeps_profiles_independent(self):
        with TemporaryDirectory() as temporary:
            directory = Path(temporary) / "profile"
            service = ai.AIImport(directory, isolated=True)
            self.assertFalse(service.status()["configured"])
            profile = service.configure({"model": "gpt-5.4-mini", "vision": True, "key": KEY})
            location = ai.credential_path(directory, True)
            self.assertNotIn(KEY.encode(), location.read_bytes())
            self.assertNotIn(KEY, str(profile))
            self.assertEqual(profile["maskedKey"], ai.MASK)
            same = ai.AIImport(directory, isolated=True)
            self.assertEqual(same.status(), profile)
            self.assertFalse(ai.AIImport(directory.with_name("different"), isolated=True).status()["configured"])
            changed = same.configure({"model": "gpt-5.4-mini", "vision": False})
            self.assertTrue(changed["configured"])
            self.assertFalse(changed["vision"])
            same.clear()
            self.assertFalse(service.status()["configured"])
            self.assertNotIn(KEY.encode(), location.read_bytes())

    def test_sources_stage_no_provider_until_confirmation(self):
        requests = []
        fetches = []

        def transport(secret, body, deadline, cancellation):
            requests.append((secret, json.loads(body)))
            return model_response(title="机场快线", kind="transit", date="2027-01-06", startTime="22:10",
                                  endDate="2027-01-07", endTime="01:10", zone="Asia/Shanghai",
                                  endZone="Invalid/FakeZone", origin="浦东机场", destination="中转站")

        def download(target, addresses, deadline, cancellation):
            fetches.append((target.host, addresses[0][1]))
            return Response("站点 上海虹桥".encode(), content_type="text/plain; charset=utf-8")

        service = self.make_ai(fetcher=ai.PublicFetcher(resolver=resolved, transport=download),
                               extractor=ai.OpenAIExtractor(transport))
        with self.assertRaisesRegex(ai.ImportFailure, "重新准备"):
            service.extract({"id": "a" * 32})
        public = service.fetch({"id": "b" * 32, "url": "https://public.example/orders?token=synthetic"})
        self.assertEqual(fetches, [("public.example", ("93.184.216.34", 443))])
        source_cases = (
            {"kind": "text", "value": "已确认 22:10 发车。"},
            {"kind": "url", "source": public["url"], "text": public["text"]},
            {"kind": "image", "source": "C:\\somewhere\\synthetic.jpg", "images": [IMAGE]},
            {"kind": "video", "source": "synthetic.webm", "text": "手动补充字幕", "images": [IMAGE]},
        )
        for index, item in enumerate(source_cases):
            with self.subTest(kind=item["kind"]):
                prepared = service.prepare(item)
                self.assertEqual(len(requests), index)
                self.assertEqual(prepared["destination"], ai.ENDPOINT)
                self.assertNotIn("token=", prepared["label"])
                self.assertNotIn("\\", prepared["label"])
                result = service.extract({"id": prepared["id"]})
                self.assertEqual(len(result["drafts"]), 1)
                self.assertEqual(result["drafts"][0]["endZone"], "")
                self.assertTrue(result["warnings"])
                self.assertEqual(result["drafts"][0]["source"], prepared["label"])
                key, request = requests[-1]
                self.assertEqual(key, KEY)
                self.assertFalse(request["store"])
                self.assertTrue(request["response_format"]["json_schema"]["strict"])
                selected = request["messages"][1]["content"]
                preview = [{"type": "text", "text": row["excerpt"]} if row["kind"] == "text" else
                           {"type": "image_url", "image_url": {"url": row["previewThumb"]}}
                           for row in prepared["materials"]]
                self.assertEqual(selected, preview)
                with self.assertRaisesRegex(ai.ImportFailure, "已过期或取消"):
                    service.extract({"id": prepared["id"]})

    def test_public_unsafe_redirect_dns_and_type_fail_closed(self):
        sent = []

        def transport(target, addresses, deadline, cancellation):
            sent.append(target.host)
            return Response(status=302, location="https://127.0.0.1/private")

        fetcher = ai.PublicFetcher(resolver=resolved, transport=transport)
        for link in ("http://127.0.0.1/", "https://[fe80::1]/", "https://[::ffff:8.8.8.8]/",
                     "http://169.254.169.254/", "https://public.example:8080", "https://mixed.example/"):
            with self.subTest(link=link), self.assertRaises(ai.ImportFailure):
                fetcher.fetch(link)
        self.assertEqual(sent, [])
        with self.assertRaisesRegex(ai.ImportFailure, "公开网站"):
            fetcher.fetch("https://public.example/start")
        self.assertEqual(sent, ["public.example"])
        downgraded = ai.PublicFetcher(resolver=resolved, transport=lambda *_: Response(status=301, location="http://cdn.example"))
        with self.assertRaisesRegex(ai.ImportFailure, "HTTPS"):
            downgraded.fetch("https://public.example/start")
        wrong_type = ai.PublicFetcher(resolver=resolved, transport=lambda *_: Response(b"pretend", content_type="application/zip"))
        with self.assertRaisesRegex(ai.ImportFailure, "类型不受支持"):
            wrong_type.fetch("https://public.example/start")
        too_large = ai.PublicFetcher(resolver=resolved, transport=lambda *_: Response(b"one", content_type="text/html",
                                                                                       content_length=str(4 * ai.MIB)))
        with self.assertRaisesRegex(ai.ImportFailure, "超过大小限制"):
            too_large.fetch("https://public.example/start")

    def test_provider_errors_capability_and_retry(self):
        attempts = []

        def transport(*args):
            attempts.append(args)
            return Response(KEY.encode(), status=429) if len(attempts) == 1 else model_response(title="合成酒店", kind="stay")

        service = self.make_ai(extractor=ai.OpenAIExtractor(transport))
        prepared = service.prepare({"kind": "text", "text": "酒店确认"})
        with self.assertRaises(ai.ImportFailure) as failure:
            service.extract(prepared)
        self.assertNotIn(KEY, str(failure.exception))
        self.assertIn("配额", str(failure.exception))
        self.assertEqual(service.extract(prepared)["drafts"][0]["title"], "合成酒店")
        old = service.prepare({"kind": "text", "text": "酒店确认"})
        service.configure({"model": "gpt-5.4-mini", "vision": False})
        with self.assertRaisesRegex(ai.ImportFailure, "已过期或取消"):
            service.extract(old)
        with self.assertRaisesRegex(ai.ImportFailure, "图片输入"):
            service.prepare({"kind": "image", "images": [IMAGE]})
        mixed = service.prepare({"kind": "video", "source": "合成视频.webm",
                                 "text": "取到的字幕", "images": [IMAGE]})
        self.assertEqual(mixed["materials"], [
            {"kind": "text", "label": "提取文字", "chars": 5, "excerpt": "取到的字幕"}
        ])
        self.assertTrue(any("文字" in warning for warning in mixed["warnings"]))
        service.extract(mixed)
        sent = json.loads(attempts[-1][1])["messages"][1]["content"]
        self.assertEqual(sent, [{"type": "text", "text": "取到的字幕"}])
        with self.assertRaisesRegex(ai.ImportFailure, "OpenAI 服务"):
            service.configure({"endpoint": "https://proxy.example/v1/chat/completions", "model": "gpt-5.4-mini", "vision": True})

    def test_cancel_aborts_active_provider_and_discards_confirmation(self):
        started, aborted, ended = Event(), Event(), Event()
        failures = []

        @contextmanager
        def transport(secret, body, deadline, cancellation):
            with cancellation.on_cancel(aborted.set):
                started.set()
                if not aborted.wait(3):
                    self.fail("Cancellation did not reach the active request")
                cancellation.check()
                yield model_response(title="不应返回", kind="note")

        service = self.make_ai(extractor=ai.OpenAIExtractor(transport))
        prepared = service.prepare({"kind": "text", "text": "合成订单"})

        def call():
            try:
                service.extract(prepared)
            except ai.ImportFailure as failure:
                failures.append(str(failure))
            finally:
                ended.set()

        worker = Thread(target=call, daemon=True)
        worker.start()
        self.assertTrue(started.wait(3))
        self.assertTrue(service.cancel(prepared)["cancelled"])
        self.assertTrue(ended.wait(3))
        self.assertEqual(failures, ["已取消 AI 导入。"])
        self.assertFalse(service.cancel(prepared)["cancelled"])
        with self.assertRaisesRegex(ai.ImportFailure, "已过期或取消"):
            service.extract(prepared)

    def test_credential_is_used_only_at_official_fixed_destination(self):
        with patch.object(ai, "pin_addresses", return_value=[("verified",)]) as pin, patch.object(ai, "_request_pinned") as request:
            job = ai.Cancellation()
            deadline = time.monotonic() + 10
            ai.request_provider(KEY, b"{}", deadline, job)
            target, addresses, _, method, headers, body, transport_job = request.call_args.args
            self.assertEqual(target.url, ai.ENDPOINT)
            self.assertEqual((target.host, target.request_path), ("api.openai.com", "/v1/chat/completions"))
            self.assertEqual((method, addresses, body, transport_job), ("POST", [("verified",)], b"{}", job))
            self.assertEqual(headers["Authorization"], f"Bearer {KEY}")
            self.assertEqual(pin.call_args.args[0], target)
            ai.request_public(ai.parse_target("https://public.example"), [], deadline, job)
            self.assertNotIn("Authorization", request.call_args.args[4])


if __name__ == "__main__":
    unittest.main()
