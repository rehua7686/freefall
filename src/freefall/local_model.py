"""Find and check loopback OpenAI-compatible planners using synthetic input."""

from __future__ import annotations

import argparse
import asyncio
import json
import secrets
import sys
import time
from dataclasses import asdict, dataclass
from io import BytesIO
from pathlib import Path

import httpx

from freefall.catalog import CatalogError, fetch
from freefall.config import DEFAULT_BASE_URLS, Config, _is_loopback
from freefall.providers import Frame, Message, ProviderError, get_provider
from freefall.providers._http import aclose_all

SERVERS = ("ollama", "lmstudio", "vllm", "openai-compatible")


def local_url(value: str) -> str:
    """Validate the origin using the same URL parser as the HTTP client."""
    try:
        url = httpx.URL(value.strip())
    except (httpx.InvalidURL, ValueError):
        raise ValueError("Invalid local server URL") from None
    if (
        url.scheme not in {"http", "https"}
        or not _is_loopback(url.host)
        or url.userinfo
        or "?" in value
        or "#" in value
        or (url.port is not None and not 1 <= url.port <= 65535)
    ):
        raise ValueError("Use a loopback HTTP(S) base URL without credentials, query or fragment")
    if not url.path.strip("/"):
        url = url.copy_with(path="/v1")
    return str(url).rstrip("/")


def discover(base_url: str) -> list[str]:
    """Read the live model list. A local model can be loaded or unloaded at any time."""
    url = local_url(base_url)
    try:
        data = fetch(f"{url}/models")
    except CatalogError as exc:
        raise ValueError(f"Cannot list models: {exc}") from None
    except httpx.HTTPError:
        raise ValueError(f"Cannot reach {url}. Check that the local server is running.") from None
    if not isinstance(data, dict) or not isinstance(data.get("data"), list):
        raise ValueError("Expected a /models response containing a data list")
    ids = []
    for row in data["data"]:
        model = row.get("id") if isinstance(row, dict) else None
        if isinstance(model, str) and model.strip() and model.isprintable():
            ids.append(model.strip())
    return list(dict.fromkeys(ids))


def planner(server: str, base_url: str, model: str) -> Config:
    if server not in SERVERS or not model.strip() or not model.isprintable():
        raise ValueError("Choose a local server and a printable model ID")
    base = local_url(base_url)
    cfg = Config(provider=f"{server}:{model.strip()}", decider="local", stt="whisper-local", key_envs={})
    cfg.base_urls[server] = base
    if cfg.base_url(server) != base:
        raise ValueError(f"FREEFALL_{server.upper().replace('-', '_')}_BASE_URL overrides the selected endpoint")
    return cfg


def number_card(digits: str) -> Frame:
    from PIL import Image, ImageDraw, ImageFont

    image = Image.new("RGB", (384, 160), "white")
    draw = ImageDraw.Draw(image)
    draw.text((192, 80), digits, fill="black", font=ImageFont.load_default(size=96), anchor="mm")
    buf = BytesIO()
    image.save(buf, format="JPEG", quality=95)
    return Frame(buf.getvalue(), image.width, image.height, 0.0)


@dataclass(frozen=True)
class Result:
    status: str
    elapsed_ms: int


async def check(cfg: Config, *, vision: bool, timeout: float = 60) -> Result:
    """Exercise the normal streaming adapter. Never execute a returned command."""
    expected = str(1000 + secrets.randbelow(9000))
    if vision:
        images = [number_card(expected)]
        prompt = "Read the four digits in the image. Reply only with those digits."
    else:
        images = []
        prompt = f"Repeat these four digits exactly. Reply only with the digits: {expected}"
    provider = get_provider(cfg.provider, cfg)
    started = time.monotonic()
    try:
        async with asyncio.timeout(timeout):
            reply = ""
            async for part in provider.stream([Message("user", prompt)], images=images, max_tokens=64):
                reply += part
                if len(reply) > 512:
                    break
        status = "passed" if reply.strip() == expected else "mismatch"
        if not reply.strip():
            status = "empty"
    except (TimeoutError, httpx.TimeoutException):
        status = "timeout"
    except (ProviderError, httpx.HTTPError, ValueError, TypeError, AttributeError):
        status = "request failed"
    return Result(status, round((time.monotonic() - started) * 1000))


def profile(cfg: Config) -> str:
    """Generate a standalone TOML suitable for run --config and serve --config."""
    server, model = cfg.provider.split(":", 1)
    url = local_url(cfg.base_url(server))
    if server not in SERVERS or not model.isprintable():
        raise ValueError("Invalid local planner")
    return (
        f"provider = {json.dumps(cfg.provider, ensure_ascii=False)}\n"
        'decider = "local"\n'
        'stt = "whisper-local"\n'
        "dry_run = true\n"
        # Mirror planner(): otherwise the adapter falls back to OPENAI_COMPATIBLE_API_KEY.
        "key_envs = {}\n\n"
        "[base_urls]\n"
        f"{server} = {json.dumps(url, ensure_ascii=False)}\n"
    )


def _show(text: str) -> None:
    """Keep a redirected Windows listing readable when a model ID exceeds its code page."""
    try:
        print(text)
    except UnicodeEncodeError:
        encoding = sys.stdout.encoding
        print(text.encode(encoding, errors="backslashreplace").decode(encoding))


def select_model(models: list[str]) -> str:
    for index, model in enumerate(models, 1):
        _show(f"  {index}. {model}")
    if not models:
        raise ValueError("No models available. Load a model on the server first.")
    try:
        choice = int(input("Choose a model number to test with text and a generated image: "))
    except (EOFError, ValueError):
        raise ValueError("Enter a model number") from None
    if not 1 <= choice <= len(models):
        raise ValueError("Model number out of range")
    return models[choice - 1]


async def run(args: argparse.Namespace) -> int:
    server = args.server or ("openai-compatible" if args.url is not None else "ollama")
    base = local_url(args.url if args.url is not None else DEFAULT_BASE_URLS[server])
    output: dict[str, object] = {"server": server, "url": base}
    if not args.list and args.model is None and (args.json or not sys.stdin.isatty()):
        raise ValueError("Use --list to enumerate models or --model ID to check one")
    if args.list or args.model is None:
        ids = await asyncio.to_thread(discover, base)
        if args.list:
            if args.json:
                print(json.dumps({**output, "models": ids}))
            else:
                print(f"{base} ({len(ids)} models)")
                for model in ids:
                    _show(f"  {server}:{model}")
            return 0
        print(base)
        model = select_model(ids)
    else:
        model = args.model
    cfg = planner(server, base, model)
    passed = True
    try:
        for kind in ("text", "vision"):
            result = await check(cfg, vision=kind == "vision")
            passed = passed and result.status == "passed"
            output[kind] = asdict(result)
            if not args.json:
                print(f"{kind}: {result.status} ({result.elapsed_ms} ms)", flush=True)
    finally:
        await aclose_all()
    if passed and args.save:
        content = profile(cfg)
        stream = args.save.open("x", encoding="utf-8")
        try:
            with stream:
                stream.write(content)
        except OSError:
            args.save.unlink(missing_ok=True)
            raise
    if args.json:
        print(json.dumps({**output, "provider": cfg.provider, "passed": passed}))
    elif passed:
        if args.save:
            _show(f'Saved. Start with freefall serve --config "{args.save}"')
        else:
            _show(profile(cfg).rstrip())
    else:
        print("Check failed. Confirm that the model accepts images and streams Chat Completions.")
    return 0 if passed else 1


def main(args: argparse.Namespace) -> int:
    try:
        if args.list and args.save:
            raise ValueError("--save requires a model check")
        if args.save and args.save.exists():
            raise ValueError("The profile already exists. Choose a new file for --save.")
        return asyncio.run(run(args))
    except (ValueError, OSError) as exc:
        print(f"local-model: {exc}", file=sys.stderr)
        return 2


def add_parser(sub) -> None:
    parser = sub.add_parser("local-model", help="choose a local planner and test it with a generated image")
    parser.add_argument("--server", choices=SERVERS, help="preset (default: Ollama, or openai-compatible for --url)")
    parser.add_argument("--url", help="loopback API base, e.g. http://localhost:1234/v1")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--list", action="store_true", help="list model IDs without running inference")
    mode.add_argument("--model", help="test this model ID directly instead of prompting")
    parser.add_argument("--save", type=Path, metavar="FILE", help="create a new TOML profile if both checks pass")
    parser.add_argument("--json", action="store_true", help="machine-readable output with --list or --model")
    parser.set_defaults(func=main)
