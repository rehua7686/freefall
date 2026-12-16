"""Synthetic local server responses exercise the real CLI, HTTP and planner adapter."""

import asyncio
import base64
import json
import sys
from io import BytesIO, TextIOWrapper
from unittest.mock import Mock

import httpx
import pytest
from PIL import Image

from freefall import local_model
from freefall.cli import main
from freefall.config import load_config
from freefall.providers import get_provider


@pytest.fixture
def server(monkeypatch):
    seen = []
    client = httpx.Client
    async_client = httpx.AsyncClient
    monkeypatch.setenv("OPENAI_COMPATIBLE_API_KEY", "unused-in-test")
    for vendor in local_model.SERVERS:
        monkeypatch.delenv(f"FREEFALL_{vendor.upper().replace('-', '_')}_BASE_URL", raising=False)
    monkeypatch.setattr(local_model.secrets, "randbelow", lambda _: 3456)

    def install(handler):
        def respond(request):
            assert request.url.host in {"localhost", "127.0.0.1", "::1"}
            assert "authorization" not in request.headers
            seen.append(request)
            return handler(request)

        def factory(cls, **kwargs):
            assert kwargs["trust_env"] is False
            kwargs["transport"] = httpx.MockTransport(respond)
            return cls(**kwargs)

        monkeypatch.setattr(httpx, "Client", lambda **kw: factory(client, **kw))
        monkeypatch.setattr(httpx, "AsyncClient", lambda **kw: factory(async_client, **kw))
        return seen

    return install


def stream(text):
    events = [json.dumps({"choices": [{"delta": {"content": part}}]}) for part in (text[:2], text[2:])]
    return httpx.Response(200, text="".join(f"data: {s}\n\n" for s in events) + "data: [DONE]\n\n")


def test_list_only_shows_usable_ids_in_server_order(server, capsys):
    rows = [{"id": x} for x in ["  foo:7b ", None, "", "foo:7b", "猫/小", "\033[2J"]] + [None, "x"]
    seen = server(lambda _: httpx.Response(200, json={"data": rows}))
    assert main(["local-model", "--list", "--json", "--server", "lmstudio"]) == 0
    assert json.loads(capsys.readouterr().out)["models"] == ["foo:7b", "猫/小"]
    assert [str(r.url) for r in seen] == ["http://localhost:1234/v1/models"]


def test_interactive_choice_checks_real_image_payload_and_exports_profile(server, tmp_path, monkeypatch, capsys):
    def handle(request):
        if request.method == "GET":
            return httpx.Response(200, json={"data": [{"id": "first"}, {"id": '本地/"x":7b'}]})
        body = json.loads(request.content)
        assert body["model"] == '本地/"x":7b'
        assert "think" not in body
        content = body["messages"][-1]["content"]
        if isinstance(content, list):
            assert "4456" not in content[1]["text"]
            jpeg = base64.b64decode(content[0]["image_url"]["url"].split(",")[1])
            with Image.open(BytesIO(jpeg)) as image:
                assert image.format == "JPEG"
                assert image.convert("L").getextrema() == (0, 255)
        else:
            assert "4456" in content
        return stream("4456")

    seen = server(handle)
    monkeypatch.setattr(sys.stdin, "isatty", lambda: True)
    monkeypatch.setattr("builtins.input", lambda _: "2")
    path = tmp_path / "model.toml"
    assert main(["local-model", "--url", "http://127.0.0.1:9876/api/v1/", "--save", str(path)]) == 0
    assert [r.url.path for r in seen] == ["/api/v1/models", "/api/v1/chat/completions", "/api/v1/chat/completions"]
    assert "vision: passed" in capsys.readouterr().out
    cfg = load_config(path)
    assert cfg.dry_run and cfg.decider == "local"
    assert cfg.provider == 'openai-compatible:本地/"x":7b'
    assert get_provider(cfg.provider, cfg).base_url == "http://127.0.0.1:9876/api/v1"
    assert "unused-in-test" not in path.read_text(encoding="utf-8")


@pytest.mark.parametrize(
    "response, reason",
    [
        (httpx.Response(400, text="private detail"), "request failed"),
        (stream("1234"), "mismatch"),
        (stream(""), "empty"),
    ],
)
def test_failed_image_check_does_not_save(server, tmp_path, capsys, response, reason):
    path = tmp_path / "profile.toml"
    seen = server(lambda req: response if len(seen) == 2 else stream("4456"))
    assert main(["local-model", "--model", "tiny", "--json", "--save", str(path)]) == 1
    data = json.loads(capsys.readouterr().out)
    assert data["text"]["status"] == "passed"
    assert data["vision"]["status"] == reason
    assert not data["passed"] and not path.exists()
    assert "private detail" not in str(data)
    assert len(seen) == 2 and all(r.method == "POST" for r in seen)


@pytest.mark.parametrize(
    "url",
    [
        "https://example.org",
        "http://localhost:12/v1?key=x",
        "http://user@localhost",
        "file:///tmp",
        "http://127.0.0.1:0",
        "http://localhost:65536",
        "http://localhost/v1?",
        "http://localhost/v1#",
    ],
)
def test_reject_nonlocal_or_ambiguous_urls_before_contact(server, url):
    seen = server(lambda _: pytest.fail("unexpected request"))
    assert main(["local-model", "--url", url, "--list"]) == 2
    assert not seen


def test_existing_profile_and_conflicting_endpoint_prevent_inference(server, monkeypatch, tmp_path):
    seen = server(lambda _: pytest.fail("unexpected request"))
    path = tmp_path / "local.toml"
    path.write_bytes(b"original")
    assert main(["local-model", "--model", "m", "--save", str(path)]) == 2
    assert path.read_bytes() == b"original"
    monkeypatch.setenv("FREEFALL_OLLAMA_BASE_URL", "https://example.org/v1")
    assert main(["local-model", "--model", "m"]) == 2
    assert not seen


@pytest.mark.parametrize("payload", [None, {"data": "wrong"}, {"data": None}])
def test_malformed_catalog_is_an_error(server, payload, capsys):
    server(lambda _: httpx.Response(200, content=json.dumps(payload)))
    assert main(["local-model", "--list"]) == 2
    assert "data list" in capsys.readouterr().err


@pytest.mark.parametrize("vendor", local_model.SERVERS)
def test_saved_profile_keeps_keyless_planner_after_reload(vendor, tmp_path, monkeypatch):
    monkeypatch.setenv("OPENAI_COMPATIBLE_API_KEY", "test-placeholder")
    monkeypatch.delenv(f"FREEFALL_{vendor.upper().replace('-', '_')}_BASE_URL", raising=False)
    cfg = local_model.planner(vendor, "http://127.0.0.1:1234/v1", "test:7b")
    path = tmp_path / "local.toml"
    path.write_text(local_model.profile(cfg), encoding="utf-8")
    restored = load_config(path)
    for selection in (cfg, restored):
        provider = get_provider(selection.provider, selection)
        assert "authorization" not in provider.headers()


def test_redirected_windows_listing_keeps_rows_after_unicode(server, monkeypatch):
    server(lambda _: httpx.Response(200, json={"data": [{"id": "模型"}, {"id": "next"}]}))
    buffer = BytesIO()
    output = TextIOWrapper(buffer, encoding="cp1252", write_through=True)
    monkeypatch.setattr(sys, "stdout", output)
    assert main(["local-model", "--list"]) == 0
    assert "ollama:next" in buffer.getvalue().decode("cp1252")


def test_timeout_stops_a_stalled_stream(monkeypatch):
    async def stall(*args, **kwargs):
        await asyncio.Event().wait()
        yield ""

    monkeypatch.setattr(local_model, "get_provider", lambda *args: Mock(stream=stall))
    cfg = local_model.planner("vllm", "http://[::1]:8000", "tiny")
    assert asyncio.run(local_model.check(cfg, vision=False, timeout=0.01)).status == "timeout"
